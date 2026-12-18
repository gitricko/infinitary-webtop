#!/bin/bash
# start-infinitary.sh - run at container boot by the lsio init (every start-*.sh
# in /custom-cont-init.d executes in filename-alphabetical order).
#
# The Infinitary app (.deb) is baked into the image at the version pinned by
# ARG INFINITARY_VERSION in docker/Dockerfile - no docker cp, no manual install.
# This script starts it windowless, as the headless service the app supports:
#   infinitary run   (docs: "A computer with no screen" - the whole app, its
#                    first mate, crew and scheduler, with no window; the
#                    packaged app starts its own Xvfb display for hidden
#                    pages when the session has none)
# It is controlled from the Infinitary desktop app on another computer
# (`infinitary link` prints the one-time join link), exactly as the app's
# own headless docs describe.
#
# Why a supervisor loop and not a bare launch:
#   * the app is a single-instance app - a second `run` exits while one holds
#     the data folder, so a re-run of this script is harmless;
#   * the loop keeps the app alive across crashes, the same keep-alive shape
#     as start-omniroute.sh, guarded by flock so exactly one loop per
#     container exists.
#
# Persistence: the app keeps its state in ~/.local/share/infinitary (Electron
# userData; the `run` marker is run.json there). $HOME is on the persistent
# /config volume, so sign-ins, the first mate and saved work survive restarts
# and image upgrades.
#
# The app's task channel (infinitary-axi and friends) listens on an ephemeral
# loopback port of its own - there is NO fixed port to expose or probe - so
# the boot check is a process check and self-check.sh reports the same.

echo "[start-infinitary] Starting Infinitary (windowless run)..."

runuser -l abc <<'EOF'
source /custom-cont-init.d/common.sh || exit 1

# Keep the Electron state dir owned by abc (the first run creates it).
mkdir -p "$HOME/.local/share"
ensure_ownership "$HOME/.local/share"

INF_INIT_LOG="/tmp/infinitary.log"
INF_INIT_LOCK="/tmp/infinitary.lock"
INF_INIT_SUPERVISOR_LOG="/tmp/infinitary-supervisor.log"
INF_INIT_RESTART_DELAY="${INF_INIT_RESTART_DELAY:-5}"

(
    # Survive a terminal/session hangup, as the other nohup'd services do.
    trap '' HUP

    # Single-instance guard: exit quietly if another loop already owns the lock.
    flock -n 9 || exit 0

    while true; do
        echo "[start-infinitary] $(date '+%Y-%m-%dT%H:%M:%S') starting 'infinitary run'" >> "$INF_INIT_LOG"
        # The package's launcher picks the Chromium sandbox mode for the
        # environment (falls back to --no-sandbox where user namespaces are
        # unavailable, as in a default Docker container).
        /usr/bin/infinitary run >> "$INF_INIT_LOG" 2>&1
        rc=$?
        echo "[start-infinitary] $(date '+%Y-%m-%dT%H:%M:%S') infinitary run exited (rc=$rc), restarting in ${INF_INIT_RESTART_DELAY}s" >> "$INF_INIT_LOG"
        # Bounded backoff so a crash-looping app cannot spin hot.
        sleep "$INF_INIT_RESTART_DELAY"
    done
) 9> "$INF_INIT_LOCK" >> "$INF_INIT_SUPERVISOR_LOG" 2>&1 &

disown 2>/dev/null || true
echo "[start-infinitary] Infinitary supervisor started (log: $INF_INIT_LOG). Control it from the Infinitary desktop app: 'infinitary link' prints the join link."
EOF