#!/bin/bash
source /custom-cont-init.d/common.sh || exit 1

# INIT-ORDER AUDIT stamps (CI's wall-time gate, budget 15s): the foreground is
# the chown + supervisor launch only; serve's healthz wait and the fresh-init
# config run in the background subshell below.
echo "[init-clock] start-omniroute.sh $(date +%s)"

# Prep nodejs npm for OmniRoute
chown abc:abc -R /usr/local/bin/omniroute

runuser -l abc <<'EOF'
source /custom-cont-init.d/common.sh || exit 1

# Prep nodejs npm for OmniRoute 
sudo rm -rf /config/.npm

# Ensure OmniRoute is owned by abc
ensure_ownership "/usr/local/lib/node_modules/omniroute/app/logs"
ensure_ownership "/usr/local/lib/node_modules/omniroute" &

# Check if OmniRoute should be initialized
[ -f "/config/.omniroute/storage.sqlite" ] && export INIT_OMNIROUTE="0" || export INIT_OMNIROUTE="1"

# Start OmniRoute
echo "[start-omniroute] Starting OmniRoute..."
export REDIS_URL=""
export OMNIROUTE_FETCH_START_TIMEOUT_CAP_MS=300000
export STREAM_READINESS_TIMEOUT_MS=300000
export STREAM_READINESS_MAX_TIMEOUT_MS=600000

# Keep-alive supervisor for OmniRoute (replaces the fire-and-forget nohup serve).
# The loop runs in the background so the fresh-init block below (healthz wait,
# requireLogin flip, combo create) keeps executing while it holds the port.
# A bare `nohup omniroute serve &` never restarted a dead serve process, leaving
# the webtop routerless until the container was rebuilt.
#
# INIT-ORDER AUDIT (the hermes-webtop pattern): the fresh-init block runs in the
# background too. The lsio init runs /custom-cont-init.d/start-*.sh in filename
# order and start-sshd.sh/start-tailscale.sh come AFTER this one alphabetically,
# so the old foreground 180-attempt healthz wait (and the unbounded combo
# retry) held those scripts' starts for minutes on a fresh volume - the captain's
# host boot log showed start-omniroute.sh itself blocking up to 180s on its own
# healthz. Only chown/env setup (instant) remains in this script's foreground.
#
# flock on a dedicated lockfile makes this loop start exactly once per container:
# a re-run of this init script (or a second boot) is a no-op while the loop is
# alive, so two loops never fight for port 20128.
# /tmp is world-writable, so the lock and log are writable by the abc user that
# this whole block runs under.
export OMNIROUTE_LOG="/tmp/omniroute.log"
export OMNIROUTE_LOCK="/tmp/omniroute.lock"
export OMNIROUTE_SUPERVISOR_LOG="/tmp/omniroute-supervisor.log"
OMNIROUTE_RESTART_DELAY="${OMNIROUTE_RESTART_DELAY:-3}"

(
    # Survive a terminal/session hangup, as the previous nohup did for the serve process.
    trap '' HUP

    # Single-instance guard: exit quietly if another loop already owns the lock.
    flock -n 9 || exit 0

    # Supervisor's own pid. `$$` reports the parent shell -- this block runs under
    # `runuser -l abc` (zsh), where $BASHPID is unset and $$ is still the parent,
    # and that parent exits once init finishes. `sh -c 'echo $PPID'` reports this
    # subshell, whose pid stays valid for the loop's whole lifetime.
    OMNIROUTE_SUPERVISOR_PID="$(sh -c 'echo $PPID')"

    # Hold the lock for the whole lifetime of the loop (fd 9 is closed on exit).
    while true; do
        echo "[start-omniroute] $(date '+%Y-%m-%dT%H:%M:%S') omniroute serve starting (supervisor pid $OMNIROUTE_SUPERVISOR_PID)" >> "$OMNIROUTE_LOG"
        # Runs in the loop's foreground (no inner nohup/background) so its exit is observed directly.
        omniroute serve --no-open --log >> "$OMNIROUTE_LOG" 2>&1
        rc=$?
        echo "[start-omniroute] $(date '+%Y-%m-%dT%H:%M:%S') omniroute serve exited (rc=$rc), restarting in ${OMNIROUTE_RESTART_DELAY}s" >> "$OMNIROUTE_LOG"
        # Bounded backoff so a crash-looping binary cannot spin hot.
        sleep "$OMNIROUTE_RESTART_DELAY"
    done
) 9> "$OMNIROUTE_LOCK" >> "$OMNIROUTE_SUPERVISOR_LOG" 2>&1 &

# Fresh-volume initialization runs in the BACKGROUND (hermes-webtop pattern:
# only instant work stays in an init script's foreground). The healthz wait is
# bounded and non-fatal, and the combo retry is bounded too: a retry loop with
# no exit path was the other half of the foreground stall - on a serve that
# never came up it would have hung this script (and every script after it)
# forever.
(
if [ "$INIT_OMNIROUTE" -eq "1" ]; then
    echo "[start-omniroute] OmniRoute is fresh. Creating auto-fastest combo..."

    # Wait for OmniRoute to be ready (bounded, non-fatal: this runs in the
    # background, so a slow serve costs nothing at boot; if it never answers,
    # the config steps are skipped loudly instead of hanging the init)
    MAX_ATTEMPTS=180
    OMNI_READY=0
    for ((attempt=1; attempt<=MAX_ATTEMPTS; attempt++)); do
        echo "[start-omniroute] Waiting for OmniRoute to be ready (attempt $attempt/$MAX_ATTEMPTS)..."
        
        if curl -s --max-time 3 -o /dev/null -w "%{http_code}" http://localhost:20128/healthz | grep -q "200"; then
            OMNI_READY=1
            break
        fi
        sleep 1
    done
    if [ "$OMNI_READY" -ne 1 ]; then
        echo "[start-omniroute] ERROR: OmniRoute did not answer /healthz within $MAX_ATTEMPTS s - skipping fresh-init config (the supervisor keeps restarting serve; re-run this script by hand once it is up)." 
        exit 1
    fi

    # Switch OmniRoute to not require login for now, can enable later
    echo "[start-omniroute] Switching OmniRoute to not require login..."
    python3 -c "
    import sqlite3
    conn = sqlite3.connect('/config/.omniroute/storage.sqlite')
    conn.execute('UPDATE key_value SET value = ? WHERE key = ?', ('false', 'requireLogin'))
    conn.commit()
    conn.close()
    "

    # Create auto-fastest combo (.50 change cli that needs --models).
    # BOUNDED retry (was unbounded): the old `while ! ...; do sleep 3; done`
    # had no exit path, so a serve that died mid-init would spin forever in
    # the foreground of this script. 40 attempts x 3s = 120s covers a healthy
    # serve's own boot; past that, fail loudly in the background log instead
    # of hanging (the supervisor restarts serve; re-run the script by hand).
    OMNI_COMBO_OK=0
    for ((combo_attempt=1; combo_attempt<=40; combo_attempt++)); do
        if omniroute combo create auto-fastest --strategy auto --models '["oc/deepseek-v4-flash-free","oc/big-pickle","opencode-zen/deepseek-v4-flash-free","opencode-zen/hy3-free","opencode-zen/mimo-v2.5-free","opencode-zen/north-mini-code-free","opencode-zen/nemotron-3-ultra-free","opencode-zen/big-pickle"]' ; then
            OMNI_COMBO_OK=1
            break
        fi
        echo "[start-omniroute] omniroute still not ready yet, retrying ($combo_attempt/40)..."
        sleep 3
    done
    if [ "$OMNI_COMBO_OK" -eq 1 ]; then
        echo "[start-omniroute] OmniRoute Combo auto-fastest created!"
    else
        echo "[start-omniroute] ERROR: combo create kept failing after 40 attempts - fresh-init config incomplete; re-run this script by hand once serve is healthy." 
        exit 1
    fi

    # Enable OmniRoute MCP if not already enabled
    # if omniroute mcp status --json 2>/dev/null | python3 -c "import sys,json;exit(0 if json.load(sys.stdin).get('enabled') else 1)"; then
    #     echo "[start-omniroute] MCP enabled"
    # else
    #     echo "[start-omniroute] Enabling MCP..."
    #     curl -s -X PATCH http://localhost:20128/api/settings \
    #         -H "Content-Type: application/json" -d '{"mcpEnabled":true}' >/dev/null
    #     echo "[start-omniroute] MCP enabled"
    # fi

    echo "[start-omniroute] OmniRoute initialization complete!"
else
    echo "[start-omniroute] OmniRoute is already initialized. Skipping..."
fi

) &
disown 2>/dev/null || true
echo "[init-clock] start-omniroute.sh $(date +%s)"
echo "[start-omniroute] fresh-init runs in the background (log: $OMNIROUTE_SUPERVISOR_LOG)"

EOF
