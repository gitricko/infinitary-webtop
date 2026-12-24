#!/usr/bin/env bash
set -euo pipefail

# infinitary-ui.sh — open the Infinitary app WINDOWED inside the webtop desktop,
# so the intelligence options (and everything else in the UI) can be configured
# by hand instead of through the headless pairing flow.
#
# Same shape as the add-*-provider helpers: idempotent, warning-not-error on
# non-fatal states, plain echoed status, and safe to run as `abc` from a
# webtop terminal — no runuser/sudo anywhere (a nested `runuser` failed with
# "command not found: runuser" on every attempt, CI run 50551442618, because
# abc's zsh PATH lacks /usr/sbin; you are already the user).
#
# What it does, and the failure mode each step prevents:
#   1. Kill whatever holds /tmp/infinitary.lock — the flock-guarded headless
#      supervisor of docker/start-infinitary.sh AND the headless app it
#      launched. ORDER MATTERS: the supervisor is a `while true` keep-alive
#      loop; kill only the app and it relaunches within
#      INF_INIT_RESTART_DELAY (5s), fighting the windowed launch for the
#      single-instance lock. The supervisor must die first, which is why this
#      scans the lock's holders instead of pattern-matching command lines
#      (the supervisor's cmdline is plain `bash` under runuser, so the old
#      README's `pkill -f 'start-infinitary'` never matched it at all).
#   2. Launch the app windowed on the webtop's display. The launch line is
#      the boot path's MINUS the `run` word — omitting `run` is what makes
#      the app windowed instead of headless. `--no-sandbox` stays for the
#      reason the boot path gives: Chromium's sandbox cannot start
#      unprivileged, and the unpackaged run reports sandbox-off and runs
#      anyway.
#
# Which display: a webtop-desktop terminal already exports DISPLAY (and
# XAUTHORITY) for the desktop session — that is used as-is. An SSH session
# has neither, and the desktop's X server is NOT necessarily :0 (the headless
# run starts its OWN private Xvfb on :0 while it runs): the fallback detects
# the webtop's Xvfb (the selkies session's, authenticated by
# /config/.XDG/Xauthority) and uses whatever display number it holds, so the
# window lands in the desktop the user can actually see on port 3000 — never
# an invisible window.
#
# Tolerant of "nothing was running": a fresh container with no subscription
# has no running first mate, and boot succeeds regardless, so finding nothing
# to kill is a normal state, not an error. Idempotent: a second run finds the
# windowed app already up and says so instead of fighting the single-instance
# lock.
#
# Usage:
#   infinitary-ui          # stop headless (if any), open the windowed app
#   infinitary-ui --help   # print this comment block
#
# Exit codes: 0 = ok (including "nothing was running"), 1 = error (build
#             missing, or the windowed app died at launch).

INF_APP_DIR="/opt/infinitary"
INF_ELECTRON="$INF_APP_DIR/node_modules/electron/dist/electron"
INF_MAIN="$INF_APP_DIR/out/main/index.js"
INF_INIT_LOCK="/tmp/infinitary.lock"
INF_UI_LOG="/tmp/infinitary-ui.log"

for a in "$@"; do
    case "$a" in
        --help|-h)
            # Range matching (not line numbers): print the title comment
            # through the end of the leading # block.
            sed -n '/^# infinitary-ui\.sh /,/^# Exit codes/{s/^# //;s/^#//;p}' "$0"
            exit 0 ;;
        *) echo "ERROR: unknown argument: $a (usage: infinitary-ui [--help])" >&2; exit 1 ;;
    esac
done

# Paths come from the same variables start-infinitary.sh uses, so this script
# does not drift if the app dir moves.
if [ ! -x "$INF_ELECTRON" ] || [ ! -f "$INF_MAIN" ]; then
    echo "ERROR: source build not found (electron: $INF_ELECTRON, main: $INF_MAIN)." >&2
    echo "       The image was built without the infinitary-build stage output." >&2
    exit 1
fi

# Print the pids of every process holding the single-instance lock open. The
# supervisor holds it on fd 9 (`flock -n 9`); the app and its helper subshells
# inherit that fd, so one scan of /proc finds every lock holder at once —
# supervisor included, which is the whole point (see the header).
lock_holders() {
    local fd pid
    for fd in /proc/[0-9]*/fd/*; do
        [ "$(readlink "$fd" 2>/dev/null)" = "$INF_INIT_LOCK" ] || continue
        pid="${fd#/proc/}"; pid="${pid%%/*}"
        [ "$pid" = "$$" ] && continue
        [ -d "/proc/$pid" ] && echo "$pid"
    done | sort -un
}

# Print the pid of the WINDOWED app: the source-build electron running the
# out/main entry WITHOUT the `run` word (the headless run has `run`; see
# start-infinitary.sh's launch line).
windowed_app_pid() {
    local p cmd
    for p in $(pgrep -f "$INF_MAIN" 2>/dev/null || true); do
        [ "$p" = "$$" ] && continue
        cmd="$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null || true)"
        case " $cmd " in
            *" $INF_MAIN run "*) ;;   # headless run — not a windowed app
            *"$INF_MAIN"*) echo "$p" ;;
        esac
    done | sort -un
}

# Idempotence: if a windowed app is ALREADY up, say so and stop — relaunching
# would just hit the single-instance lock and the app would exit "already
# open", which this script must not report as a launch failure.
W_PID="$(windowed_app_pid | tr '\n' ' ')"
if [ -n "${W_PID// /}" ]; then
    echo "[infinitary-ui] the windowed app is already running (pids: ${W_PID% }) — nothing to do."
    echo "[infinitary-ui] Look for it in the webtop desktop: http://localhost:3000 (log: $INF_UI_LOG)."
    exit 0
fi

echo "[infinitary-ui] Stopping the headless run (if any)..."
if [ -e "$INF_INIT_LOCK" ]; then
    KILLED="$(lock_holders | tr '\n' ' ')"
    if [ -n "${KILLED// /}" ]; then
        # TERM first: the app cleans up on a graceful exit.
        kill $KILLED 2>/dev/null || true
        sleep 1
        # Anything still holding the lock gets a KILL.
        STILL="$(lock_holders | tr '\n' ' ')"
        if [ -n "${STILL// /}" ]; then
            kill -9 $STILL 2>/dev/null || true
        fi
        echo "[infinitary-ui] stopped headless supervisor/run (pids: ${KILLED% })."
    else
        echo "[infinitary-ui] lock file exists but no process holds it — nothing headless is running."
    fi
else
    echo "[infinitary-ui] no headless run to stop (no lock file — the supervisor never started in this container's life)."
fi

# Which display to draw on. A webtop-desktop terminal already exports
# DISPLAY + XAUTHORITY for the desktop session — use them as-is. An SSH
# session has neither: detect the webtop's own X server (the selkies
# session's Xvfb, authenticated by /config/.XDG/Xauthority) and use whatever
# display number it holds. The headless run's private Xvfb is NOT the
# webtop desktop and is gone by the time this runs (step 1 killed it), so
# never default to :0 blindly — the window would be invisible.
SELKIES_XAUTH="/config/.XDG/Xauthority"
if [ -n "${DISPLAY:-}" ]; then
    # A webtop-desktop terminal exports DISPLAY *and* XAUTHORITY. A plain
    # `docker exec` shell has DISPLAY but no XAUTHORITY — borrow the
    # webtop session's cookie file so the window can still authenticate.
    if [ -z "${XAUTHORITY:-}" ] && [ -f "$SELKIES_XAUTH" ]; then
        export XAUTHORITY="$SELKIES_XAUTH"
        echo "[infinitary-ui] XAUTHORITY is not set — using the webtop session's ($SELKIES_XAUTH)."
    fi
    echo "[infinitary-ui] using the session's display: $DISPLAY"
elif [ -f "$SELKIES_XAUTH" ]; then
    # Identify the webtop's X server by its selkies auth file, not by the
    # first Xvfb found: while the headless run is up it owns its OWN private
    # Xvfb on :0, and that is NOT the desktop (step 1 kills it, but the
    # detection must not depend on the kill having worked).
    WEBTOP_DISPLAY="$(ps -eo args 2>/dev/null | grep '[X]vfb' | grep -F "$SELKIES_XAUTH" | sed -n 's/.*Xvfb \(:[0-9]\+\).*/\1/p' | head -1)"
    if [ -n "$WEBTOP_DISPLAY" ]; then
        DISPLAY="$WEBTOP_DISPLAY"
        export XAUTHORITY="$SELKIES_XAUTH"
        echo "[infinitary-ui] DISPLAY is not set (SSH session?) — using the webtop desktop's display $DISPLAY."
    else
        echo "WARNING: DISPLAY is not set and no webtop X server was found; defaulting to :0." >&2
        echo "         If no window appears in the webtop desktop (port 3000), open a terminal" >&2
        echo "         THERE and run infinitary-ui again — it will pick up that session's display." >&2
        DISPLAY=":0"
    fi
else
    echo "WARNING: neither DISPLAY nor $SELKIES_XAUTH found; defaulting to :0." >&2
    echo "         If no window appears in the webtop desktop (port 3000), open a terminal" >&2
    echo "         THERE and run infinitary-ui again — it will pick up that session's display." >&2
    DISPLAY=":0"
fi
export DISPLAY

echo "[infinitary-ui] Launching the app windowed on $DISPLAY (no 'run' word = windowed mode)..."
# Same env hygiene as the boot path: ELECTRON_RUN_AS_NODE would make Electron a
# bare node, APPIMAGE only rewords the packaged dialog, and
# INFINITARY_USER_DATA_DIR is the e2e "isolated" switch that would move the run
# off the release data folder — all unset here, exactly like start-infinitary.sh.
# nohup + & so the window survives this terminal closing.
nohup env -u ELECTRON_RUN_AS_NODE -u APPIMAGE \
    -u INFINITARY_USER_DATA_DIR -u FM3000_USER_DATA_DIR \
    "$INF_ELECTRON" --no-sandbox "$INF_MAIN" > "$INF_UI_LOG" 2>&1 &
UI_PID=$!
disown 2>/dev/null || true

# Bounded confirmation (seconds, not minutes): is the process still alive?
sleep 3
if ! kill -0 "$UI_PID" 2>/dev/null; then
    echo "ERROR: the windowed app exited at launch. Last lines of $INF_UI_LOG:" >&2
    tail -n 10 "$INF_UI_LOG" >&2 || true
    exit 1
fi

echo "[infinitary-ui] The Infinitary window is up (pid $UI_PID)."
echo "[infinitary-ui] Look for it in the webtop desktop: http://localhost:3000 (log: $INF_UI_LOG)."
echo "[infinitary-ui] To go back to the normal headless state, run: infinitary-headless"