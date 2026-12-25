ARG CODE_SERVER_VERSION=4.151.0
ARG TARGETARCH
ARG NODE_VERSION=26.15.1
ARG NINEROUTER_VERSION=0.6.5
ARG OMNIROUTE_VERSION=3.8.56
# The Infinitary app, built FROM SOURCE at a pinned upstream tag (issue #11,
# option B): the image clones infinitary-labs/infinitary-apps at this tag,
# runs `pnpm install --frozen-lockfile` + the production `pnpm build`, and
# ships `out/` into the image. An unpackaged run from source never shows the
# "Infinitary cannot turn its sandbox on here" dialog: the app's startup
# check (src/main/linuxStartup.ts, startupAsks) asks ONLY when
# `platform === "linux" && packaged`, and a build run from out/ through the
# Electron binary has `app.isPackaged === false` (src/main/app.ts). Pinned
# like every dependency here; bump with `make check-deps-fix` (scripts/check-deps.sh
# compares it against the upstream GitHub release tag) and re-bake.
ARG INFINITARY_VERSION=0.8.21
# The exact commit the tag points at (verified with `git ls-remote --tags`);
# the clone is pinned to it and then checked, so a moved/retagged tag cannot
# silently change what the image builds.
ARG INFINITARY_SHA=4f5f94de30f6040c5ed4ba9c7c17610825b3fd57
# The exact pnpm the upstream repo pins via packageManager at v0.8.21.
ARG PNPM_VERSION=11.1.2

# Stage 1: Node.js build environment
FROM node:${NODE_VERSION}-slim AS node-bin

# Stage 2: Infinitary app build - clone at the pinned tag, install, production build.
# Node 24+ requirement: satisfied - the node-bin stage above is NODE_VERSION (26.x).
# `--frozen-lockfile` keeps the lockfile exact; the repo's postinstall runs the
# upstream checks (dropped-optional-package scan, patch verification, catalog
# compile, Electron binary fetch).
FROM node:${NODE_VERSION}-slim AS infinitary-build
ARG INFINITARY_VERSION
ARG INFINITARY_SHA
ARG PNPM_VERSION
RUN apt-get update && apt-get install -y --no-install-recommends \
        git ca-certificates python3 make g++ \
    && rm -rf /var/lib/apt/lists/*
RUN npm install -g "pnpm@${PNPM_VERSION}" \
    && git clone --depth 1 --branch "v${INFINITARY_VERSION}" \
         https://github.com/infinitary-labs/infinitary-apps.git /opt/infinitary-src \
    && ACTUAL_SHA="$(git -C /opt/infinitary-src rev-parse HEAD)" \
    && if [ "${ACTUAL_SHA}" != "${INFINITARY_SHA}" ]; then \
         echo "Tag v${INFINITARY_VERSION} resolved to ${ACTUAL_SHA}, expected ${INFINITARY_SHA} - refusing to build an unpinned commit" >&2; exit 1; \
       fi \
    && echo "Pinned commit: ${ACTUAL_SHA} (tag v${INFINITARY_VERSION})" \
    && cd /opt/infinitary-src \
    && pnpm install --frozen-lockfile \
    && pnpm build \
    && rm -rf /opt/infinitary-src/.git

# ── Foreign-platform prune (issue #20, finding 1) ─────────────────────────
# The app's pnpm-workspace.yaml asks pnpm for `os: [current, darwin]` and
# `cpu: [current, x64, arm64]` prebuilds so macOS universal builds can lipo
# both chips together. The docker image packages nothing - it runs unpackaged
# from this tree - so every package that is not for the BUILDING machine's
# own OS+libc+cpu is weight the runtime can never load:
#   1a darwin packages        (~928 MB)  - wrong OS entirely (Mach-O binaries)
#   1b onnxruntime-node's own darwin/ and win32/ binary dirs (~166 MB) - the
#      app's .deb packaging already strips exactly these
#      (electron-builder.linux.yml: "!node_modules/onnxruntime-node/bin/
#      napi-v6/{darwin,win32}/**"); this follows that established pattern
#   1c the other-cpu linux set (~501 MB) - KEPT per the captain's ruling on
#      issue #20 comment 7909952413 ("1c i dont think it is good to remove
#      becos we could be using arm64 linux. So keep it"): the runtime may run
#      on arm64 linux, so both linux cpu sets stay.
# `musl` is pruned alongside 1b (wrong libc for this glibc image); the
# ruling did not cover it but classed 1b as good, and musl pruning is the
# same wrong-libc strip - kept as-is.
# WHY A POST-INSTALL PRUNE and not pnpm's supportedArchitectures override:
# verified against pnpm 11.1.2's own dist (overrideSupportedArchitectures-
# WithCLI, CLI_OPTION_NAMES = ["cpu", "libc", "os"]): the `--os=`/`--cpu=`
# install flags only filter packages whose manifest DOES NOT declare that
# os/cpu - every foreign-platform package here (claude-agent-sdk-darwin-*,
# @esbuild/darwin-*, ...) declares its platform, so the flags install them
# anyway. Pruning after `pnpm build` is the only self-contained cut; the
# build has already finished, so nothing in the build can miss them, and the
# runtime only ever require()s its own platform (the CI step below asserts
# what the bundle actually requires).
RUN set -eu; \
    cd /opt/infinitary-src/node_modules/.pnpm; \
    removed_kb=0; \
    for d in *darwin* *win32* *musl*; do \
      [ -d "$d" ] || continue; \
      case "$d" in \
        onnxruntime-node@*) continue ;; \
      esac; \
      # Never delete the store's own link farm: it holds relative symlinks \
      # into every kept package's folder and deleting it dangles them all. \
      # (An `if`, not `&& continue`: a trailing `[ ] && cmd` makes the loop \
      # body's exit status the last command's, and `set -e` would kill the \
      # RUN on a non-matching name.)
      if [ "$d" = "node_modules" ]; then continue; fi; \
      kb=$(du -sk "$d" | cut -f1); removed_kb=$((removed_kb + kb)); \
      rm -rf -- "$d"; \
    done; \
    ort_dir=$(echo onnxruntime-node@*/node_modules/onnxruntime-node/bin/napi-v6); \
    for sub in darwin win32; do \
      if [ -d "$ort_dir/$sub" ]; then \
        kb=$(du -sk "$ort_dir/$sub" | cut -f1); removed_kb=$((removed_kb + kb)); \
        rm -rf -- "$ort_dir/$sub"; \
      fi; \
    done; \
    echo "[image-slim] pruned $((removed_kb / 1024)) MB of foreign-platform packages (issue #20, findings 1a+1b)"; \
    if ls -d *darwin* *win32* *musl* >/dev/null 2>&1; then \
      echo "[image-slim] foreign-platform dirs survived the prune:" >&2; \
      ls -d *darwin* *win32* *musl* >&2; exit 1; \
    fi; \
    # Sweep the dangling optional-platform links the prune just created. pnpm \
    # links EVERY optional platform dependency into each needing package's \
    # node_modules (claude-agent-sdk links all eight of its platform pairs, \
    # @img/sharp links every platform, ...), so pruning a platform's store \
    # dir leaves those links pointing nowhere. The app's own \
    # check-installed-packages audit (postinstall) cannot tell those apart \
    # from a dropped download and fails on them BY DESIGN (verified: :test \
    # run 50939309903 died on exactly one - claude-agent-sdk-darwin-arm64). \
    # Remove ONLY the links whose target is a pruned foreign name; never \
    # touch a link that still resolves (a blanket -xtype l sweep would also \
    # delete symlinks INSIDE kept packages that legitimately point at \
    # sibling store dirs - verified against a synthetic tree). Then REQUIRE \
    # the app's audit to pass: it still guards against a prune that severed \
    # a link to a KEPT package. \
    find . -xtype l \( -name '*darwin*' -o -name '*win32*' -o -name '*musl*' \) -delete; \
    node /opt/infinitary-src/scripts/check-installed-packages.ts; \
    echo "[image-slim] prune verified: no foreign dirs, no dangling foreign links, the app's audit passes"
# ── Phone/release source duplication prune (issue #20, finding 4 - the ──
# captain ruled: "Yes, remove it cos we dont need it", comment 7909952413).
# The shipped tree carries the checkout copy of the app's source TWICE: the
# checkout itself and, because `prebuild` runs generate-self-source.mjs, a
# second copy at packaging/generated/self-source/ (342,184 KiB measured).
# Nothing at runtime reads the phone-app sources (android/, ios/) or the
# release-notes/ and docs-site/ trees - they exist for phone-app development
# and release notes - and tests/ is never run inside the image; the issue
# measured ~200 MB across both copies. Fixtures are KEPT: tests/fixtures is
# runtime test data, and the self-source copy already excludes it.
# This is done HERE, in the build stage, so both places are covered at once:
# the checkout copy pruned below is exactly what stage 3 COPYs to
# /opt/infinitary, and the generated copy lives inside that same tree.
# upstream's `excludedFromSelfSource` (generate-self-source.mjs) is NOT
# touched - that is the app repo; deleting the generated copy post-build is
# the self-contained cut.
# tests/ is pruned MINUS fixtures: generate-self-source already excludes
# tests/fixtures from the self-source copy, so dropping everything else is
# safe for both copies. Survivor guard (the 1a/1b prune's pattern): the cut
# paths must be gone from BOTH copies, or the build names them and fails.
RUN set -eu; \
    prune_src_dirs() { \
      root="$1"; \
      [ -d "$root" ] || return 0; \
      for sub in release-notes android ios docs-site; do \
        if [ -e "$root/$sub" ]; then \
          rm -rf -- "$root/$sub"; \
        fi; \
      done; \
      if [ -d "$root/tests" ]; then \
        find "$root/tests" -mindepth 1 -maxdepth 1 ! -name fixtures -exec rm -rf -- {} +; \
      fi; \
    }; \
    prune_src_dirs /opt/infinitary-src; \
    prune_src_dirs /opt/infinitary-src/packaging/generated/self-source; \
    for root in /opt/infinitary-src /opt/infinitary-src/packaging/generated/self-source; do \
      [ -d "$root" ] || continue; \
      if ls -d "$root"/release-notes "$root"/android "$root"/ios "$root"/docs-site >/dev/null 2>&1; then \
        echo "[image-slim] finding-4 paths survived in $root:" >&2; \
        ls -d "$root"/release-notes "$root"/android "$root"/ios "$root"/docs-site >&2; exit 1; \
      fi; \
      leftover=$(find "$root/tests" -mindepth 1 -maxdepth 1 ! -name fixtures -print -quit 2>/dev/null || true); \
      if [ -n "$leftover" ]; then \
        echo "[image-slim] finding-4 tests content survived in $root: $leftover" >&2; exit 1; \
      fi; \
    done; \
    echo "[image-slim] finding-4 pruned phone/release source duplication from both copies (issue #20)"

# An honest record of what the build made and how big it is (PR evidence:
# build time is the CI job's own duration; this is the size delta).
RUN du -sh /opt/infinitary-src/out /opt/infinitary-src/node_modules /opt/infinitary-src 2>/dev/null || true

# Stage 3: Webtop base
FROM lscr.io/linuxserver/webtop:ubuntu-mate

# Add gh apt repository
RUN GH_ARCH="${GH_ARCH:-${TARGETARCH:-amd64}}"; \
    case "${GH_ARCH}" in \
      amd64|x86_64) GH_ARCH=amd64 ;; \
      arm64|aarch64) GH_ARCH=arm64 ;; \
      *) echo "Unsupported GH_ARCH: ${GH_ARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | gpg --dearmor -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=${GH_ARCH} signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list

# CLI helpers on top of the base set. tmux and socat are deliberately NOT
# installed (triage: no tmux in this image, nothing kept needs socat).
# remmina IS installed (issue #20, finding 3): the captain ruled it stays
# ("do not remove as me (agent boss user) needs it in the webtop for remote
# desktop/RDP" - comment 7909952413) - it is the image's remote-desktop
# client for RDP out of the box.
# git is a build-time need of the source-build stage above; it stays here too
# because the app itself requires the system's git at run time
# (docs/linux-packages.md "Git") - the image's own git serves the app's task
# worktrees. xvfb is a run-time need of the windowless `run` on a screenless
# host: the app starts its own Xvfb display for hidden pages
# (src/main/ownDisplay.ts) and exits 1 with "Infinitary needs Xvfb to run on
# a computer with no screen" when there is none on the path (CI run
# 50409688792 hit exactly that - the .deb's Depends carried xvfb, and the
# source-build image must name it itself; the upstream packages require it
# too, electron-builder.linux.yml deb.depends).
# The Infinitary .deb install and its polkitd/libfuse2t64 depends are GONE in
# the source-build image (issue #11, option B): the app is built from source
# in the infinitary-build stage and shipped unpackaged, so no package
# launcher, no setuid chrome-sandbox helper and no in-place updater exist to
# manage. The .deb path is what triggered the sandbox dialog: the packaged
# app's launcher adds --no-sandbox where Chromium's sandbox cannot start
# (an unprivileged container), and the packaged app then asks. An unpackaged
# run never asks (src/main/linuxStartup.ts: startupAsks returns [] unless
# facts.packaged).
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates git zsh jq net-tools iputils-ping \
    htop ripgrep gh remmina \
    xvfb \
    && rm -rf /var/lib/apt/lists/*

# Ship the built app: the whole checkout MINUS .git (removed in the build
# stage after the pin was verified and logged), so /opt/infinitary is exactly
# an unpackaged run-from-source tree:
#   out/           the electron-vite production build (main, preload, renderer,
#                  frame-lib) - what start-infinitary.sh launches
#   node_modules   honestly kept: the main build externalizes its deps
#                  (electron-vite externalizeDeps) - better-sqlite3's Node-API
#                  addon, the Electron binary itself (electron/dist) and the
#                  packages BUNDLED_PACKAGES' rewrites walk to are loaded from
#                  node_modules at run time (docs/architecture.md "Loading the
#                  main code"). A dependency-free artifact would need
#                  electron-builder packaging - the packaged path option B
#                  exists to avoid.
#   resources/     what the app reads from its own tree at run time: the
#                  bundled runbooks (Runbooks' constructor readdirSync's
#                  resources/runbooks - a missing dir is "Infinitary could
#                  not start", CI run 50415453188), the axi-bin task-channel
#                  launchers (src/core/services.ts), git-askpass
#                  (forge/homeForges.ts) and personal-workspace's authoring
#                  skills (personal/workspaceSkills.ts). The packaged layout
#                  moves these under <resources>/ via extraResources; the
#                  unpackaged one wants them at <checkout>/resources, which
#                  the untouched checkout already is
#   src/ + docs/   the app's self-source reads: an unpackaged run uses the
#                  checkout itself as its source tree (resolveSelfSourceDir,
#                  src/core/selfSource/resolve.ts); keeping src/ makes the
#                  first mate's source reads behave as upstream intends
# Only .git is dropped: the pinned-commit evidence lives in the build log.
COPY --from=infinitary-build --chown=abc:abc /opt/infinitary-src /opt/infinitary
# The runbooks beside the built main, too: an UNPACKAGED run still reads
# them from the main module's own folder, not the checkout's - the bundled
# path resolves against the main code's location (CI runs 50415453188 and
# 50418734852 both died with ENOENT scandir '/opt/infinitary/out/main/
# resources/runbooks' while /opt/infinitary/resources/runbooks was right
# there). The packaged build never hits this: extraResources puts the tree
# under <resources>/, which is where its reads look. A copy costs ~1.5 MB;
# symlinks would be cleverer and less obvious, so the tree is copied.
RUN test -x /opt/infinitary/node_modules/electron/dist/electron \
    && test -f /opt/infinitary/out/main/index.js \
    && test -d /opt/infinitary/resources/runbooks \
    && test -d /opt/infinitary/resources/axi-bin \
    && cp -a /opt/infinitary/resources /opt/infinitary/out/main/resources \
    || { echo "Infinitary build artifact incomplete" >&2; exit 1; }

# Install pinned code-server standalone into /usr/local (hermes-webtop symlinks).
ARG CODE_SERVER_VERSION
RUN curl -fsSL https://code-server.dev/install.sh \
    | sh -s -- --version=${CODE_SERVER_VERSION} --method=standalone --prefix=/usr/local && \
    ln -fs /usr/local/lib/code-server-${CODE_SERVER_VERSION} /usr/local/lib/code-server && \
    ln -fs /usr/local/lib/code-server/bin/code-server /usr/local/bin/code && \
    rm -rf ~/.cache

# Copy Node.js binaries and libraries from node-bin stage. The app's
# unpackaged run needs the Electron binary that `pnpm install` placed in the
# build tree's node_modules/electron/dist (an unpackaged run is launched as
# `electron <entry>`); it ships inside the node_modules copy above. The
# system node here (26.x) satisfies the repo's engines (node >= 24).
COPY --from=node-bin --chown=abc:abc /usr/local/bin/node /usr/local/bin/
COPY --from=node-bin --chown=abc:abc /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm


# Install tailscale
RUN mkdir -p /var/run/tailscale /var/lib/tailscale && curl -fsSL https://tailscale.com/install.sh | sh && rm -rf /var/lib/apt/lists/*

# Install pinned 9router (free LLM proxy)
# The global `wreq-js`/`playwright-core` pair STAYS here (issue #20,
# finding 2): the captain ruled it must not be removed
# ("do not remove this 2 package becos ninerouter needs it!" - comment
# 7909952413) because 9Router needs these globals at runtime. The old
# "Remove this later ---" markers are gone so no future slimming pass
# mistakes this for dead weight again.
RUN npm install -g "wreq-js@^3.2.0" "playwright-core@^1.62.1"
ARG NINEROUTER_VERSION
RUN npm install -g 9router@${NINEROUTER_VERSION} && npm cache clean --force

# Install pinned OmniRoute (primary multi-provider router)
ARG OMNIROUTE_VERSION
RUN npm install -g omniroute@${OMNIROUTE_VERSION} && \
    npm cache clean --force && \
    mkdir -p /usr/local/lib/node_modules/omniroute/app/logs/application

# Start desktop launchers and bootstrap scripts automatically when the desktop loads.
# Copy ONLY the start-*.sh boot scripts into the init dir: the lsio init runs
# every *.sh in /custom-cont-init.d in filename-alphabetical order, so a helper
# or diagnostic that lives there runs at boot too. sync-9router-models.sh is a
# host-side maintenance tool (README "Dependency hygiene"), and self-check.sh is
# a post-boot diagnostic - neither belongs in the boot path. hermes-webtop
# avoids this exact class of bug with `RUN mv self-check.sh /usr/local/bin`;
# copying narrowly is the same guarantee stated once, at the source.
RUN mkdir -p /custom-cont-init.d
COPY --chown=abc:abc common.sh /custom-cont-init.d/
COPY --chown=abc:abc start-*.sh /custom-cont-init.d
COPY --chown=abc:abc *.json /custom-cont-init.d

# self-check ships as `self-check` OUTSIDE the init dir (hermes-webtop Dockerfile
# does the same): CI re-runs it post-boot as the boot gate, and nothing at boot
# may block on it. Never add it back to /custom-cont-init.d - a 600s port poll
# there delays every service start behind a dead wait.
COPY --chown=abc:abc self-check.sh /usr/local/bin/self-check
RUN chmod 0755 /usr/local/bin/self-check

# Operator helpers, same home as self-check: /usr/local/bin is on PATH for
# EVERY user (abc included), so a human or an agent inside the container can
# run them by name. The add-*-provider pair register an OpenAI-compatible
# provider in OmniRoute and append its model(s) to the auto-fastest combo,
# idempotently:
#   add-ninerouter-provider  - the local 9Router as a provider (also called
#                              at boot by start-omniroute.sh's backgrounded
#                              subshell; boot-safe, degrades to warnings)
#   add-tailscale-provider   - a tailnet peer's OpenAI-compatible endpoint
# The infinitary-* pair toggle the Infinitary app between the headless run
# and a window in the webtop desktop, idempotently (README "Seeing the UI in
# webtop"); both run as abc, no runuser/sudo:
#   infinitary-ui            - stop the headless run, open the app windowed
#   infinitary-headless      - kill the windowed app, restore the headless run
# Never copy these into /custom-cont-init.d: only start-*.sh + common.sh +
# *.json belong there (the self-check incident class the boot-path invariant
# guards against).
COPY --chown=abc:abc add-ninerouter-provider.sh /usr/local/bin/add-ninerouter-provider
COPY --chown=abc:abc add-tailscale-provider.sh /usr/local/bin/add-tailscale-provider
COPY --chown=abc:abc infinitary-ui.sh /usr/local/bin/infinitary-ui
COPY --chown=abc:abc infinitary-headless.sh /usr/local/bin/infinitary-headless
RUN chmod 0755 /usr/local/bin/add-ninerouter-provider /usr/local/bin/add-tailscale-provider \
        /usr/local/bin/infinitary-ui /usr/local/bin/infinitary-headless \
    && test -x /usr/local/bin/add-ninerouter-provider \
    && test -x /usr/local/bin/add-tailscale-provider \
    && test -x /usr/local/bin/infinitary-ui \
    && test -x /usr/local/bin/infinitary-headless \
    || { echo "operator helper scripts missing or not executable" >&2; exit 1; }

# ── Infinitary headless configuration (issue #11, follow-on) ──────────────
# The image seeds Infinitary's OmniRoute connection as DATA, so a fresh
# container starts configured instead of asking a person to type an address.
#
#   infinitary-seed/accounts/  the account store exactly as the app lays it
#     out: accounts/registry.json plus accounts/<providerId>/<accountId>/
#     custom-auth.json. The vault attaches these at boot
#     (accountVault.ts: for each registry account whose providerId matches
#     isCustomApiProvider -> pi.custom.attach). A custom connection's whole
#     definition lives in these files, never in the DB.
#   infinitary-seed/managed-policy.json  the administrator policy that turns
#     Diagnostics OFF (see below), installed at /etc/infinitary.
#
# WHY NOT A COPIED firstmate.db: the configured DB a person has is at a
# schema_migrations HIGHER than the pinned tag (177 vs 178 at v0.8.19), and
# assertSavedDataCompatible refuses a history it does not know - "This version
# cannot open your saved work". Data files migrate with the app; a DB file
# cannot.
#
# The seed tree is applied to the data folder on FIRST BOOT by
# scripts/seed-infinitary-settings.sh (below is only where it is COPIED to),
# which installs the account store and writes the DB rows that point the first
# mate at the seeded connection. It refuses while the app runs and never
# overwrites a file a container already has.
COPY --chown=abc:abc infinitary-seed /opt/infinitary-seed
RUN chmod 0755 /opt/infinitary-seed \
    && find /opt/infinitary-seed -type d -exec chmod 0755 {} + \
    && test -f /opt/infinitary-seed/accounts/registry.json \
    && test -f /opt/infinitary-seed/managed-policy.json \
    || { echo "Infinitary seed data incomplete" >&2; exit 1; }

# The Diagnostics kill switch, as the app's own administrator policy.
# A source on the computer is read from /etc/infinitary on every system
# (src/core/policy/readPolicy.ts: policyPlacesFor -> folders: [/etc/infinitary]),
# and `disableDiagnostics: true` (POLICY_KEY_RULES, src/shared/managedPolicy.ts)
# turns Diagnostics off outright: SharingService.followPolicy drops the install
# ID and everything queued, open() refuses to send while the policy holds, and
# setSwitch(refuse) means the app cannot turn it back on from the UI. This is
# stronger than seeding a `sharing` row, which the person could flip back.
# Nothing under /etc is writable by abc here, so the switch cannot be undone
# from inside the container - which is the point of a policy.
RUN mkdir -p /etc/infinitary \
    && cp /opt/infinitary-seed/managed-policy.json /etc/infinitary/managed-policy.json \
    && chmod 0644 /etc/infinitary/managed-policy.json \
    && chmod 0755 /etc/infinitary

# The seed script itself, OUTSIDE the init dir (it is run by hand and by CI,
# never at boot: a seeded container gets its store from the build-time run
# below, and a re-run must not fight a configured container). It ships from
# docker/seed-infinitary-settings.sh, NOT from scripts/: the build context is
# ./docker (see .github/workflows/docker-publish.yml), so a COPY of
# ../scripts/** is outside the context and fails the build. The repo copy is
# the one `make seed-infinitary` and the README point at; this is its shipped
# twin, and check-deps.sh keeps the two in step.
COPY --chown=abc:abc seed-infinitary-settings.sh /usr/local/bin/seed-infinitary
RUN chmod 0755 /usr/local/bin/seed-infinitary

# The seed data is COPIED here but NOT APPLIED here. Applying it at build time
# would be worse than useless, for two independent reasons:
#
#   1. /config is a named volume (docker-compose.yml: infinitary-webtop-config).
#      A named volume is EMPTY on first run and takes the IMAGE's content only
#      where the image has the directory - so anything written under /config at
#      build time is shadowed by the empty volume the moment the container
#      starts. A build-time seed cannot reach a fresh container at all.
#
#   2. It would create /config/.config/infinitary as the BUILD-STAGE user.
#      CI run 50542155885 died exactly there: the folder came out owned by
#      uid 911 while abc is uid 1000, so the app could not write its own
#      display.auth and crash-looped with EACCES until the run marker timed
#      out. Nothing under /config may be created during the build.
#
# So start-infinitary.sh applies BOTH halves (account store + DB rows) on the
# first boot, as abc: the store in the script's foreground (file copies), the
# rows from its backgrounded supervisor once the app has migrated the schema
# (init-order audit: no init script waits in the foreground). The rows are
# written through the app's own runtime because better-sqlite3 is a Node-API
# addon compiled against ELECTRON's ABI, which the image's system node cannot
# necessarily load.
# INFINITARY_USER_DATA_DIR is deliberately NOT set: it is the e2e isolation
# switch and moves the run to the dev flavor.

# Default shell is zsh for root and abc.
RUN usermod -s "$(command -v zsh)" root && usermod -s "$(command -v zsh)" abc

EXPOSE 3000 8888 7352 20128
