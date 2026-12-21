#!/usr/bin/env bash
# infinitary-seed-gate.sh - ONE definition of "the router is PROVEN", shared
# by the boot gate (start-infinitary.sh's backgrounded supervisor) and the
# seed helper (/usr/local/bin/seed-infinitary-data).
#
# Ready means the healthz answers AND a real, well-formed completion comes
# back through auto-fastest. A 429 (the known free-tier limit) is NOT ready:
# the caller keeps waiting inside its own bounded window.

INF_GATE_URL="${INF_GATE_URL:-http://localhost:20128}"
INF_GATE_TIMEOUT="${INF_GATE_TIMEOUT:-120}"

# omniroute_proof [deadline_epoch] - print one PROOF line and return 0 only
# when the router is proven. Without a deadline it makes ONE attempt (the
# helper path); with one it polls at 1s steps (a 429 or a still-booting
# router keeps it waiting until the deadline).
omniroute_proof() {
  local deadline="${1:-0}" out code body
  while :; do
    code="$(curl -s --max-time 3 -o /dev/null -w '%{http_code}' "$INF_GATE_URL/healthz" 2>/dev/null)"
    code="${code:-000}"
    if [ "$code" = 200 ]; then
      body="$(curl -s --max-time "$INF_GATE_TIMEOUT" "$INF_GATE_URL/v1/chat/completions" \
        -H 'Content-Type: application/json' \
        -d '{"model":"auto-fastest","messages":[{"role":"user","content":"ping"}],"max_tokens":16}' 2>/dev/null)"
      # PROVEN only on a well-formed completion: 2xx, JSON with choices[0].
      # A completion object carrying an `error` field is not one either.
      if [ "$code" = 200 ] && printf '%s' "$body" | jq -e '(.choices[0].message.content? // .choices[0].text? // empty) != null and .error == null' >/dev/null 2>&1; then
        echo "[infinitary-seed-gate] OmniRoute PROVEN: healthz 200 and auto-fastest answered a real completion"
        return 0
      fi
      out="auto-fastest completion not valid (HTTP $code): $(printf '%s' "$body" | head -c 200)"
    else
      out="healthz answered HTTP $code (not 200)"
    fi
    now="$(date +%s)"
    [ "$now" -ge "$deadline" ] && { echo "[infinitary-seed-gate] not ready: $out" >&2; return 1; }
    sleep 1
  done
}
