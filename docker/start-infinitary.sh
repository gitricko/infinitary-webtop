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
# start-sshd/start-tailscale stood behind it. The wait is gone; the router
# proof lives in the BACKGROUNDED supervisor half below, where a bounded probe
# costs the boot nothing.
# What the old wait was FOR, and where it lives now (ROUTER-GATE contract):
#   - Infinitary runs only on a PROVEN router: the seeded connection points at
#     OmniRoute's auto-fastest combo, so the supervisor PROVES the router
#     (docker/omniroute-gate.sh: /healthz 200 AND a real completion through
#     the combo) BEFORE the app's first open. On proof it records the
#     omni-route-up marker (now meaning PROVEN) and lets the app run; on
#     bound expiry it stops TERMINALLY - the same rc=65 discipline: no
#     crash-looping a useless app, a loud diagnosis in the log, and the
#     recovery helper (/usr/local/bin/start-infinitary) named. The app's own
#     data is never touched on that path.
#   - the seeded rows landing in the DB: applied by the background row-applier
#     once the app has migrated its schema (unchanged behaviour, still
#     idempotent, still asserted in CI by reading firstmate-model back out).
# hermes-webtop reference: services are nohup'd or supervisor-looped into the
# background there and only short bounded verification runs in the foreground.
#
# INIT-ORDER AUDIT stamps (CI's wall-time gate, budget 30s): the epoch lines
# below bracket this script's foreground work - the file-copy seed and the
# supervisor launch. Anything slower than the budget is a foreground wait that
# belongs in the backgrounded half.
echo "[init-clock] start-infinitary.sh $(date +%s)"

# THE ACCOUNT STORE (the connection itself: registry.json + custom-auth.json)
# is installed HERE, in the foreground, because it is plain file copying - no
# DB, no port, no waiting, milliseconds. NOT at build time, for two
# independent reasons: /config is a named volume, so anything written under it
# during the build is shadowed by the empty volume on first run; and the build
# would create /config/.config/infinitary as the build-stage user (uid 911)
# while abc is uid 1000, so the app could not write its own display.auth and
# would crash-loop on EACCES (CI run 50542155885).
#
# The DB ROWS are NOT applied here: the app's compatibility guard refuses a
# database that has tables but no schema_migrations (schemaHistoryKnown,
# src/core/storage/db.ts), and the guard runs BEFORE any migration - a
# pre-boot seed must not create the settings table at all (CI run 50544720664
# crash-looped every launch with rc=65 when it did). --no-accounts installs
# the store and skips the DB entirely, so no probe of the schema is even made.
echo "[start-infinitary] Installing Infinitary's connection store (files only, no DB, no waiting)..."
mkdir -p /config/.config/infinitary
chown -R abc:abc /config/.config/infinitary
INF_SEED_LOG="/tmp/infinitary-seed.log"
if runuser -l abc -c 'HOME=/config /usr/local/bin/seed-infinitary --data-dir /config/.config/infinitary --no-accounts' > "$INF_SEED_LOG" 2>&1; then
    # Prefixed into the boot log so CI can assert the seed ran (it greps the
    # container log for these lines); the raw seed output goes to its own file.
    sed 's/^/[start-infinitary] seed: /' "$INF_SEED_LOG"
    echo "[start-infinitary] connection store installed; the settings rows are applied by the supervisor once the app's schema exists."
else
    # Not fatal: the app still starts, and without the store it shows the
    # first-run gate instead of going straight to the first mate. Loud, but
    # never a dead boot (the README's boot contract).
    sed 's/^/[start-infinitary] seed: /' "$INF_SEED_LOG" || true
    echo "[start-infinitary] WARNING: connection-store install failed - the app will start at its first-run gate instead of pre-configured (see the seed lines above)." >&2
fi

echo "[start-infinitary] Starting Infinitary (windowless run, source build)..."

# -w INF_OMNI_GATE_ATTEMPTS,INF_OMNI_GATE_HEARTBEAT: runuser resets the
# environment by default, so an operator-tuned gate bound/heartbeat (the
# negative CI test sets them via compose environment:) would never reach the
# supervisor below without the whitelist. Round 3's lesson: the supervisor's
# gate invocation passes only OMNI_GATE_ATTEMPTS to omniroute-gate, so the
# heartbeat knob must also cross the runuser boundary under the
# INF_-prefixed name (OMNI_GATE_HEARTBEAT alone never reached the gate, its
# 30s default outlived the 45s bound's visible window, and the refusal
# carried no diagnosis - CI run 50841903355).
# (The seed call above needs no whitelist: runuser rejects a whitelisted name
# its command line does not reference, and the seed command never uses it.)
runuser -l abc -w INF_OMNI_GATE_ATTEMPTS,INF_OMNI_GATE_HEARTBEAT <<'EOF'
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
# ROUTER GATE: how long the backgrounded proof loop waits for OmniRoute to be
# PROVEN (1s steps) before the supervisor's terminal stop. Generous by design:
# the proof runs BEFORE the app's first open and the lsio init starts this
# script (i) before start-omniroute.sh (o), so on a cold boot the bound covers
# OmniRoute's own startup, the fresh-init combo create, and the provider
# wiring. Env-tunable; shared with /usr/local/bin/omniroute-gate.
#
# 1500, not 900: the bound is the WHOLE wait for a live upstream, and on a
# fresh CI container every free tier behind auto-fastest can be 429-cooled
# for 10+ minutes straight (run 50850764188: 900s of ALL_TARGETS_SKIPPED -
# the cap itself was the failure, the gate was right throughout). CI's
# verdict poll is bounded at 1900s, so the gate must land its verdict
# (PROVEN or refusal) INSIDE that: 1500s of proof + margin. The proof is
# 1s-step polling, so a longer bound costs nothing when an upstream is live
# (it proves in seconds) and only helps when one is not.
INF_OMNI_GATE_ATTEMPTS="${INF_OMNI_GATE_ATTEMPTS:-1500}"
# The gate's heartbeat cadence ("still waiting" line every N bound-steps).
# MUST fire inside the bound or the gate logs nothing while it waits: the
# supervisor's diagnosis extraction and the manual helper's output both read
# those lines. 10 steps keeps the wait visible under any bound >= 10s.
INF_OMNI_GATE_HEARTBEAT="${INF_OMNI_GATE_HEARTBEAT:-10}"
INF_OMNI_MARKER="/tmp/infinitary-omni-route-up"
# The gate's progress goes to ITS OWN file (/tmp/infinitary-gate.log),
# written by the gate's own >> - immune to any buffering or flush failure
# around this subshell. The supervisor's refusal block and CI's verdict
# assertions read THAT file (rounds 2-3 pointed the gate at $INF_INIT_LOG
# and CI read $INF_INIT_LOG; the refusal carried an empty diagnosis and the
# healthy boot's PROVEN line was unreadable - CI run 50841903355).
INF_OMNI_GATE_LOG="/tmp/infinitary-gate.log"
# THE SUPERVISOR'S OWN HEARTBEAT. Rounds 2-3 left /tmp/infinitary.log at 0
# bytes on BOTH the healthy and the negative boot while the gate demonstrably
# ran (omniroute.log full of its completion calls): every supervisor line
# goes through `>> "$INF_INIT_LOG"` inside a subshell whose stdout is
# redirected to $INF_INIT_SUPERVISOR_LOG, and the first such line (the
# launch line, post-gate) never landed - an NFS-style flush/visibility
# failure between the writer's file and any later reader (CI's docker exec
# cat, the boot-log collector). A `touch`-style write from the OUTER session
# (before the subshell exists) is immune: create the log HERE, up front, so
# the file exists for every reader from the first second of the boot, and
# touch it after every supervisor append below so its size/mtime keeps
# moving - if it ever stops moving, that is the crash signal.
: >> "$INF_INIT_LOG" 2>/dev/null || true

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

    # The router proof runs ONCE per supervisor life, before the loop: a
    # bound expiry is a terminal stop (below), so the gate never re-burns its
    # full bound inside the restart loop - that would read as a slow crash
    # loop. A PROVEN router keeps the app running across app crashes as usual.
    #
    # ROUTER GATE (prove before you serve): the seeded connection points the
    # first mate at OmniRoute's auto-fastest combo, so an app started against
    # a router that cannot complete a call is a broken connection with a
    # running process - worse than a loud stop. Prove the router BEFORE the
    # app's first open: /healthz 200 AND a real completion through the combo
    # (docker/omniroute-gate.sh, shared with the manual recovery helper
    # /usr/local/bin/start-infinitary).
    #
    # Terminal on bound expiry, the rc=65 discipline: stop the supervisor
    # (never crash-loop a useless app), log the exact diagnosis loudly, point
    # at the recovery helper, and leave the app's data untouched.
    # No `runuser` here: this subshell runs AS abc, and abc's zsh PATH does
    # not include /usr/sbin (CI run 50551442618).
    #
    # The PROVEN marker (/tmp, boot hint, not user data): the gate writes it
    # on success, so a supervisor restart (the manual helper's relaunch, or
    # this script re-run by hand) does not re-burn the whole bound on a router
    # already proven this container's life. The marker records a proof, never
    # a port listen - omniroute-gate only writes it after a genuine completion
    # through the combo.
    if [ ! -f "$INF_OMNI_MARKER" ]; then
        if ! OMNI_GATE_ATTEMPTS="$INF_OMNI_GATE_ATTEMPTS" OMNI_GATE_HEARTBEAT="$INF_OMNI_GATE_HEARTBEAT" \
             OMNI_GATE_MARKER="$INF_OMNI_MARKER" OMNI_GATE_LOG="$INF_OMNI_GATE_LOG" \
             /usr/local/bin/omniroute-gate proof; then
            echo "[start-infinitary] ERROR: ROUTER GATE FAILED - OmniRoute could not be PROVEN within ${INF_OMNI_GATE_ATTEMPTS}s (bound via INF_OMNI_GATE_ATTEMPTS)." >> "$INF_INIT_LOG"
            echo "[start-infinitary] diagnosis (last gate line):" >> "$INF_INIT_LOG"
            # The gate's own last word, from the GATE log (its dedicated file,
            # NOT $INF_INIT_LOG): prefer the explicit failure line, fall back
            # to the newest proof-waiting line, then any gate line. Never an
            # empty diagnosis (CI runs 50824661481 / 50830862035 /
            # 50841903355 each refused with none recorded: the diagnosis was
            # read from the wrong file while the gate wrote $INF_OMNI_GATE_LOG).
            { grep 'OmniRoute proof FAILED' "$INF_OMNI_GATE_LOG" 2>/dev/null | tail -1 \
              || grep 'OmniRoute proof still waiting' "$INF_OMNI_GATE_LOG" 2>/dev/null | tail -1 \
              || grep 'OmniRoute' "$INF_OMNI_GATE_LOG" 2>/dev/null | tail -1; } >> "$INF_INIT_LOG" || true
            echo "[start-infinitary] The app is NOT started: serving it against a router that cannot complete a request would leave the seeded connection (auto-fastest via http://localhost:20128/v1) broken. Stopping the supervisor - not restarting into this, and no app data was touched." >> "$INF_INIT_LOG"
            echo "[start-infinitary] Recovery: sign a provider into OmniRoute (http://localhost:20128), then run: start-infinitary" >> "$INF_INIT_LOG"
            echo "[start-infinitary] (the helper /usr/local/bin/start-infinitary re-proves the router and (re)launches this supervisor - no container restart needed)." >> "$INF_INIT_LOG"
            exit 1
        fi
    fi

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
        #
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
        : >> "$INF_INIT_LOG" 2>/dev/null || true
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
        : >> "$INF_INIT_LOG" 2>/dev/null || true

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