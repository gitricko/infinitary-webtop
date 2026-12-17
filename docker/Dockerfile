ARG CODE_SERVER_VERSION=4.150.0
ARG TARGETARCH
ARG NODE_VERSION=26.15.0
ARG NINEROUTER_VERSION=0.6.3
ARG OMNIROUTE_VERSION=3.8.55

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
# xvfb + libfuse2t64 are the hard Depends of the Infinitary .deb that the
# webtop base does not ship (everything else in its Depends comes from the base),
# so `apt-get install ./infinitary-*.deb` works with no apt lists present.
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates git zsh jq net-tools iputils-ping \
    htop ripgrep gh remmina \
    xvfb libfuse2t64 \
    && rm -rf /var/lib/apt/lists/*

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
