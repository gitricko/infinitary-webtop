#!/usr/bin/env bash
set -euo pipefail

# infinitary-headless.sh — put the Infinitary app back into the container's
# normal headless state: kill the windowed app (opened by infinitary-ui) and
# re-establish the flock-guarded keep-alive supervisor that docker/
# start-infinitary.sh starts at boot, so the windowless `run` is alive again
# and survives crashes — WITHOUT restarting the container.
#
# Same shape as the add-*-provider helpers: idempotent, warning-not-error on
# non-fatal states, plain echoed status, and safe to run as `abc` from a
# webtop terminal — no runuser/sudo anywhere (a nested `runuser` failed with
# "command not found: runuser" on every attempt, CI run 50551442618, because
# abc's zsh PATH lacks /usr/sbin; you are already the user).
#
# Why the supervisor is re-established IN PLACE instead of "restart the
# container" (the README's old answer):
#   - start-infinitary.sh is a rooted init script (runuser + chown in its
#     foreground), so it cannot simply be re-invoked as abc.
#   - But its supervisor half is small and self-contained: a flock-guarded
#     `while true` loop around the same launch line. Re-running THAT as the
#     current user is safe and idempotent — the flock means a second loop
#     exits quietly (`flock -n 9 || exit 0`), exactly like the boot script's
#     own guard, so double-running this helper cannot stack supervisors.
#   - The boot-time extras (account-store seed, settings-row applier,
#     OmniRoute watcher) are deliberately NOT repeated: their markers live in
#     /tmp and the seed is idempotent anyway, and none of them belong to
#     "keep the app alive".
#
# What it does, and the failure mode each step prevents:
#   1. Kill the windowed app (cmdline = the source-build electron + the
#      out/main entry, WITHOUT the `run` word). If a boot supervisor is still
#      holding the lock, kill it too — otherwise it would race this script's
#      own supervisor for the single-instance lock and the two would fight.
#   2. Re-launch the supervisor loop in the background (flock-guarded, same
#     launch line as boot, same rc=65 terminal-refusal stop). Without this,
#     killing the windowed app would leave the container with NO Infinitary
#     running at all — the exact state the README said only a container
#     restart could undo.
#   3. Confirm the headless run is genuinely back before reporting success:
#     the app's `run` marker (~/.config/infinitary/run.json, with a
#     ~/.local/share/infinitary fallback — the same resolution self-check.sh
#     uses) must name a LIVE pid whose cmdline is the
#     headless launch (the `run` word present). Bounded wait, then a warning
#     with the log paths — never a silent fake success.
#
# Idempotent: run it twice and the second run finds the headless run already
# alive and says so (its supervisor holds the lock; a second loop would exit
# quietly anyway).
#
# Usage:
#   infinitary-headless          # kill windowed app, restore headless run
#   infinitary-headless --help   # print this comment block
#
# Exit codes: 0 = ok (including "already headless"), 1 = error (build
#             missing, or the supervisor could not be re-established).

INF_APP_DIR="/opt/infinitary"
INF_ELECTRON="$INF_APP_DIR/node_modules/electron/dist/electron"
INF_MAIN="$INF_APP_DIR/out/main/index.js"
INF_INIT_LOG="/tmp/infinitary.log"
INF_INIT_LOCK="/tmp/infinitary.lock"
INF_SUPERVISOR_LOG="/tmp/infinitary-supervisor.log"
INF_RESTART_DELAY="${INF_INIT_RESTART_DELAY:-5}"
# Same resolution as self-check.sh: the run marker normally lives under
# ~/.config/infinitary, but ~/.local/share/infinitary (the older Electron/
# appData layout) is also accepted, so the confirmation never looks in the
# wrong directory and warns spuriously about a run that is actually alive.
INF_DATA_DIR="${HOME%/}/.config/infinitary"
[ -f "${HOME%/}/.local/share/infinitary/run.json" ] && INF_DATA_DIR="${HOME%/}/.local/share/infinitary"
INF_RUN_MARKER="$INF_DATA_DIR/run.json"
INF_WAIT_ATTEMPTS="${INF_WAIT_ATTEMPTS:-30}"

for a in "$@"; do
    case "$a" in
        --help|-h)
            # Range matching (not line numbers): print the title comment
            # through the end of the leading # block.
            sed -n '/^# infinitary-headless\.sh /,/^# Exit codes/{s/^# //;s/^#//;p}' "$0"
            exit 0 ;;
        *) echo "ERROR: unknown argument: $a (usage: infinitary-headless [--help])" >&2; exit 1 ;;
    esac
done

# Paths come from the same variables start-infinitary.sh uses, so this script
# does not drift if the app dir moves.
if [ ! -x "$INF_ELECTRON" ] || [ ! -f "$INF_MAIN" ]; then
    echo "ERROR: source build not found (electron: $INF_ELECTRON, main: $INF_MAIN)." >&2
    echo "       The image was built without the infinitary-build stage output." >&2
    exit 1
fi

# Print the pids of every process holding the single-instance lock open (the
# supervisor holds it on fd 9; the app and its helper subshells inherit it).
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
        cmd="$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null || true)"
        case " $cmd " in
            *" $INF_MAIN run "*) ;;   # headless run — not this script's target
            *"$INF_MAIN"*) echo "$p" ;;
        esac
    done | sort -un
}

# Idempotence fast path: if the headless run is ALREADY alive on the boot
# launch line, there is nothing to restore — say so and stop, instead of
# pointlessly restarting a healthy app.
RUN_PID="$(jq -r '.pid // empty' "$INF_RUN_MARKER" 2>/dev/null || true)"
if [ -n "$RUN_PID" ] && kill -0 "$RUN_PID" 2>/dev/null; then
    RUN_CMD="$(tr '\0' ' ' < "/proc/$RUN_PID/cmdline" 2>/dev/null || true)"
    case " $RUN_CMD " in
        *" $INF_MAIN run "*)
            echo "[infinitary-headless] the headless run is already alive (pid $RUN_PID) — nothing to do."
            exit 0 ;;
    esac
fi

echo "[infinitary-headless] Stopping the windowed app (if any)..."
W_PID="$(windowed_app_pid | tr '\n' ' ')"
if [ -n "${W_PID// /}" ]; then
    kill $W_PID 2>/dev/null || true
    sleep 1
    STILL="$(windowed_app_pid | tr '\n' ' ')"
    if [ -n "${STILL// /}" ]; then
        kill -9 $STILL 2>/dev/null || true
    fi
    echo "[infinitary-headless] stopped windowed app (pids: ${W_PID% })."
else
    echo "[infinitary-headless] no windowed app running — nothing to stop."
fi

# A boot supervisor still holding the lock would race this script's own
# supervisor for the single-instance lock (and could relaunch a headless run
# under it). Stop it too; the loop below re-establishes exactly one.
SUP_PID="$(lock_holders | tr '\n' ' ')"
if [ -n "${SUP_PID// /}" ]; then
    kill $SUP_PID 2>/dev/null || true
    sleep 1
    STILL="$(lock_holders | tr '\n' ' ')"
    if [ -n "${STILL// /}" ]; then
        kill -9 $STILL 2>/dev/null || true
    fi
    echo "[infinitary-headless] stopped leftover supervisor/run (pids: ${SUP_PID% })."
fi

echo "[infinitary-headless] Re-establishing the headless supervisor (flock-guarded, same launch line as boot)..."
# The supervisor half of start-infinitary.sh, re-run as the current user:
# flock-guarded so a second loop exits quietly, the same launch line as boot
# (unpackaged electron + out/main entry + `run`), the same rc=65 terminal-
# refusal stop (commit 2f6cbca: never crash-loop into a refused data folder),
# and the same bounded backoff so a crash-looping app cannot spin hot. The
# boot-time extras (seed, row applier, OmniRoute watcher) are not repeated —
# see the header. nohup + & so it survives this terminal closing.
(
    trap '' HUP
    flock -n 9 || exit 0
    while true; do
        echo "[infinitary-headless] $(date '+%Y-%m-%dT%H:%M:%S') starting '$INF_ELECTRON --no-sandbox $INF_MAIN run'" >> "$INF_INIT_LOG"
        env -u ELECTRON_RUN_AS_NODE -u APPIMAGE \
            -u INFINITARY_USER_DATA_DIR -u FM3000_USER_DATA_DIR \
            "$INF_ELECTRON" --no-sandbox "$INF_MAIN" run >> "$INF_INIT_LOG" 2>&1
        rc=$?
        echo "[infinitary-headless] $(date '+%Y-%m-%dT%H:%M:%S') electron exited (rc=$rc), restarting in ${INF_RESTART_DELAY}s" >> "$INF_INIT_LOG"
        # rc=65 is RUN_REFUSED_EXIT and it is TERMINAL (same contract as the
        # boot supervisor): stop, loudly, instead of crash-looping.
        if [ "$rc" -eq 65 ]; then
            echo "[infinitary-headless] ERROR: the app REFUSED to start (rc=65) — not restarting; see $INF_INIT_LOG." >> "$INF_INIT_LOG"
            exit 1
        fi
        sleep "$INF_RESTART_DELAY"
    done
) 9> "$INF_INIT_LOCK" >> "$INF_SUPERVISOR_LOG" 2>&1 &
disown 2>/dev/null || true

# Confirm the headless run is genuinely back before claiming success: the
# app's `run` marker (the same file self-check.sh reads) must name a LIVE pid
# whose cmdline is the headless launch — `run` present, source-build path.
# Bounded: INF_WAIT_ATTEMPTS seconds, then a warning with the log paths.
echo "[infinitary-headless] Waiting for the headless run to come back (marker: $INF_RUN_MARKER)..."
for _ in $(seq 1 "$INF_WAIT_ATTEMPTS"); do
    if [ -f "$INF_RUN_MARKER" ]; then
        RUN_PID="$(jq -r '.pid // empty' "$INF_RUN_MARKER" 2>/dev/null || true)"
        if [ -n "$RUN_PID" ] && kill -0 "$RUN_PID" 2>/dev/null; then
            RUN_CMD="$(tr '\0' ' ' < "/proc/$RUN_PID/cmdline" 2>/dev/null || true)"
            case " $RUN_CMD " in
                *" $INF_MAIN run "*)
                    echo "[infinitary-headless] headless run is back (pid $RUN_PID): $RUN_CMD"
                    echo "[infinitary-headless] logs: $INF_INIT_LOG (app), $INF_SUPERVISOR_LOG (supervisor). Verify with: self-check"
                    exit 0 ;;
            esac
        fi
    fi
    sleep 1
done

echo "WARNING: the headless run has not confirmed itself within ${INF_WAIT_ATTEMPTS}s." >&2
echo "         The supervisor is running (log: $INF_SUPERVISOR_LOG); the app's own log is $INF_INIT_LOG." >&2
echo "         Check those, or run 'self-check', before assuming the headless state is restored." >&2
exit 1