ARG CODE_SERVER_VERSION=4.150.0
ARG TARGETARCH

# Blank webtop base: Ubuntu MATE desktop in the browser (LinuxServer.io).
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

# Default shell is zsh for root and abc.
RUN usermod -s "$(command -v zsh)" root && usermod -s "$(command -v zsh)" abc

# Start code-server (port 8888) when the container boots.
COPY start-codeserver.sh /custom-cont-init.d/start-codeserver.sh
RUN chmod +x /custom-cont-init.d/start-codeserver.sh

EXPOSE 3000 8888
