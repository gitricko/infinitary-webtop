ARG CODE_SERVER_VERSION=4.150.0
ARG TARGETARCH
ARG NODE_VERSION=26.15.0
ARG NINEROUTER_VERSION=0.6.3
ARG OMNIROUTE_VERSION=3.8.55
# The Infinitary desktop app (getinfinitary.com/downloads). Pinned like every
# other dependency here; bump with `make check-deps-fix` (scripts/check-deps.sh
# compares it against the upstream GitHub release tag) and re-bake.
ARG INFINITARY_VERSION=0.8.19

# Stage 1: Node.js build environment
FROM node:${NODE_VERSION}-slim AS node-bin

# Stage 2: Webtop base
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
# polkitd + libfuse2t64 are hard Depends of the Infinitary .deb that the
# webtop base does not ship (everything else in its Depends — xvfb included —
# comes from the base), so the `apt-get install /tmp/infinitary.deb` below
# resolves with no apt lists present. The .deb is downloaded (vendor CDN
# first, GitHub release as fallback — BOTH intermittently 404'd from the CI
# runner in Dec 2026 while serving fine everywhere else, so the download is
# retried across both hosts with backoff), checksum-verified against the
# release's published SHA-256, and installed in ONE RUN layer (apt lists must
# still exist for the install), then cache-cleaned in the same layer so
# neither the .deb nor the lists survive into the image.
# NOTE: the ARGs must be redeclared inside the stage to see the global values
# (Dockerfile ARGs declared before the first FROM are not in scope inside a
# stage otherwise - CI runs 50186890221/50189080998/50191104654 died on
# empty ${INFINITARY_VERSION} expansions in the URL because of this).
# TARGETARCH is redeclared here for the same reason, and the .deb download
# FAILS THE BUILD when the resolved arch is neither amd64 nor arm64: the
# multi-arch push once behaved as amd64 on its arm64 leg: run 50263182505's
# linux/arm64 build fetched the AMD64 .deb URL, pulled amd64 apt lists, and
# unpacked infinitary:amd64 - the build never errored on the wrong-arch
# package itself, dpkg only rejected it on the python3:amd64 dependency
# because the base rootfs was arm64, and the NEXT step then failed on a
# missing /opt/infinitary, hiding the real cause. The case guard below is
# now a hard fail-closed check: an arch that is not amd64 or arm64 stops the
# build BEFORE any download, and the arm64 pin only ever receives the arm64
# .deb (its sha256 is arch-specific, so a wrong-arch file cannot pass it).
# The arm64 .deb (df31e93c...) was verified directly with dpkg -c: same
# /opt/infinitary layout as amd64, updater at
# /opt/infinitary/resources/updater/infinitary-update, launcher postinst at
# /usr/bin/infinitary - start-infinitary.sh's path holds on BOTH arches.
ARG INFINITARY_VERSION
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates git zsh jq net-tools iputils-ping \
    htop ripgrep gh remmina \
    polkitd libfuse2t64 \
    && INFINITARY_ARCH="${TARGETARCH:-}"; \
    case "${INFINITARY_ARCH}" in \
      amd64) INFINITARY_DEB_ARCH=amd64; INFINITARY_DEB_SHA=8884ba00f44db432d361c50e57fd92599630845707bdc5ce315e4d95cfa5e159 ;; \
      arm64) INFINITARY_DEB_ARCH=arm64; INFINITARY_DEB_SHA=df31e93c6e07b335c844d37a1336c1aa3f064044cd2a787f4ee1c1990c58b491 ;; \
      *) echo "Unsupported TARGETARCH for the Infinitary .deb: '${INFINITARY_ARCH}' (must be amd64 or arm64; refusing to guess)" >&2; exit 1 ;; \
    esac; \
    INFINITARY_DEB="infinitary-${INFINITARY_VERSION}-linux-${INFINITARY_DEB_ARCH}.deb"; \
    INFINITARY_URLS="https://downloads.getinfinitary.com/releases/v${INFINITARY_VERSION}/${INFINITARY_DEB} https://github.com/infinitary-labs/infinitary-apps/releases/download/v${INFINITARY_VERSION}/${INFINITARY_DEB}"; \
    INFINITARY_OK=0; \
    for INFINITARY_HOST_TRY in 1 2 3 4; do \
      for INFINITARY_URL in ${INFINITARY_URLS}; do \
        echo "Infinitary .deb: try ${INFINITARY_HOST_TRY} ${INFINITARY_URL}"; \
        rm -f /tmp/infinitary.deb; \
        if curl -fsSL --connect-timeout 20 --retry 2 --retry-delay 5 -o /tmp/infinitary.deb "${INFINITARY_URL}" \
           && echo "${INFINITARY_DEB_SHA}  /tmp/infinitary.deb" | sha256sum -c -; then \
          INFINITARY_OK=1; break; \
        fi; \
        echo "Infinitary .deb: failed (download or checksum) from ${INFINITARY_URL}"; \
      done; \
      [ "${INFINITARY_OK}" = 1 ] && break; \
      sleep 30; \
    done; \
    [ "${INFINITARY_OK}" = 1 ] || { echo "Could not fetch the Infinitary .deb (v${INFINITARY_VERSION}, ${INFINITARY_DEB_ARCH}) from any mirror" >&2; exit 1; }; \
    apt-get install -y --no-install-recommends /tmp/infinitary.deb; \
    rm -f /tmp/infinitary.deb; \
    rm -rf /var/lib/apt/lists/*

# Keep the baked app on its pinned version. The .deb ships a root-owned
# in-place updater (/opt/infinitary/resources/updater/infinitary-update, run
# through sudo -n once the user ticks "install updates with no password"),
# which would replace /opt/infinitary in the container's writable layer with
# whatever upstream published later - silently un-pinning the image. Replace
# it with a stub so the app's version stays the one this image pins; bump the
# version by rebuilding (make check-deps-fix + make dev), the distro-package
# way. The stub is removed together with the package on image rebuilds since
# it lives under /opt/infinitary.
#
# Guarded, because this hardening is not worth failing an image build over:
# if the updater dir is absent (the package layout changed, or a non-deb
# fallback lands the app elsewhere), warn and continue - the in-place updater
# simply stays live. Run 50263182505 hit the failure mode on the arm64 leg:
# its step-3 install had failed (amd64 .deb on an arm64 rootfs), so no
# /opt/infinitary existed and this step died with a bare "Directory
# nonexistent". The step-3 case guard above is the actual fix; this guard
# stops a future layout drift from re-breaking the build here.
RUN if [ -d /opt/infinitary/resources/updater ]; then \
      printf '#!/bin/sh\n# Baked into the infinitary-webtop image (docker/Dockerfile): the app runs at the version the image pins (ARG INFINITARY_VERSION).\necho "Infinitary in-place update is disabled in this image; rebuild the image for a new version." >&2\nexit 3\n' > /opt/infinitary/resources/updater/infinitary-update; \
      chmod 0755 /opt/infinitary/resources/updater/infinitary-update; \
    else \
      echo "warn: /opt/infinitary/resources/updater not found - Infinitary in-place updater NOT disabled (the app may update itself past the pinned version)" >&2; \
    fi

# Install pinned code-server standalone into /usr/local (hermes-webtop symlinks).
ARG CODE_SERVER_VERSION
RUN curl -fsSL https://code-server.dev/install.sh \
    | sh -s -- --version=${CODE_SERVER_VERSION} --method=standalone --prefix=/usr/local && \
    ln -fs /usr/local/lib/code-server-${CODE_SERVER_VERSION} /usr/local/lib/code-server && \
    ln -fs /usr/local/lib/code-server/bin/code-server /usr/local/bin/code && \
    rm -rf ~/.cache

# Copy Node.js binaries and libraries from node-bin stage
COPY --from=node-bin --chown=abc:abc /usr/local/bin/node /usr/local/bin/
COPY --from=node-bin --chown=abc:abc /usr/local/lib/node_modules /usr/local/lib/node_modules
RUN ln -s /usr/local/lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm


# Install tailscale
RUN mkdir -p /var/run/tailscale /var/lib/tailscale && curl -fsSL https://tailscale.com/install.sh | sh && rm -rf /var/lib/apt/lists/*

# Install pinned 9router (free LLM proxy)
# Remove this later ---
RUN npm install -g "wreq-js@^3.2.0" "playwright-core@^1.62.1" 
# Remove this later ---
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

# Default shell is zsh for root and abc.
RUN usermod -s "$(command -v zsh)" root && usermod -s "$(command -v zsh)" abc

EXPOSE 3000 8888 7352 20128
