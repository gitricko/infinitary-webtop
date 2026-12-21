#!/usr/bin/env bash
set -euo pipefail

# start-infinitary-manual.sh — the MANUAL recovery twin of the boot-time
# router gate, installed as /usr/local/bin/start-infinitary.
#
# The contract (README, "The Infinitary app"): Infinitary runs only on a
# PROVEN router. start-infinitary.sh's supervisor proves OmniRoute at boot -
# /healthz 200 AND a real completion through the auto-fastest combo (see
# /usr/local/bin/omniroute-gate) - and STOPS with a diagnosis instead of
# serving a broken connection when that proof cannot pass. The usual cause is
# a fresh OmniRoute volume whose free-tier providers need signing in; the
# recovery is: sign a provider into OmniRoute, then run this helper. No
# container restart needed.
#
# What it does:
#   1. check OmniRoute's /healthz; if it is DOWN, print how to reach
#      OmniRoute's UI and exit non-zero (there is nothing to prove yet);
#   2. run the SAME proof the boot gate runs (the shared
#      /usr/local/bin/omniroute-gate script, bounded by OMNI_GATE_ATTEMPTS);
#   3. on proof: (re)launch the Infinitary supervisor via the existing
#      mechanism - /custom-cont-init.d/start-infinitary.sh, whose flock makes
#      a second launch a no-op while a supervisor already owns the app - and
#      report; on proof failure: print the diagnosis and exit non-zero.
#
# Idempotent: safe to run repeatedly. If a supervisor is already running with
# a proven router, the launch step is a harmless no-op and the proof still
# runs, so the helper doubles as a "is my router actually working?" check.
#
# Usage:
#   start-infinitary            # check + prove + (re)launch
#   start-infinitary --help
#
# Environment:
#   OMNI_GATE_ATTEMPTS   proof bound in seconds (default 600 via
#                        omniroute-gate; the helper overrides to 120 - by the
#                        time the user runs this, the router should already
#                        be up and a proof should take seconds)

for a in "$@"; do
    case "$a" in
        --help|-h)
            # Range matching (not line numbers): print the purpose comment
            # through the end of the leading # block (same pattern as
            # add-tailscale-provider's --help).
            sed -n '/^# start-infinitary-manual\.sh /,/^# Environment:/{s/^# \{0,1\}//;p}' "$0"
            exit 0 ;;
        *) echo "ERROR: unknown flag: $a (only --help)" >&2; exit 2 ;;
    esac
done

GATE=/usr/local/bin/omniroute-gate
BOOT_SCRIPT=/custom-cont-init.d/start-infinitary.sh
OMNI_BASE="${OMNIROUTE_BASE_URL:-http://localhost:20128}"

if [ ! -x "$GATE" ]; then
    echo "ERROR: $GATE not found - the image does not carry the router-gate helper." >&2
    exit 1
fi

echo "[start-infinitary] Checking OmniRoute (${OMNI_BASE}/healthz)..."
if ! "$GATE" probe_only; then
    echo "ERROR: OmniRoute is not answering at ${OMNI_BASE}."
    echo "  Start/repair OmniRoute first, then re-run this helper."
    echo "  OmniRoute's UI (sign providers in there): http://localhost:20128 -"
    echo "  from a browser on the Docker host, or inside webtop (port 3000),"
    echo "  or over SSH: ssh -p 2244 <host> then browse to localhost:20128."
    echo "  If the serve process itself is dead, check /tmp/omniroute.log and"
    echo "  /tmp/omniroute-supervisor.log (its supervisor restarts serve on its own)."
    exit 1
fi

echo "[start-infinitary] OmniRoute is up. Proving the auto-fastest combo can complete a real request (bounded)..."
# Heartbeat 10s: with a 120s bound the operator still sees the gate's
# "still waiting" lines (the wait is never silent) but is not spammed.
if ! OMNI_GATE_ATTEMPTS="${OMNI_GATE_ATTEMPTS:-120}" OMNI_GATE_HEARTBEAT="${OMNI_GATE_HEARTBEAT:-10}" OMNI_GATE_TAG="[start-infinitary-manual]" "$GATE" proof; then
    echo
    echo "ERROR: OmniRoute is listening but the proof FAILED - the seeded connection"
    echo "  could not get a real completion through the auto-fastest combo."
    echo "  The most common cause is a fresh OmniRoute with no signed-in provider:"
    echo "  sign one in at ${OMNI_BASE} (the UI), then re-run: start-infinitary"
    echo "  Diagnosis lines: /tmp/infinitary-gate.log (the gate's own), /tmp/infinitary.log, /tmp/omniroute.log"
    exit 1
fi

echo "[start-infinitary] Router PROVEN. (Re)launching the Infinitary supervisor..."
# The boot script's own launch path (foreground = store copy + supervisor
# launch; the supervisor's flock makes this a no-op when one already runs,
# and its gate re-proves before the app's next open either way). Run as root
# when invoked as root (it uses runuser for abc); when already abc, run it
# directly - runuser is root-only.
if [ ! -x "$BOOT_SCRIPT" ]; then
    echo "ERROR: $BOOT_SCRIPT not found - this image does not carry the Infinitary boot script." >&2
    exit 1
fi
if [ "$(id -u)" -eq 0 ]; then
    runuser -l abc -c "$BOOT_SCRIPT"
else
    "$BOOT_SCRIPT"
fi

echo "[start-infinitary] Done. The supervisor gates on this same proof before the app serves;"
echo "  watch /tmp/infinitary-gate.log for the 'OmniRoute PROVEN' line and /tmp/infinitary.log for the launch line."