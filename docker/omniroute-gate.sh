#!/bin/bash
# omniroute-gate.sh - PROVE OmniRoute works, or say why it does not.
#
# "Up" means PROVEN, not just listening. Two levels, cheapest first:
#
#   probe_only   GET /healthz must answer 200. Exit 0 = the router is
#                listening; exit 1 = down. This is what the manual helper
#                (/usr/local/bin/start-infinitary) checks before deciding
#                whether to bother the user with a proof at all.
#
#   proof        everything probe_only checks, PLUS a REAL completion:
#                POST /v1/chat/completions with the seeded combo model
#                (auto-fastest) and a one-word "ping", and require a
#                well-formed completion back - HTTP 200, choices[].message
#                (or choices[].text) present, and NOT an error object /
#                auth rejection / invalid-model error. A free-tier model
#                429ing INSIDE the combo's fallback is fine (OmniRoute
#                tries the next model); the combo as a whole must yield a
#                genuine completion from at least one model. Exit 0 = the
#                router can actually serve the seeded connection; exit 1 =
#                it cannot, with the diagnosis on stdout.
#
# WHY A GATE AT ALL: the seeded connection in Infinitary points at
# http://localhost:20128/v1 with the single model id auto-fastest. If that
# combo cannot complete a call - OmniRoute started but no provider is signed
# in, every upstream 401s, the combo was never created - the app still
# "starts", but its first mate is useless: the tree's connection is not
# initialized. Rather than serve a broken connection, start-infinitary.sh's
# supervisor gates on this proof and stops (rc=65 discipline: stop loudly,
# never crash-loop, never touch the app's data) when the proof cannot pass.
#
# Used by:
#   - docker/start-infinitary.sh  (the backgrounded router gate before the
#     app's first open, and the terminal stop on bound expiry)
#   - docker/start-infinitary-manual.sh (installed as /usr/local/bin/
#     start-infinitary; the recovery helper after signing a provider in)
#
# Usage:
#   omniroute-gate.sh probe_only|proof
#
# Environment:
#   OMNIROUTE_BASE_URL   router base (default: http://localhost:20128)
#   OMNI_GATE_MODEL      combo to prove (default: auto-fastest)
#   OMNI_GATE_ATTEMPTS   proof-loop bound in seconds, 1s steps
#                        (default: 600 - generous on purpose: the proof runs
#                        BEFORE the app's first open, so on a cold boot it
#                        covers OmniRoute's own startup, the fresh-init combo
#                        create, and the provider wiring)
#   OMNI_GATE_REQ_TIMEOUT  per-request timeout seconds (default: 60; a slow
#                        free-tier model can take tens of seconds)
#   OMNI_GATE_MAX_TOKENS  max_tokens for the proof completion (default: 16)
#   OMNI_GATE_HEARTBEAT   log a "still waiting" line every N bound-steps
#                         (default: 30; 0 disables)
#   OMNI_GATE_LOG        file to append progress/diagnosis lines to
#                        (default: /tmp/infinitary.log when writable)
#   OMNI_GATE_TAG        line prefix (default: [start-infinitary])

GATE_MODE="${1:-}"
case "$GATE_MODE" in
    probe_only|proof) ;;
    *) echo "usage: $0 probe_only|proof" >&2; exit 2 ;;
esac

OMNI_BASE="${OMNIROUTE_BASE_URL:-http://localhost:20128}"
OMNI_MODEL="${OMNI_GATE_MODEL:-auto-fastest}"
OMNI_ATTEMPTS="${OMNI_GATE_ATTEMPTS:-600}"
OMNI_REQ_TIMEOUT="${OMNI_GATE_REQ_TIMEOUT:-60}"
OMNI_MAX_TOKENS="${OMNI_GATE_MAX_TOKENS:-16}"
OMNI_HEARTBEAT="${OMNI_GATE_HEARTBEAT:-30}"
OMNI_LOG="${OMNI_GATE_LOG:-/tmp/infinitary.log}"
OMNI_TAG="${OMNI_GATE_TAG:-[start-infinitary]}"
# Marker whose presence means the proof PASSED this container's life. Lives
# in /tmp like the other boot hints: it records a state, never user data.
OMNI_MARKER="${OMNI_GATE_MARKER:-/tmp/infinitary-omni-route-up}"

# The target must be WRITABLE-OR-CREATABLE: `[ -w ]` is false for a file
# that does not exist yet, which silently sent every gate line to
# /dev/null (the empty /tmp/infinitary.log on rounds 2-3 - the log the
# supervisor pointed the gate at never existed when the gate checked).
# Create it (or fall back to the supervisor log, then /dev/null) instead.
if [ ! -f "$OMNI_LOG" ]; then
    : >> "$OMNI_LOG" 2>/dev/null || true
fi
[ -w "$OMNI_LOG" ] || OMNI_LOG=/dev/null

# Every gate line carries its own ISO timestamp: the gate's log and the
# app log are separate files, so CI compares the PROOF line's timestamp
# against the launch line's to assert proof-before-launch.
log() { printf '%s %s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$OMNI_TAG" "$*" >> "$OMNI_LOG"; }

# One proof attempt. Sets the globals below; returns 0 only on a PROVEN
# router:
#   LAST_CODE     HTTP status of the completion call (000 = unreachable)
#   LAST_ERROR    one-line diagnosis for the log
#   PROOF_MODEL   the model id the completion claims to come from (or "?")
# A per-model 429 INSIDE the combo is absorbed by OmniRoute's fallback, so a
# 429 here means the WHOLE combo refused - which is a gate failure for this
# attempt (the caller keeps retrying within its bound).
proof_once() {
    local body code
    body="/tmp/.omni-gate-body.$$"
    code="$(curl -s --max-time "$OMNI_REQ_TIMEOUT" -o "$body" -w '%{http_code}' \
        -X POST "${OMNI_BASE}/v1/chat/completions" \
        -H 'Content-Type: application/json' \
        -d "{\"model\":\"${OMNI_MODEL}\",\"messages\":[{\"role\":\"user\",\"content\":\"ping\"}],\"max_tokens\":${OMNI_MAX_TOKENS}}" \
        2>/dev/null || echo 000)"
    LAST_CODE="$code"
    LAST_ERROR=""
    PROOF_MODEL="?"

    if [ "$code" != "200" ]; then
        # Distinguish "the router is not there / not an LLM gateway" from
        # "the gateway is there but refused". 401/403 = no provider signed
        # in or its key is rejected; anything 4xx/5xx with an error body =
        # invalid API call / upstream failure the combo could not absorb.
        local brief
        brief="$(head -c 300 "$body" 2>/dev/null | tr '\n' ' ')"
        case "$code" in
            000) LAST_ERROR="OmniRoute ${OMNI_BASE} did not answer the completion call" ;;
            401|403) LAST_ERROR="completion rejected (HTTP $code) - auth failure: no provider signed in, or the stored credential is invalid (${brief})" ;;
            *) LAST_ERROR="completion failed (HTTP $code): ${brief}" ;;
        esac
        rm -f "$body"
        return 1
    fi

    # HTTP 200, but the body must be a genuine completion - not an error
    # object smuggled with a 200, and not an invalid-model/auth error body.
    if jq -e '.error' "$body" >/dev/null 2>&1; then
        LAST_ERROR="completion body carries an error object: $(jq -c '.error' "$body" 2>/dev/null | head -c 250)"
        rm -f "$body"
        return 1
    fi
    if jq -e '(.choices | type == "array" and length > 0) or (.content != null)' "$body" >/dev/null 2>&1; then
        PROOF_MODEL="$(jq -r '.model // "?"' "$body" 2>/dev/null || echo '?')"
        rm -f "$body"
        return 0
    fi
    LAST_ERROR="HTTP 200 but no completion in the body (no choices/content): $(head -c 300 "$body" 2>/dev/null | tr '\n' ' ')"
    rm -f "$body"
    return 1
}

# ── probe_only ───────────────────────────────────────────────────────────────
if [ "$GATE_MODE" = "probe_only" ]; then
    if curl -s --max-time 5 -o /dev/null -w '%{http_code}' "${OMNI_BASE}/healthz" 2>/dev/null | grep -q 200; then
        exit 0
    fi
    exit 1
fi

# ── proof ────────────────────────────────────────────────────────────────────
# Bounded loop, 1s steps (OMNI_GATE_ATTEMPTS seconds total). Each iteration:
# healthz must be 200, then the real completion must come back well-formed.
# On success: write the marker (it now means PROVEN) and log the proof line.
# On bound expiry: return 1 with LAST_ERROR carrying the last diagnosis.
attempt=1
while [ "$attempt" -le "$OMNI_ATTEMPTS" ]; do
    if curl -s --max-time 3 -o /dev/null -w '%{http_code}' "${OMNI_BASE}/healthz" 2>/dev/null | grep -q 200; then
        if proof_once; then
            touch "$OMNI_MARKER" 2>/dev/null || true
            log "OmniRoute PROVEN: /healthz 200 and the '${OMNI_MODEL}' combo completed a real request (served by ${PROOF_MODEL}, HTTP 200, attempt ${attempt}/${OMNI_ATTEMPTS}) - the seeded connection has a working router."
            exit 0
        fi
        # Router is listening but the proof failed - keep the LAST diagnosis
        # for the terminal report; loop on (a slow combo create, a provider
        # being signed in, a transient upstream refusal are all normal here).
        LAST_DIAGNOSIS="$LAST_ERROR (healthz 200)"
    else
        LAST_DIAGNOSIS="OmniRoute /healthz is not answering 200 at ${OMNI_BASE}"
    fi
    if [ "$OMNI_HEARTBEAT" -gt 0 ] && [ $((attempt % OMNI_HEARTBEAT)) -eq 0 ]; then
        log "OmniRoute proof still waiting (${attempt}/${OMNI_ATTEMPTS}s): ${LAST_DIAGNOSIS:-no attempts yet}"
    fi
    sleep 1
    attempt=$((attempt + 1))
done

LAST_ERROR="${LAST_DIAGNOSIS:-OmniRoute never became provable}"
log "OmniRoute proof FAILED after ${OMNI_ATTEMPTS}s: ${LAST_ERROR}"
exit 1