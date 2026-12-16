#!/bin/bash
# self-check.sh — infinitary-webtop boot-time health diagnostics
#
# Adapted from hermes-webtop's docker/self-check.sh: same report shape
# (colored human report, section/_ok/_warn/_fail helpers, JSON summary),
# same exit codes, checks reduced to what this image actually ships
# (Webtop, CodeServer, 9Router, Tailscale, disk).
#
# Behavioural env vars (thresholds only):
#   INFINITARY_WEBTOP_SKIP_CHECKS      — comma-separated check names to skip
#     (services, tailscale, disk)
#   INFINITARY_WEBTOP_DISK_WARN_PCT    — disk % threshold for warning (default: 85)
#   INFINITARY_WEBTOP_CRITICAL_SERVICES — space-separated ports whose failure →
#     exit 2 (default: 3000 8888 7352)
#
# Exit codes:
#   0 — all checks passed
#   1 — warnings only (e.g. Tailscale not logged in, disk above threshold)
#   2 — critical failure (a service is down)
#
# Run at boot by start-selfcheck.sh as a NON-FATAL report (the init flow never
# exits on its status); CI re-runs it and fails only on exit code 2.

set -euo pipefail

# ── Config ──────────────────────────────────────────────────────────────────
SKIP_CHECKS="${INFINITARY_WEBTOP_SKIP_CHECKS:-}"
DISK_WARN_PCT="${INFINITARY_WEBTOP_DISK_WARN_PCT:-85}"
CRITICAL_SERVICES="${INFINITARY_WEBTOP_CRITICAL_SERVICES:-3000 8888 7352}"

# Port → display-name table for the Services probe. Add a port here and to
# CRITICAL_SERVICES above and it is probed on the shared budget automatically.
SERVICE_NAMES=([3000]="WebTop" [8888]="CodeServer" [7352]="9Router")

REPORT_FILE="/tmp/health-report.json"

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
