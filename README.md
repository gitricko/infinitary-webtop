# infinitary-webtop

A blank webtop scaffold, ready for the Infinitary app.
It ships a browser-based Ubuntu MATE desktop (LinuxServer.io webtop base) with code-server on port 8888 and nothing else - no agent tooling is baked in.
Use it as the runtime shell the Infinitary app will be built into.

## Prerequisites

- Docker with the compose plugin, or [Colima](https://github.com/abiosoft/colima) if your host has no Docker daemon.
- Ports `3000` (webtop GUI) and `8888` (code-server) free on the host.

## Build and run

Build the image locally:

```
make docker-build
```

Boot it with the locally built image:

```
make start
```

Then open `http://localhost:3000` for the desktop and `http://localhost:8888` for code-server.

Inside this codespace (or anywhere the default compose networks conflict), use the local override, which switches the container to the plain bridge network:

```
make start-codespace
```

Rebuild and restart against the local image in one step:

```
make dev
```

Stop and remove the container, image, and config volume:

```
make stop
make clean
```

On a host without Docker, start and stop a Colima machine profile first:

```
make colima-start
make colima-stop
```

## Installing the Infinitary app

The image bakes the Infinitary `.deb` hard dependencies (`xvfb`, `libfuse2t64`), so the install needs no `apt-get update` first:

```
docker cp infinitary-0.8.19-linux-amd64.deb infinitary-webtop:/tmp/
docker exec infinitary-webtop apt-get install -y /tmp/infinitary-0.8.19-linux-amd64.deb
```

Apt lists are stripped from the image to keep it small, so run `apt-get update` inside the container before installing anything else.

## CI and GHCR

`.github/workflows/docker-publish.yml` builds the image on every PR and push to `main` that touches `docker/**` or the workflow file itself, boots the container, and fails unless `http://localhost:3000` answers HTTP 200.
Boot logs are uploaded as a build artifact on every run.

Pushes to `main` (and manual `workflow_dispatch` runs with `manual_push=yes`) additionally push multi-arch images (`linux/amd64`, `linux/arm64`) to `ghcr.io/gitricko/infinitary-webtop` as `:latest` (or `:test` for manual runs) and `:<commit sha>`.
Pull requests never push images.

## Ports and security

`code-server` runs with `--auth none`, so treat port `8888` as development-only: do not expose it publicly, or put an authenticated reverse proxy in front of it.

### Tailscale

This image includes [Tailscale](https://tailscale.com/) for secure LAN access into the webtop container. Tailscale is started on container boot. If Tailscale is not logged in, the container will still boot successfully - a login hint will be printed, but the CI boot assertion on ports `3000`/`8888` will not fail. Log in with:

```
tailscale up
```

No host ports are mapped for Tailscale; it runs on the internal overlay network.

### 9Router

This image includes [9Router](https://github.com/decolua/9router) for free LLM API access through OpenCode model endpoints. 9Router is started on container boot on port `7352`. The default login password is `123456` and can be overridden via the `LOGIN_PASSWORD` environment variable (e.g., `-e LOGIN_PASSWORD=mysecret`). The `auto-fastest` model combo is configured using free `/oc/` models from `docker/9router-models.json`. Port `7352` is exposed on the host. No authentication is required after `requireLogin` and `requireApiKey` are disabled at boot.

### code-server

`code-server` runs with `--auth none`, so treat port `8888` as development-only: do not expose it publicly, or put an authenticated reverse proxy in front of it.