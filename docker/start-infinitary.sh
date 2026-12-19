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

# WHY OMNIROUTE IS WAITED FOR FIRST (the seeded connection, issue #11):
# the image seeds Infinitary's OmniRoute custom connection as data
# (docker/infinitary-seed/, installed by scripts/seed-infinitary-settings.sh)
# with NO saved proof, so the app's first boot checks `auto-fastest` against
# OmniRoute itself (checkCustomApiModel -> /v1/chat/completions). The lsio init
# runs /custom-cont-init.d/start-*.sh in FILENAME order, and that puts
# start-infinitary.sh (i) BEFORE start-omniroute.sh (o): Infinitary would ask
# a router that is not listening yet, the check would fail, and the first mate
# would come up with no model until a later boot. So this script waits for
# OmniRoute's /healthz before launching - bounded, and never fatal: a container
# with no OmniRoute still starts Infinitary, it just starts unchecked (the
# README documents the same warning path self-check.sh reports).
echo "[start-infinitary] Waiting for OmniRoute (:20128) before the first launch..."
INF_OMNI_ATTEMPTS="${INF_OMNI_ATTEMPTS:-180}"
INF_OMNI_READY=0
for ((INF_OMNI_ATTEMPT_I=1; INF_OMNI_ATTEMPT_I<=INF_OMNI_ATTEMPTS; INF_OMNI_ATTEMPT_I++)); do
    if curl -s --max-time 3 -o /dev/null -w '%{http_code}' http://localhost:20128/healthz 2>/dev/null | grep -q 200; then
        echo "[start-infinitary] OmniRoute is up (attempt $INF_OMNI_ATTEMPT_I/$INF_OMNI_ATTEMPTS)."
        INF_OMNI_READY=1
        break
    fi
    sleep 1
done
if [ "$INF_OMNI_READY" -ne 1 ]; then
    echo "[start-infinitary] WARNING: OmniRoute did not answer within $INF_OMNI_ATTEMPTS s - starting Infinitary anyway; its seeded connection will come up UNCHECKED (Settings > Intelligence shows it, and its one check runs on the next start)." >&2
fi

# BOTH halves of the seed are applied HERE, on first boot, as abc:
#   - the account store (registry.json + custom-auth.json), so the OmniRoute
#     connection exists the moment the app starts; and
#   - the DB rows that point the first mate at it.
#
# NOT at build time, for two independent reasons. /config is a named volume, so
# anything written under it during the build is shadowed by the empty volume on
# first run - a build-time seed cannot reach a fresh container at all. And the
# build would create /config/.config/infinitary as the build-stage user (uid
# 911) while abc is uid 1000, so the app could not write its own display.auth
# and would crash-loop on EACCES (CI run 50542155885).
#
# The rows go through the app's own runtime because better-sqlite3 is a
# Node-API addon the build stage compiled against ELECTRON's ABI, which the
# image's system node cannot necessarily load.
#
# The ACCOUNT STORE goes first (plain files - the app attaches them at boot).
# The DB ROWS cannot: the app's compatibility guard refuses a database that has
# tables but no schema_migrations (schemaHistoryKnown, src/core/storage/db.ts),
# and the guard runs BEFORE any migration. So a pre-boot seed must not create
# the settings table at all - CI run 50544720664 crash-looped every launch with
# rc=65 "This version cannot open your saved work" when it did. The app creates
# and migrates the schema on its first open, and the rows are applied AFTER
# that (below, once firstmate.db has a settings table).
echo "[start-infinitary] Seeding Infinitary's connection + settings rows (idempotent)..."
mkdir -p /config/.config/infinitary
chown -R abc:abc /config/.config/infinitary
INF_SEED_LOG="/tmp/infinitary-seed.log"
if runuser -l abc -c 'HOME=/config /usr/local/bin/seed-infinitary --data-dir /config/.config/infinitary' > "$INF_SEED_LOG" 2>&1; then
    # Prefixed into the boot log so CI can assert the seed ran (it greps the
    # container log for these lines); the raw seed output goes to its own file.
    sed 's/^/[start-infinitary] seed: /' "$INF_SEED_LOG"
    echo "[start-infinitary] connection + settings rows seeded."
else
    rc=$?
    # rc=3 is the expected first-boot answer: the app has not created the
    # schema yet, so there is nothing to seed into and nothing to create.
    # The account store still installed, and the rows are applied after the
    # app's first open below.
    if [ "$rc" -eq 3 ]; then
        sed 's/^/[start-infinitary] seed: /' "$INF_SEED_LOG" || true
        echo "[start-infinitary] schema not created yet (first boot) - the settings rows will be applied after the app's first open."
    else
        # Not fatal: the app still starts, and without these rows it shows the
        # first-run gate instead of going straight to the first mate. Loud, but
        # never a dead boot (the README's boot contract).
        sed 's/^/[start-infinitary] seed: /' "$INF_SEED_LOG" || true
        echo "[start-infinitary] WARNING: seeding failed - the app will start at its first-run gate instead of pre-configured (see the seed lines above)." >&2
    fi
fi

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
# How long the row-applier waits (in 1s steps) for the app's first open to
# create the schema before giving up. The app migrates on its first open, which
# takes seconds; this is generous.
INF_ROWS_WAIT_ATTEMPTS="${INF_ROWS_WAIT_ATTEMPTS:-120}"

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
        # Apply the settings rows once the app has created its schema.
        #
        # This has to run WHILE the app is up, not after it exits: a healthy app
        # does not exit, so a post-exit pass would never fire on the one boot
        # that needs it most. It waits (bounded) for firstmate.db to appear -
        # the app creates and migrates it on its first open - then seeds once.
        # The seed itself refuses to write under a live run.json, so it is the
        # schema's presence, not a race, that decides when this is safe; and it
        # is idempotent, so a second pass changes nothing.
        #
        # No `runuser` here: this whole loop already runs AS abc (the supervisor
        # is launched under `runuser -l abc` below), and abc's zsh PATH does not
        # include /usr/sbin where runuser lives - the nested call failed with
        # "command not found: runuser" on every attempt (CI run 50551442618).
        if [ ! -f "$INF_ROWS_APPLIED" ]; then
            (
                for _ in $(seq 1 "$INF_ROWS_WAIT_ATTEMPTS"); do
                    if [ -f "$HOME/.config/infinitary/firstmate.db" ]; then
                        if /usr/local/bin/seed-infinitary \
                            --data-dir "$HOME/.config/infinitary" \
                            --only-rows --allow-running >> "$INF_INIT_LOG" 2>&1; then
                            touch "$INF_ROWS_APPLIED"
                            echo "[start-infinitary] settings rows applied after the app's first open." >> "$INF_INIT_LOG"
                            break
                        fi
                    fi
                    sleep 1
                done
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
echo "[start-infinitary] Infinitary supervisor started (log: $INF_INIT_LOG). Control it from the Infinitary desktop app: the source build answers 'link' the same way the packaged one does (see README)."
EOF