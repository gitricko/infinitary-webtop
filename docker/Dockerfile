ARG CODE_SERVER_VERSION=4.150.0
ARG TARGETARCH
ARG NODE_VERSION=26.15.0
ARG NINEROUTER_VERSION=0.6.2
ARG OMNIROUTE_VERSION
ARG PI_VERSION
ARG MNEMON_VERSION
ARG HERDR_VERSION
ARG HC_VERSION

# Stage 1: Node.js build environment
FROM node:${NODE_VERSION}-slim AS node-bin

# Stage 2: Webtop base
FROM lscr.io/linuxserver/webtop:ubuntu-mate

# Minimal apt layer - no agent tooling baked in.
# xvfb + libfuse2t64 are the hard Depends of the Infinitary .deb that the
# webtop base does not ship (everything else in its Depends comes from the base),
# so `apt-get install ./infinitary-*.deb` works with no apt lists present.
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl ca-certificates git tmux zsh jq net-tools iputils-ping \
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

# Pin 9router version (same style as CODE_SERVER_VERSION pin)
ARG NINEROUTER_VERSION=0.6.2

# Install tailscale
RUN mkdir -p /var/run/tailscale /var/lib/tailscale && curl -fsSL https://tailscale.com/install.sh | sh && rm -rf /var/lib/apt/lists/*

# Install pinned 9router
RUN npm install -g 9router@${NINEROUTER_VERSION} && npm cache clean --force

# Copy start scripts into /custom-cont-init.d
COPY start-codeserver.sh /custom-cont-init.d/start-codeserver.sh
COPY start-tailscale.sh /custom-cont-init.d/start-tailscale.sh
COPY start-ninerouter.sh /custom-cont-init.d/start-ninerouter.sh
COPY start-selfcheck.sh /custom-cont-init.d/start-selfcheck.sh
COPY self-check.sh /custom-cont-init.d/self-check.sh
RUN chmod +x /custom-cont-init.d/start-codeserver.sh /custom-cont-init.d/start-tailscale.sh /custom-cont-init.d/start-ninerouter.sh /custom-cont-init.d/start-selfcheck.sh

# Move self-check out of the init dir so it never auto-runs as an init script
# (hermes-webtop does the same): the boot report is launched by
# start-selfcheck.sh, CI re-runs it via `docker exec ... self-check`.
RUN mv /custom-cont-init.d/self-check.sh /usr/local/bin/self-check && chmod +x /usr/local/bin/self-check

# Default shell is zsh for root and abc.
RUN usermod -s "$(command -v zsh)" root && usermod -s "$(command -v zsh)" abc

EXPOSE 3000 8888
