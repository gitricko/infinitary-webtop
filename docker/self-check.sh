#!/bin/bash
# self-check.sh — infinitary-webtop boot-time health diagnostics
#
# Adapted from hermes-webtop's docker/self-check.sh: same report shape
# (colored human report, section/_ok/_warn/_fail helpers, JSON summary),
# same exit codes, checks reduced to what this image actually ships
# (Webtop, CodeServer, 9Router, OmniRoute, SSH, Tailscale, disk).
#
# Behavioural env vars (thresholds only):
#   INFINITARY_WEBTOP_SKIP_CHECKS      — comma-separated check names to skip
#     (services, infinitary, models, tailscale, disk — `services` also skips the SSH auth-state
#     invariant, which is enforced in the Services section next to the :22 probe)
#   INFINITARY_WEBTOP_DISK_WARN_PCT    — disk % threshold for warning (default: 85)
#   INFINITARY_WEBTOP_CRITICAL_SERVICES — space-separated ports whose failure →
#     exit 2 (default: 3000 8888 7352 20128 22 — includes sshd on :22).
#     Drop 22 from the list to opt out of the sshd check in environments where
#     sshd provisioning was intentionally skipped.
#
# Exit codes:
#   0 — all checks passed
#   1 — warnings only (e.g. Tailscale not logged in, disk above threshold)
#   2 — critical failure (a service is down)
#
# NOT a boot init script: it lives at /usr/local/bin/self-check (outside
# /custom-cont-init.d) precisely so the lsio init never runs it - a 600s port
# poll in the init dir blocks every start-*.sh behind a dead wait. CI re-runs
# it post-boot as the boot gate and fails the job only on exit code 2.

set -euo pipefail

# ── Config ──────────────────────────────────────────────────────────────────
SKIP_CHECKS="${INFINITARY_WEBTOP_SKIP_CHECKS:-}"
DISK_WARN_PCT="${INFINITARY_WEBTOP_DISK_WARN_PCT:-85}"
CRITICAL_SERVICES="${INFINITARY_WEBTOP_CRITICAL_SERVICES:-3000 8888 7352 20128 22}"

# Port → display-name table for the Services probe. Add a port here and to
# CRITICAL_SERVICES above and it is probed on the shared budget automatically.
SERVICE_NAMES=([3000]="WebTop" [8888]="CodeServer" [7352]="9Router"
              [20128]="OmniRoute" [22]="SSH")

# Report path: default under /tmp, overridable via HEALTH_REPORT_FILE. CI runs
# this as user abc, and /tmp/health-report.json can be a root-owned leftover
# from an earlier run - a fixed path then dies on "Permission denied" (seen in
# CI run 50098951417). Fall back to a per-user path when the default is not
# writable, and never let report-writing change the exit status.
REPORT_FILE="${HEALTH_REPORT_FILE:-/tmp/health-report.json}"
if ! ( : >> "$REPORT_FILE" ) 2>/dev/null; then
  REPORT_FILE="/tmp/health-report.$(id -u).json"
fi

# Colours (disabled if stderr is not a terminal, e.g. CI)
if [ -t 2 ]; then
  GREEN='\033[0;32m'
  YELLOW='\033[1;33m'
  RED='\033[0;31m'
  BOLD='\033[1m'
  NC='\033[0m'
else
  GREEN=''; YELLOW=''; RED=''; BOLD=''; NC=''
fi

# ── State ────────────────────────────────────────────────────────────────────
CRITICAL=0
WARNINGS=0
JSON_RESULTS='[]'  # JSON array (accumulating)
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

# ── Helpers ──────────────────────────────────────────────────────────────────
_ok()   { local label="$1" msg="$2"; printf "  ${GREEN}✅${NC} %-18s %s\n" "$label" "$msg"; }
_warn() { local label="$1" msg="$2"; printf "  ${YELLOW}⚠️ ${NC}%-18s %s\n" "$label" "$msg"; ((WARNINGS++)) || true; }
_fail() { local label="$1" msg="$2"; printf "  ${RED}❌${NC} %-18s %s\n" "$label" "$msg"; ((CRITICAL++)) || true; }

json_add() {
  # json_add <name> <status: ok|warn|fail> <message> [detail_json]
  # argv (not shell interpolation) so any message is safe; a malformed detail
  # must not abort the report, hence `|| return 0`.
  local name="$1" status="$2" message="$3" detail="${4:-null}"
  JSON_RESULTS=$(printf '%s' "$JSON_RESULTS" | jq \
    --arg name "$name" --arg status "$status" --arg message "$message" \
    --argjson detail "$detail" \
    '. + [{name: $name, status: $status, message: $message, detail: $detail}]') \
    || return 0
}

should_skip() {
  local name="$1"
  [ -z "$SKIP_CHECKS" ] && return 1  # don't skip
  for s in $(echo "$SKIP_CHECKS" | tr ',' ' '); do
    [ "$s" = "$name" ] && return 0
  done
  return 1
}

section() {
  echo ""
  echo " ${BOLD}$1${NC}"
  echo " ───────────────────────────────────────────────"
}

# ── Checks ───────────────────────────────────────────────────────────────────

echo ""
echo " ════════════════════════════════════════════════════════════"
echo "  ${BOLD}INFINITARY-WEBTOP HEALTH REPORT${NC}"
echo "  $(date -u)"
echo " ════════════════════════════════════════════════════════════"

# ── 1. Services ──────────────────────────────────────────────────────────────
section "Services"

if ! should_skip "services"; then
  # Poll all service ports until all respond or timeout (shared port-poll loop)
  PORT_POLL_TIMEOUT=600
  POLL_STARTED_AT=$(date +%s)

  RESPONSE_PORTS=$(echo "$CRITICAL_SERVICES" | tr -s ' ' ' ' | sed 's/^ //;s/ $//' | tr ' ' '\n' | sort -u | tr '\n' ' ')

  declare -A RESPONDED=()
  for _p in $RESPONSE_PORTS; do RESPONDED["$_p"]=""; done

  ALL_RESPONDED=false
  ELAPSED=0
  while true; do
    NOW=$(date +%s)
    ELAPSED=$((NOW - POLL_STARTED_AT))

    # Timeout: report every port that never answered
    if [ "$ELAPSED" -gt "$PORT_POLL_TIMEOUT" ]; then
      for PORT in $RESPONSE_PORTS; do
        NAME="${SERVICE_NAMES[$PORT]:-$PORT}"
        if [ "${RESPONDED[$PORT]}" != "true" ]; then
          echo "  $NAME (:$PORT) — ❌ never responded"
        fi
      done
      break
    fi

    # Testing ports
    for PORT in $RESPONSE_PORTS; do
      NAME="${SERVICE_NAMES[$PORT]:-$PORT}"

      if [ "${RESPONDED[$PORT]}" = "true" ]; then
        continue
      fi

      # sshd (:22) is not HTTP — probe it with a TCP connect + banner read
      # instead of an HTTP status code.
      if [ "$PORT" = "22" ]; then
        SSH_BANNER=$(timeout 5 bash -c "exec 3<>/dev/tcp/localhost/$PORT; IFS= read -r -t 3 line <&3; printf '%s' \"\$line\"" 2>/dev/null || true)
        case "$SSH_BANNER" in
          SSH-*)
            echo "  $NAME (:$PORT) — ✅ accepting connections (${ELAPSED}s)"
            RESPONDED[$PORT]="true"
            ;;
          *)
            # no reply within the budget, or a non-SSH answer — keep polling
            echo "  $NAME (:$PORT) — ⚠️ no SSH banner (${ELAPSED}s) — waiting..."
            ;;
        esac
        continue
      fi

      # 9Router is probed on its health endpoint; the others on their root URL.
      if [ "$PORT" = "7352" ]; then
        PROBE_URL="http://localhost:${PORT}/api/health"
      else
        PROBE_URL="http://localhost:${PORT}"
      fi

      HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "$PROBE_URL" 2>/dev/null || HTTP_CODE="000")
      HTTP_CODE=$(echo "$HTTP_CODE" | tr -d '[:space:]')

      if [ -n "$HTTP_CODE" ] && [ "$HTTP_CODE" != "000" ]; then
        case "$HTTP_CODE" in
          2*|3*)
            echo "  $NAME (:$PORT) — ✅ HTTP ${HTTP_CODE} (${ELAPSED}s)"
            RESPONDED[$PORT]="true"
            ;;
          *)
            # 4xx/5xx = service responded but unhealthy — warn, keep polling
            echo "  $NAME (:$PORT) — ⚠️ HTTP ${HTTP_CODE} (${ELAPSED}s) — unhealthy, waiting..."
            ;;
        esac
      fi
    done

    # Check if all ports responded
    ALL_RESPONDED=true
    for port in $RESPONSE_PORTS; do
      if [ "${RESPONDED[$port]}" != "true" ]; then
        ALL_RESPONDED=false
        break
      fi
    done

    if [ "$ALL_RESPONDED" = "true" ]; then
      break
    fi

    sleep 5
  done

  if [ "$ALL_RESPONDED" = "true" ]; then
    echo ""
    _ok "Services Ports" "responding within ${ELAPSED}s"
    json_add "services" "ok" "all ports responding within ${ELAPSED}s" "{}"
  else
    echo ""
    _fail "Services Ports" "failed to respond within ${PORT_POLL_TIMEOUT}s"
    json_add "services" "fail" "ports did not respond within ${PORT_POLL_TIMEOUT}s" "{}"
  fi

  # ── SSH auth-state invariant (regression guard, ported from hermes-webtop) ──
  # start-sshd.sh derives ONE password state from the hash file and makes the
  # two artifacts sshd actually consults agree with it. Both artifacts stay
  # silent in every other probe in this file — so a regression in either would
  # otherwise reach production unnoticed:
  #
  #   * an AuthenticationMethods line back in the PASSWORD config. sshd reads
  #     a comma list as SEQUENTIAL ("publickey AND password"): BOTH factors
  #     would become required and a key-less device could no longer log in.
  #     The password state therefore ships with NO AuthenticationMethods line.
  #   * /etc/shadow disagreeing with the hash file. /etc/shadow is
  #     writable-layer state, so a password applied on an earlier boot
  #     survives an image flash; a hash removal must force the field to `*`.
  #
  # Derived from the same sources start-sshd.sh uses: the hash file on the
  # persistent volume, the config sshd reads at startup, the shadow record it
  # reads at auth time. root-only paths are read through `sudo -n`; when
  # neither works the check degrades to a WARNING, never to a silent pass.
  SSHD_AUTH_CFG="/etc/ssh/sshd_config"
  SSHD_AUTH_HASH_FILE="/config/.ssh-host/abc.passwd"

  _ssh_auth_rootcat() {   # cat a root-only file, escalating only when needed
    local f="$1"
    if [ -r "$f" ]; then cat "$f" 2>/dev/null; return 0; fi
    command -v sudo >/dev/null 2>&1 || return 1
    sudo -n cat "$f" 2>/dev/null
  }

  if [ -f "$SSHD_AUTH_CFG" ]; then
    # Read the two root-owned/root-only sources and record HOW each read went.
    # `|| VAR=$?` (not bare `|| true`) so a failed escalation read is
    # distinguishable from a successful read of an EMPTY file - the two must not
    # be conflated, and the script runs under `set -euo pipefail`, where a bare
    # `VAR=$(cmd)` returning non-zero would abort the whole report.
    AUTH_CFG_RC=0
    AUTH_CFG_TEXT="$(_ssh_auth_rootcat "$SSHD_AUTH_CFG")" || AUTH_CFG_RC=$?

    # Hash-file state, using the SAME emptiness semantics start-sshd.sh applies:
    # a missing OR whitespace-only file means "no password" (key-only), and both
    # are legitimately different from "present but unreadable".
    AUTH_HASH=""
    AUTH_HASHFILE_STATE="absent"
    if [ -f "$SSHD_AUTH_HASH_FILE" ]; then
      AUTH_HASHFILE_RC=0
      AUTH_HASHFILE_RAW="$(_ssh_auth_rootcat "$SSHD_AUTH_HASH_FILE")" || AUTH_HASHFILE_RC=$?
      if [ "$AUTH_HASHFILE_RC" -ne 0 ]; then
        AUTH_HASHFILE_STATE="unreadable"
      else
        AUTH_HASH="$(printf '%s' "$AUTH_HASHFILE_RAW" | tr -d '[:space:]')"
        if [ -n "$AUTH_HASH" ]; then
          AUTH_HASHFILE_STATE="hash"
        else
          AUTH_HASHFILE_STATE="empty"
        fi
      fi
    fi

    # AuthenticationMethods lines that are NOT comments: a leading '#' makes it
    # a comment, and the password state's "# no AuthenticationMethods line: ..."
    # marker must not count as the directive itself. -i because sshd accepts
    # keyword names without regard to case, so a lower-cased directive must
    # still be counted.
    AUTH_CFG_METHODS="$(printf '%s\n' "$AUTH_CFG_TEXT" | grep -ciE '^[[:space:]]*AuthenticationMethods' || true)"
    [ -n "$AUTH_CFG_METHODS" ] || AUTH_CFG_METHODS=0
    # `|| AUTH_SHADOW_FIELD=""` (not a bare assignment): `sudo -n` exits non-zero
    # when the caller may not escalate without a password, which under
    # `set -euo pipefail` would abort the entire report before either warning
    # branch. A failed read must degrade to "unverified", never kill the report.
    AUTH_SHADOW_FIELD=""
    if command -v sudo >/dev/null 2>&1; then
      AUTH_SHADOW_FIELD="$(sudo -n sh -c 'getent shadow abc' 2>/dev/null | tail -1 | cut -d: -f2)" \
        || AUTH_SHADOW_FIELD=""
    fi

    if [ "$AUTH_CFG_RC" -ne 0 ] || [ -z "$AUTH_CFG_TEXT" ]; then
      _warn "Auth State" "cannot read ${SSHD_AUTH_CFG} as $(id -un); SSH auth invariant NOT verified"
      json_add "ssh-auth" "warn" "sshd_config unreadable; auth invariant not verified" "{}"
    elif [ "$AUTH_HASHFILE_STATE" = "unreadable" ]; then
      _warn "Auth State" "${SSHD_AUTH_HASH_FILE} exists but is not readable as $(id -un); SSH auth invariant NOT verified"
      json_add "ssh-auth" "warn" "password hash file unreadable; auth invariant not verified" "{}"
    elif [ "$AUTH_HASHFILE_STATE" = "hash" ]; then
      # PASSWORD enforced for this boot. AuthenticationMethods must be ABSENT:
      # with it, a comma list would turn key+password into key AND password.
      if [ "$AUTH_CFG_METHODS" -eq 0 ] \
         && printf '%s\n' "$AUTH_CFG_TEXT" | grep -qiE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes'; then
        _ok "Auth State" "password enforced: PasswordAuthentication yes, NO AuthenticationMethods line"
        json_add "ssh-auth" "ok" "password state: PasswordAuthentication yes and no AuthenticationMethods line" "{\"state\":\"password\"}"
      else
        _fail "Auth State" "password state (hash file present) but sshd_config is not key-agnostic: ${AUTH_CFG_METHODS} AuthenticationMethods line(s)/PasswordAuthentication != yes — a sequential 'publickey,password' list demands BOTH factors"
        json_add "ssh-auth" "fail" "sshd_config contradicts the password state" "{\"state\":\"password\",\"auth_methods_lines\":${AUTH_CFG_METHODS}}"
      fi
      # Hash-file vs shadow consistency: the hash that actually authenticates
      # must be the one persisted on the volume, not a stale or mangled one.
      if [ -z "$AUTH_SHADOW_FIELD" ]; then
        _warn "Auth Shadow" "cannot read /etc/shadow for abc; hash-file/shadow consistency NOT verified"
        json_add "ssh-auth-shadow" "warn" "shadow unreadable; consistency not verified" "{\"state\":\"password\"}"
      elif [ "$AUTH_SHADOW_FIELD" = "$AUTH_HASH" ]; then
        _ok "Auth Shadow" "shadow hash matches ${SSHD_AUTH_HASH_FILE}"
        json_add "ssh-auth-shadow" "ok" "shadow hash matches the hash file" "{\"state\":\"password\"}"
      else
        _fail "Auth Shadow" "shadow hash differs from ${SSHD_AUTH_HASH_FILE} (stale, mangled or empty) — the authenticating hash is not the one on the volume"
        json_add "ssh-auth-shadow" "fail" "shadow hash diverges from the hash file" "{\"state\":\"password\"}"
      fi
    else
      # KEY-ONLY enforced: no hash (absent or empty), so publickey is the only
      # method the config may permit.
      if [ "$AUTH_HASHFILE_STATE" = "empty" ]; then
        echo "   (note: ${SSHD_AUTH_HASH_FILE} is present but empty — treated as key-only, as start-sshd.sh does)"
      fi
      if [ "$AUTH_CFG_METHODS" -eq 1 ] \
         && printf '%s\n' "$AUTH_CFG_TEXT" | grep -qiE '^[[:space:]]*AuthenticationMethods[[:space:]]+publickey([[:space:]]|$)' \
         && printf '%s\n' "$AUTH_CFG_TEXT" | grep -qiE '^[[:space:]]*PasswordAuthentication[[:space:]]+no'; then
        _ok "Auth State" "key-only enforced: AuthenticationMethods publickey + PasswordAuthentication no"
        json_add "ssh-auth" "ok" "key-only state: AuthenticationMethods publickey and PasswordAuthentication no" "{\"state\":\"keyonly\"}"
      else
        _fail "Auth State" "key-only state (no hash file) but sshd_config is inconsistent: expected AuthenticationMethods publickey + PasswordAuthentication no, found ${AUTH_CFG_METHODS} AuthenticationMethods line(s)"
        json_add "ssh-auth" "fail" "sshd_config contradicts the key-only state" "{\"state\":\"keyonly\",\"auth_methods_lines\":${AUTH_CFG_METHODS}}"
      fi
      # The shadow field must be the never-matching marker, so a password
      # applied on an earlier boot cannot authenticate over any path.
      if [ -z "$AUTH_SHADOW_FIELD" ]; then
        _warn "Auth Shadow" "cannot read /etc/shadow for abc; key-only lock NOT verified"
        json_add "ssh-auth-shadow" "warn" "shadow unreadable; key-only lock not verified" "{\"state\":\"keyonly\"}"
      elif [ "$AUTH_SHADOW_FIELD" = "*" ]; then
        _ok "Auth Shadow" "shadow hash field is '*' (no password can authenticate)"
        json_add "ssh-auth-shadow" "ok" "shadow hash field is '*'" "{\"state\":\"keyonly\"}"
      else
        _fail "Auth Shadow" "key-only state but the shadow hash field is not '*' — a password from an earlier boot may still authenticate"
        json_add "ssh-auth-shadow" "fail" "shadow hash field is not '*' in key-only state" "{\"state\":\"keyonly\"}"
      fi
    fi
  else
    # openssh-server never provisioned here (start-sshd.sh not run): nothing to
    # assert, exactly as the :22 probe above is opt-out for such environments.
    echo "   (sshd not provisioned — ${SSHD_AUTH_CFG} absent, auth invariant not enforced)"
  fi

else
  echo "   (skipped)"
fi

# ── 1b. Infinitary ─────────────────────────────────────────────────────────
# The baked Infinitary app is a SOURCE BUILD at /opt/infinitary (issue #11,
# option B): docker/start-infinitary.sh launches it windowless as
# `node_modules/electron/dist/electron out/main/index.js run --no-sandbox`,
# unpackaged. The app listens on an ephemeral loopback port of its own — there
# is NO fixed port to probe — so this is a process check on the app's `run`
# marker (`~/.config/infinitary/run.json`, written by the run while it
# runs — the unpackaged run opens the same data folder as the installed app):
# the pid it names must be alive AND its command line must be the source-build
# launch path (evidence the packaged path is not what runs).
# WARNING only, never critical: a fresh container where no subscription is
# connected yet has no running first mate, and the README contract is that boot
# succeeds regardless (same stance as Tailscale below).
section "Infinitary"

if ! should_skip "infinitary"; then
  # Electron's appData follows XDG on Linux, and abc's home is /config in
  # this image: the run's data folder is <home>/.config/infinitary (CI run
  # 50429248711's data-area dump). A .local/share/infinitary from an older
  # probe is also accepted, so the check never regresses to a false warn.
  INF_DATA_DIR="${HOME%/}/.config/infinitary"
  [ -f "${HOME%/}/.local/share/infinitary/run.json" ] && INF_DATA_DIR="${HOME%/}/.local/share/infinitary"
  INF_RUN_MARKER="$INF_DATA_DIR/run.json"
  if [ ! -f "$INF_RUN_MARKER" ]; then
    _warn "Run" "no run marker yet ($INF_RUN_MARKER) — app not started or never joined (start-infinitary.sh may still be booting)"
    json_add "infinitary" "warn" "no run marker; app not running" "{\"marker\":\"absent\"}"
  else
    INF_RUN_PID="$(jq -r '.pid // empty' "$INF_RUN_MARKER" 2>/dev/null || true)"
    if [ -n "$INF_RUN_PID" ] && kill -0 "$INF_RUN_PID" 2>/dev/null; then
      _ok "Run" "infinitary run alive (pid $INF_RUN_PID)"
      json_add "infinitary" "ok" "run marker present, pid alive" "{\"pid\":${INF_RUN_PID}}"
      # Launch-path check: the run's /proc cmdline must name the source-build
      # electron binary and the out/main entry — proof the packaged .deb path
      # (which triggers the sandbox dialog) is not what runs. Warning-level:
      # a mismatch means the wrong path, not a dead boot.
      INF_CMDLINE="$(tr '\0' ' ' < "/proc/${INF_RUN_PID}/cmdline" 2>/dev/null || true)"
      if [ -n "$INF_CMDLINE" ]; then
        if printf '%s' "$INF_CMDLINE" | grep -q '/opt/infinitary/out/main/index.js' \
           && printf '%s' "$INF_CMDLINE" | grep -q 'electron'; then
          _ok "Source build" "run launched from the source-build path: $INF_CMDLINE"
          json_add "infinitary" "ok" "source-build launch path" "{\"cmdline\":\"${INF_CMDLINE}\"}"
        else
          _warn "Source build" "run pid ${INF_RUN_PID} is not the source-build launch path — expected '/opt/infinitary/... electron ... out/main/index.js', got: $INF_CMDLINE"
          json_add "infinitary" "warn" "run not on the source-build path" "{\"cmdline\":\"${INF_CMDLINE}\"}"
        fi
      fi
    else
      _warn "Run" "run marker present but pid ${INF_RUN_PID:-?} is not alive — app stopped or crash-looping (see /tmp/infinitary.log)"
      json_add "infinitary" "warn" "run marker pid not alive" "{\"pid\":${INF_RUN_PID:-0}}"
    fi
  fi

  # The image seeds Infinitary's OmniRoute connection as DATA so a fresh
  # container starts configured with no UI pass (issue #11, follow-on): the
  # account store under <userData>/accounts/, installed from the image's
  # /opt/infinitary-seed by scripts/seed-infinitary-settings.sh on FIRST BOOT.
  # A MISSING store is a warning, not a failure: the boot contract is that the
  # container comes up either way, and a person who disconnected the seeded
  # connection (or never had OmniRoute) still has a working app.
  INF_SEED_ACCT="$INF_DATA_DIR/accounts/fm-custom-0000000000000001/acct_0000000000000001/custom-auth.json"
  if [ -f "$INF_SEED_ACCT" ]; then
    _ok "Headless config" "seeded OmniRoute connection present (fm-custom-0000000000000001 / acct_0000000000000001)"
    json_add "infinitary" "ok" "seeded custom connection installed" "{\"providerId\":\"fm-custom-0000000000000001\"}"
  else
    _warn "Headless config" "no seeded OmniRoute connection ($INF_SEED_ACCT) — the first mate needs a connection typed by hand (README: 'Seeing the UI')"
    json_add "infinitary" "warn" "no seeded custom connection" "{\"expected\":\"fm-custom-0000000000000001\"}"
  fi

  # Diagnostics is off by the image's administrator policy, read from
  # /etc/infinitary on every system (src/core/policy/readPolicy.ts).
  if grep -q '"disableDiagnostics"[[:space:]]*:[[:space:]]*true' /etc/infinitary/managed-policy.json 2>/dev/null; then
    _ok "Diagnostics" "off by managed policy (/etc/infinitary/managed-policy.json)"
    json_add "infinitary" "ok" "diagnostics disabled by managed policy" "{\"policy\":\"/etc/infinitary/managed-policy.json\"}"
  else
    _warn "Diagnostics" "no /etc/infinitary/managed-policy.json turning Diagnostics off — the app may report usage to Infinitary Labs"
    json_add "infinitary" "warn" "diagnostics policy absent" "{\"policy\":\"absent\"}"
  fi
else
  echo "   (skipped)"
fi

# ── 2. Models ────────────────────────────────────────────────────────────────
# WARNING only: both routers may still be booting, so an empty model list is a
# warning, not a critical failure (the ports themselves are critical above).
section "Models"

if ! should_skip "models"; then

  # OmniRoute
  models_json=$(curl -s --max-time 5 "http://localhost:20128/v1/models" 2>/dev/null || echo '{}')
  model_count=$(echo "$models_json" | jq -r '.data | length' 2>/dev/null || echo "0")

  if [ "${model_count:-0}" -gt 0 ] 2>/dev/null; then
    _ok "OmniRoute" "${model_count} models available"
    json_add "models" "ok" "OmniRoute: ${model_count} models" "{\"router\":\"omniroute\",\"count\":${model_count}}"
  else
    _warn "OmniRoute" "no models returned from /v1/models (may still be starting)"
    json_add "models" "warn" "OmniRoute: no models returned (may still be booting)" "{\"router\":\"omniroute\",\"count\":0}"
  fi

  # Router wiring (WARNING only, same reasoning): start-omniroute.sh's
  # backgrounded subshell ensures OmniRoute's auto-fastest carries
  # openrouter/openrouter/free and registers the local 9Router as a
  # provider whose models join that combo. A fresh boot can still be inside
  # those bounded waits when self-check runs, so an absent entry is a
  # warning, never a critical failure.
  combos_json=$(curl -s --max-time 5 "http://localhost:20128/api/combos" 2>/dev/null || echo '{}')
  if ! echo "$combos_json" | jq -e '.combos | type == "array"' >/dev/null 2>&1; then
    _warn "Router wiring" "could not read /api/combos (OmniRoute may still be starting)"
    json_add "models" "warn" "Router wiring: /api/combos unreadable" "{\"router\":\"omniroute\",\"combos\":\"unreadable\"}"
  else
    if echo "$combos_json" | jq -e '[.combos[] | select(.name=="auto-fastest") | (.models // [])[] | select(.model=="openrouter/openrouter/free")] | length > 0' >/dev/null 2>&1; then
      _ok "Router wiring" "auto-fastest includes openrouter/openrouter/free"
      json_add "models" "ok" "auto-fastest includes openrouter/openrouter/free" "{\"router\":\"omniroute\",\"combo\":\"auto-fastest\",\"model\":\"openrouter/openrouter/free\"}"
    else
      _warn "Router wiring" "auto-fastest lacks openrouter/openrouter/free (boot wiring may still be running; re-run add-ninerouter-provider)"
      json_add "models" "warn" "auto-fastest lacks openrouter/openrouter/free" "{\"router\":\"omniroute\",\"combo\":\"auto-fastest\",\"model\":\"openrouter/openrouter/free\"}"
    fi
    ninerouter_models=$(echo "$combos_json" | jq -r '[.combos[] | select(.name=="auto-fastest") | (.models // [])[] | select(.model | startswith("ninerouter/"))] | length' 2>/dev/null || echo 0)
    if [ "${ninerouter_models:-0}" -gt 0 ] 2>/dev/null; then
      _ok "Router wiring" "9Router registered: ${ninerouter_models} ninerouter/ models in auto-fastest"
      json_add "models" "ok" "9Router in auto-fastest: ${ninerouter_models} models" "{\"router\":\"omniroute\",\"combo\":\"auto-fastest\",\"provider\":\"ninerouter\",\"count\":${ninerouter_models}}"
    else
      _warn "Router wiring" "no ninerouter/ models in auto-fastest (boot wiring may still be running; re-run add-ninerouter-provider)"
      json_add "models" "warn" "no ninerouter/ models in auto-fastest" "{\"router\":\"omniroute\",\"combo\":\"auto-fastest\",\"provider\":\"ninerouter\",\"count\":0}"
    fi
  fi

  # 9Router
  models_json=$(curl -s --max-time 5 "http://localhost:7352/v1/models" 2>/dev/null || echo '{}')
  model_count=$(echo "$models_json" | jq -r '.data | length' 2>/dev/null || echo "0")

  if [ "${model_count:-0}" -gt 0 ] 2>/dev/null; then
    _ok "9Router" "${model_count} models available"
    json_add "models" "ok" "9Router: ${model_count} models" "{\"router\":\"9router\",\"count\":${model_count}}"
  else
    _warn "9Router" "no models returned from /v1/models (may still be starting)"
    json_add "models" "warn" "9Router: no models returned (may still be booting)" "{\"router\":\"9router\",\"count\":0}"
  fi

else
  echo "   (skipped)"
fi

# ── 2. Tailscale ─────────────────────────────────────────────────────────────
# WARNING only: the README contract is that boot must succeed when Tailscale
# is not logged in, so a logged-out state can never be a critical failure.
section "Tailscale"

if ! should_skip "tailscale"; then
  if ! command -v tailscale >/dev/null 2>&1; then
    _warn "Login State" "tailscale CLI not found"
    json_add "tailscale" "warn" "tailscale CLI not found" "{}"
  elif ! tailscale status --json >/dev/null 2>&1; then
    _warn "Login State" "tailscale daemon unreachable (not started or not logged in)"
    json_add "tailscale" "warn" "tailscale daemon unreachable" "{}"
  elif tailscale status --json 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null 2>&1; then
    _ok "Login State" "logged in (BackendState=Running)"
    json_add "tailscale" "ok" "logged in" "{}"
  else
    BACKEND_STATE=$(tailscale status --json 2>/dev/null | jq -r '.BackendState // "unknown"' || echo "unknown")
    _warn "Login State" "not logged in (BackendState=${BACKEND_STATE}) — run 'tailscale up'; boot does not require it"
    json_add "tailscale" "warn" "not logged in" "{\"backend_state\":\"${BACKEND_STATE}\"}"
  fi
else
  echo "   (skipped)"
fi

# ── 3. Disk ──────────────────────────────────────────────────────────────────
section "Disk"

if ! should_skip "disk"; then
  disk_raw=$(df /config 2>/dev/null | tail -1 || true)
  if [ -n "$disk_raw" ]; then
    disk_pct=$(echo "$disk_raw" | awk '{print $5}' | tr -d '%')
    disk_avail=$(echo "$disk_raw" | awk '{print $4}')
    # Convert to human-readable if block size is 1K
    if [[ "$disk_avail" =~ ^[0-9]+$ ]]; then
      disk_avail_gb=$(( disk_avail / 1024 / 1024 ))
    else
      disk_avail_gb="$disk_avail"
    fi

    if [ "$disk_pct" -ge 95 ] 2>/dev/null; then
      _fail "Usage" "${disk_pct}% used (${disk_avail_gb}G available) — CRITICAL"
      json_add "disk" "fail" "${disk_pct}% used, ${disk_avail_gb}G free" "{\"used_pct\":${disk_pct},\"available_gb\":${disk_avail_gb}}"
    elif [ "$disk_pct" -ge "$DISK_WARN_PCT" ] 2>/dev/null; then
      _warn "Usage" "${disk_pct}% used (${disk_avail_gb}G available) — threshold: ${DISK_WARN_PCT}%"
      json_add "disk" "warn" "${disk_pct}% used, ${disk_avail_gb}G free" "{\"used_pct\":${disk_pct},\"available_gb\":${disk_avail_gb},\"threshold\":${DISK_WARN_PCT}}"
    else
      _ok "Usage" "${disk_pct}% used (${disk_avail_gb}G available)"
      json_add "disk" "ok" "${disk_pct}% used, ${disk_avail_gb}G free" "{\"used_pct\":${disk_pct},\"available_gb\":${disk_avail_gb}}"
    fi
  else
    _warn "Usage" "could not read disk stats for /config"
    json_add "disk" "warn" "df failed" "{}"
  fi
else
  echo "   (skipped)"
fi

# ── Summary ──────────────────────────────────────────────────────────────────
section "Summary"
echo ""
if [ "$CRITICAL" -gt 0 ]; then
  echo "  ${RED}${BOLD}FAILED${NC} — ${CRITICAL} critical, ${WARNINGS} warning(s)"
  EXIT_CODE=2
elif [ "$WARNINGS" -gt 0 ]; then
  echo "  ${YELLOW}${BOLD}WARNINGS${NC} — ${WARNINGS} warning(s), 0 critical"
  EXIT_CODE=1
else
  echo "  ${GREEN}${BOLD}PASSED${NC} — all checks ok"
  EXIT_CODE=0
fi
echo ""

# ── Write JSON report ────────────────────────────────────────────────────────
rm -f "$REPORT_FILE" 2>/dev/null || true
cat > "$REPORT_FILE" <<EOF || true
{
  "timestamp": "$TIMESTAMP",
  "exit_code": $EXIT_CODE,
  "critical": $CRITICAL,
  "warnings": $WARNINGS,
  "checks": $JSON_RESULTS
}
EOF

exit "$EXIT_CODE"
