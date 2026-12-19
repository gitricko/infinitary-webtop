#!/bin/bash
# start-infinitary.sh - run at container boot by the lsio init (every start-*.sh
# in /custom-cont-init.d executes in filename-alphabetical order).
#
# The Infinitary app is BUILT FROM SOURCE into the image at the tag pinned by
# ARG INFINITARY_VERSION in docker/Dockerfile (issue #11, option B): the
# build stage clones infinitary-labs/infinitary-apps at the pinned tag (and
# verifies the tag resolves to ARG INFINITARY_SHA), runs
# `pnpm install --frozen-lockfile` + the production `pnpm build`, and the
# image ships out/ + node_modules + resources under /opt/infinitary.
#
# This script starts that build windowless, as the headless service the app
# supports (`<app> run` - docs/run.md, "A computer with no screen"), the same
# way an unpackaged run from source is launched: the repo's own Electron
# binary (node_modules/electron/dist/electron) with out/main/index.js as the
# default app, so `run` is read as the command word (workCommand.ts /
# runCommand.ts read it past the executable AND the entry of an unpackaged
# run - process.defaultApp is true here).
#
# WHY NOT THE .DEB ANYMORE (issue #11): the packaged app's launcher probes
# Chromium's sandbox, adds --no-sandbox where it cannot start (an unprivileged
# container), and the PACKAGED app then asks "Infinitary cannot turn its
# sandbox on here" (src/main/linuxStartup.ts: startupAsks returns [] unless
# facts.packaged). This unpackaged launch has app.isPackaged === false, so the
# dialog is structurally impossible - independent of container capabilities.
#
# --no-sandbox IS STILL PASSED on purpose: Chromium's own sandbox (not the
# dialog) cannot start in an unprivileged container, and the app's windowless
# run path reports sandbox-off and runs anyway (docs/run.md). The dialog was
# the user-visible problem; option B removes it, the flags are expected.
#
# The supervisor loop shape is unchanged (single-instance app + keep-alive
# across crashes, guarded by flock so exactly one loop per container exists);
# a second launch while one holds the data folder exits with "already open",
# so a re-run of this script is harmless.
#
# Persistence: the run opens the SAME data folder as the installed app,
# named EXPLICITLY with INFINITARY_USER_DATA_DIR=<home>/.local/share/infinitary
# (docs/saved-data-compatibility.md "A run from source"; userDataDir.ts
# userDataChoice). $HOME is on the persistent /config volume, so sign-ins,
# the first mate and saved work survive restarts and image upgrades. The app
# keeps a rollback copy of the record in before-source-run/ inside the folder
# when this build changes how it is saved (keepRecordBeforeSourceRun).
#
# WHY THE DATA DIR IS NAMED, NOT IMPLIED: an unpackaged run only takes the
# release folder when its package.json stamps it the release - otherwise it
# opens the dev folder (~/.local/share/infinitary-dev), which would fork the
# person's data in two (installed app on one folder, this run on the other).
# The checkout at the pinned tag v0.8.19 carries no build-flavor stamp and
# Electron's default-app resolution leaves the appPath's package name
# ambiguous (CI run 50421513856: the run started clean but its run marker
# never appeared at the release folder). Naming the folder makes the choice
# exact and independent of that ambiguity, and the single-instance lock still
# refuses a second app on the same folder.
#
# The app's task channel (infinitary-axi and friends) listens on an ephemeral
# loopback port of its own - there is NO fixed port to expose or probe - so
# the boot check is a process check and self-check.sh reports the same.

echo "[start-infinitary] Starting Infinitary (windowless run, source build)..."

runuser -l abc <<'EOF'
source /custom-cont-init.d/common.sh || exit 1

# Keep the Electron state dir owned by abc (the first run creates it).
mkdir -p "$HOME/.local/share"
ensure_ownership "$HOME/.local/share"

INF_APP_DIR="/opt/infinitary"
INF_ELECTRON="$INF_APP_DIR/node_modules/electron/dist/electron"
INF_MAIN="$INF_APP_DIR/out/main/index.js"
INF_INIT_LOG="/tmp/infinitary.log"
INF_INIT_LOCK="/tmp/infinitary.lock"
INF_INIT_SUPERVISOR_LOG="/tmp/infinitary-supervisor.log"
INF_INIT_RESTART_DELAY="${INF_INIT_RESTART_DELAY:-5}"

# Fail loudly at boot (into the log) if the baked build is missing - a silent
# supervisor loop would otherwise retry a path that can never appear.
if [ ! -x "$INF_ELECTRON" ] || [ ! -f "$INF_MAIN" ]; then
    echo "[start-infinitary] ERROR: source build not found (electron: $INF_ELECTRON, main: $INF_MAIN) - image built without the infinitary-build stage output?" >&2
    exit 1
fi

(
    # Survive a terminal/session hangup, as the other nohup'd services do.
    trap '' HUP

    # Single-instance guard: exit quietly if another loop already owns the lock.
    flock -n 9 || exit 0

    while true; do
        # Record the exact launch line: CI's option-B evidence reads it back
        # (unpackaged = the electron binary + the out/main entry as defaultApp;
        # no packaged marker anywhere on the line).
        echo "[start-infinitary] $(date '+%Y-%m-%dT%H:%M:%S') starting 'INFINITARY_USER_DATA_DIR=$HOME/.local/share/infinitary $INF_ELECTRON --no-sandbox $INF_MAIN run'" >> "$INF_INIT_LOG"
        # ELECTRON_RUN_AS_NODE must NOT be set (it would make Electron a bare
        # node); APPIMAGE must NOT be set (it only rewords the packaged dialog,
        # but keeping it unset keeps the unpackaged story exact).
        # The Chromium switch goes BEFORE the app entry: Electron reads its
        # own switches from argv up to the entry, and the app's `run` command
        # parser (runCommand.ts runOptions) accepts ONLY --settings/--agent
        # after `run` - a --no-sandbox after it prints the usage and exits 2
        # (CI run 50406621873 caught exactly that crash-loop).
        env -u ELECTRON_RUN_AS_NODE -u APPIMAGE \
            INFINITARY_USER_DATA_DIR="$HOME/.local/share/infinitary" \
            "$INF_ELECTRON" --no-sandbox "$INF_MAIN" run >> "$INF_INIT_LOG" 2>&1
        rc=$?
        echo "[start-infinitary] $(date '+%Y-%m-%dT%H:%M:%S') electron exited (rc=$rc), restarting in ${INF_INIT_RESTART_DELAY}s" >> "$INF_INIT_LOG"
        # Bounded backoff so a crash-looping app cannot spin hot.
        sleep "$INF_INIT_RESTART_DELAY"
    done
) 9> "$INF_INIT_LOCK" >> "$INF_INIT_SUPERVISOR_LOG" 2>&1 &

disown 2>/dev/null || true
echo "[start-infinitary] Infinitary supervisor started (log: $INF_INIT_LOG). Control it from the Infinitary desktop app: the source build answers 'link' the same way the packaged one does (see README)."
EOF