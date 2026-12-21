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
# Persistence: the run opens the SAME data folder as the installed app -
# <appData>/infinitary (userDataDir.ts: an unpackaged, non-isolated run takes
# the release flavor's folder; docs/saved-data-compatibility.md "A run from
# source"), and Electron's appData on Linux follows XDG: <home>/.config/
# infinitary (CI run 50429248711's data-area dump found the marker there).
# In this image abc's home IS the persistent /config volume
# (LinuxServer.io maps abc's home there), so sign-ins, the first mate and
# saved work survive restarts and image upgrades. The app keeps a rollback
# copy of the record in before-source-run/ inside the folder when this build
# changes how it is saved (keepRecordBeforeSourceRun).
#
# A run must NOT set INFINITARY_USER_DATA_DIR (CI run 50424366239): that is
# the e2e "isolated" switch - it moves the run to the development flavor,
# changes its background labels, and (CI run 50421513856) left the release
# folder's run marker absent while the app ran clean on another folder.
# Unset and unswitched, the unpackaged run takes the release folder on its
# own.
#
# The app's task channel (infinitary-axi and friends) listens on an ephemeral
# loopback port of its own - there is NO fixed port to expose or probe - so
# the boot check is a process check and self-check.sh reports the same.

# WHY NOTHING HERE WAITS FOR OMNIROUTE (init-order audit; the hermes-webtop
# pattern): every /custom-cont-init.d/start-*.sh must return in seconds, or the
# lsio init runs its scripts one after another and each wait delays every
# script alphabetically AFTER it. The lsio init order is fixed by FILENAME -
# start-infinitary.sh (i) always runs BEFORE start-omniroute.sh (o) - so a
# foreground wait for OmniRoute's /healthz here could NEVER succeed on a cold
# boot: it burned its full 180 s budget on every fresh container (the captain's
# host boot log: "WARNING: OmniRoute did not answer within 180 s") while
# start-sshd/start-tailscale stood behind it. The wait is gone; everything that
# depended on the router being up moved INTO the backgrounded supervisor half
# below, where a bounded, non-fatal probe costs the boot nothing.
# What the old wait was FOR, and where it lives now:
#   - the seed: the backgrounded supervisor half gates BOTH seed halves on a
#     PROVEN router (healthz + a real completion, shared proof in
#     /usr/local/bin/infinitary-seed-gate) and seeds only on proof. A
#     container whose router never proves still boots - the app runs, seedless,
#     at its first-run gate; fix OmniRoute then run seed-infinitary-data.
#   - the seeded rows landing in the DB: applied once the app has migrated
#     its schema (unchanged behaviour, still idempotent, still asserted in CI
#     by reading firstmate-model back out).
# hermes-webtop reference: services are nohup'd or supervisor-looped into the
# background there and only short bounded verification runs in the foreground.
#
# INIT-ORDER AUDIT stamps (CI's wall-time gate, budget 30s): the epoch lines
# below bracket this script's foreground work - it is launch-only; the seed
# gate and the supervisor live in the backgrounded half. Anything slower than
# the budget is a foreground wait that belongs in the backgrounded half.
echo "[init-clock] start-infinitary.sh $(date +%s)"

# Nothing is installed in this script's foreground any more: BOTH seed halves
# (store + rows) are gated on a PROVEN router in the backgrounded supervisor
# below. /config is still never touched at build time (named-volume shadowing;
# uid 911 vs abc - CI run 50542155885), and the gate installs everything as
# abc. The DB rows still wait for the app's migrated schema (a pre-boot seed
# must not create the settings table: CI run 50544720664, rc=65 crash loop).

# The SEED (connection store + settings rows) is GATED on a proven router:
# healthz 200 AND one real completion through auto-fastest (a 429 - the known
# free-tier limit - is not proven). The gate runs in the BACKGROUNDED
# supervisor below on a bounded window, so this script's foreground grows no
# wait (init-order audit unchanged). Not proven within the window: seed
# NOTHING - the app still starts, at its first-run gate exactly like an
# unseeded container; the log names the one-line recovery
# (`seed-infinitary-data` after fixing OmniRoute - no restart needed).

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
# Marker for "the settings rows have been applied since the app created its
# schema" (see the loop below). Lives in /tmp: it is a boot-time hint, not
# user data, and the row seed is idempotent anyway.
INF_ROWS_APPLIED="/tmp/infinitary-rows-applied"
# How long the row-applier waits (1s steps) for the app's first open to create
# the schema, once the router has been proven. Generous: the app migrates on
# its first open.
INF_ROWS_WAIT_ATTEMPTS="${INF_ROWS_WAIT_ATTEMPTS:-120}"
# How long the router gate (below) waits for OmniRoute to be PROVEN before
# giving up and letting the app run unseeded. Non-fatal by design.
INF_SEED_GATE_ATTEMPTS="${INF_SEED_GATE_ATTEMPTS:-300}"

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
        # THE SEED GATE: wait (bounded, 1s steps) for the router to be PROVEN
        # - healthz 200 AND a real auto-fastest completion, shared proof in
        # /usr/local/bin/infinitary-seed-gate. On proof: install the store
        # (idempotent file copy) and apply the settings rows through the
        # existing row-applier shape (the rows need the app's migrated
        # schema, so the applier still waits for firstmate.db). On window
        # expiry: seed NOTHING and log the recovery line - the app is
        # already running and reaches its first-run gate unseeded.
        if [ ! -f "$INF_ROWS_APPLIED" ]; then
            # Heartbeat FIRST, written directly to the CI-read log: if this
            # line is absent from /tmp/infinitary.log, the gate subshell never
            # ran at all (that is a different failure from a missing verdict).
            echo "[start-infinitary] seed gate starting (bound ${INF_SEED_GATE_ATTEMPTS}s, log $INF_INIT_LOG)" >> "$INF_INIT_LOG"
            (
                _proof_deadline=$(( $(date +%s) + INF_SEED_GATE_ATTEMPTS ))
                source /usr/local/bin/infinitary-seed-gate
                if omniroute_proof "$_proof_deadline" >> "$INF_INIT_LOG" 2>&1; then
                    # No `runuser` here: this loop already runs AS abc, and
                    # abc's PATH has no /usr/sbin (CI run 50551442618).
                    echo "[start-infinitary] router proven - seeding Infinitary data" >> "$INF_INIT_LOG"
                    if HOME=/config /usr/local/bin/seed-infinitary \
                        --data-dir "$HOME/.config/infinitary" --no-accounts >> "$INF_INIT_LOG" 2>&1; then
                        echo "[start-infinitary] connection store installed" >> "$INF_INIT_LOG"
                    fi
                    for _ in $(seq 1 "$INF_ROWS_WAIT_ATTEMPTS"); do
                        if [ -f "$HOME/.config/infinitary/firstmate.db" ] \
                            && /usr/local/bin/seed-infinitary \
                                --data-dir "$HOME/.config/infinitary" \
                                --only-rows --allow-running >> "$INF_INIT_LOG" 2>&1; then
                            touch "$INF_ROWS_APPLIED"
                            echo "[start-infinitary] settings rows applied after the app's first open." >> "$INF_INIT_LOG"
                            break
                        fi
                        sleep 1
                    done
                else
                    echo "[start-infinitary] router not proven within ${INF_SEED_GATE_ATTEMPTS}s - starting unseeded; fix OmniRoute (sign a provider in) then run seed-infinitary-data - no container restart needed." >> "$INF_INIT_LOG"
                fi
            ) &
        fi

        # Record the exact launch line: CI's option-B evidence reads it back
        # (unpackaged = the electron binary + the out/main entry as defaultApp;
        # no packaged marker anywhere on the line).
        echo "[start-infinitary] $(date '+%Y-%m-%dT%H:%M:%S') starting '$INF_ELECTRON --no-sandbox $INF_MAIN run'" >> "$INF_INIT_LOG"
        # ELECTRON_RUN_AS_NODE must NOT be set (it would make Electron a bare
        # node); APPIMAGE must NOT be set (it only rewords the packaged dialog,
        # but keeping it unset keeps the unpackaged story exact).
        # The Chromium switch goes BEFORE the app entry: Electron reads its
        # own switches from argv up to the entry, and the app's `run` command
        # parser (runCommand.ts runOptions) accepts ONLY --settings/--agent
        # after `run` - a --no-sandbox after it prints the usage and exits 2
        # (CI run 50406621873 caught exactly that crash-loop).
        # INFINITARY_USER_DATA_DIR is NOT set here (see the header note).
        env -u ELECTRON_RUN_AS_NODE -u APPIMAGE \
            -u INFINITARY_USER_DATA_DIR -u FM3000_USER_DATA_DIR \
            "$INF_ELECTRON" --no-sandbox "$INF_MAIN" run >> "$INF_INIT_LOG" 2>&1
        rc=$?
        echo "[start-infinitary] $(date '+%Y-%m-%dT%H:%M:%S') electron exited (rc=$rc), restarting in ${INF_INIT_RESTART_DELAY}s" >> "$INF_INIT_LOG"

        # rc=65 is RUN_REFUSED_EXIT (src/main/runCommand.ts) and it is
        # TERMINAL: the app's own contract is that no later start of this
        # version lifts it by itself. Restarting into it is futile and hides
        # the cause - a data folder this build cannot open (for example one a
        # NEWER Infinitary already wrote: "This version cannot open your saved
        # work") would loop forever at 5s a turn. Stop, loudly, and leave the
        # folder exactly as it is. The app has already kept its own
        # before-source-run copy in that case, so nothing is lost and the
        # person decides what to do; never delete or move their data here.
        if [ "$rc" -eq 65 ]; then
            echo "[start-infinitary] ERROR: the app REFUSED to start (rc=65) - this build cannot open the data folder at $HOME/.config/infinitary. Not restarting: the refusal is terminal for this version, and retrying cannot lift it." >> "$INF_INIT_LOG"
            echo "[start-infinitary] The app kept a backup of the record it could not open in $HOME/.config/infinitary/before-source-run. Nothing was deleted or moved by this script." >> "$INF_INIT_LOG"
            echo "[start-infinitary] See the lines above for which refusal it was (see /tmp/infinitary.log)." >> "$INF_INIT_LOG"
            exit 1
        fi

        # Bounded backoff so a crash-looping app cannot spin hot.
        sleep "$INF_INIT_RESTART_DELAY"
    done
) 9> "$INF_INIT_LOCK" >> "$INF_INIT_SUPERVISOR_LOG" 2>&1 &

disown 2>/dev/null || true
echo "[init-clock] start-infinitary.sh $(date +%s)"
echo "[start-infinitary] Infinitary supervisor started (log: $INF_INIT_LOG). Control it from the Infinitary desktop app: the source build answers 'link' the same way the packaged one does (see README)."
EOF