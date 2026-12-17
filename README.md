# infinitary-webtop

A browser-based Ubuntu MATE desktop (LinuxServer.io webtop base) with LLM routing built in — the runtime shell the Infinitary app is built into.

<p align="center">
<!-- versions-begin: managed by scripts/sync-badges.sh — do not edit between markers -->
  <a href="https://www.npmjs.com/package/omniroute">
    <img src="https://img.shields.io/badge/OmniRoute-3.8.55-orange?logo=npm" alt="OmniRoute version">
  </a>
  <a href="https://www.npmjs.com/package/9router">
    <img src="https://img.shields.io/badge/9Router-0.6.3-green?logo=npm" alt="9Router version">
  </a>
  <a href="https://nodejs.org">
    <img src="https://img.shields.io/badge/Node.js-26.15.0-brightgreen?logo=node.js" alt="Node.js version">
  </a>
  <a href="https://github.com/coder/code-server">
    <img src="https://img.shields.io/badge/Code%20Server-4.150.0-blue?logo=code" alt="Code Server version">
  </a>
<!-- versions-end -->
</p>

<p align="center">
<a href="https://github.com/gitricko/infinitary-webtop/actions/workflows/docker-publish.yml">
    <img src="https://github.com/gitricko/infinitary-webtop/actions/workflows/docker-publish.yml/badge.svg" alt="Last Docker Image Push">
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/github/license/gitricko/infinitary-webtop" alt="License">
  </a>
  <a href="https://github.com/gitricko/infinitary-webtop/issues">
    <img src="https://img.shields.io/github/issues/gitricko/infinitary-webtop" alt="GitHub issues">
  </a>
</p>

Open this repo in a GitHub Codespace, start the container, and you get:

- A complete Ubuntu MATE desktop (Webtop) in your browser on port `3000`
- code-server IDE on port `8888`
- [OmniRoute](https://www.npmjs.com/package/omniroute) multi-provider LLM router on port `20128` (primary router, auto-failover)
- [9Router](https://github.com/decolua/9router) free-LLM proxy on port `7352` with the `auto-fastest` combo pre-configured
- zsh + oh-my-zsh default shell
- SSH on host port `2222` — public-key auth by default, optional volume-persisted password ([setup](#🔑-ssh-access-key-and-password))
- Tailscale for secure remote access
- A persistent Docker volume for config and settings
- Boot-time health diagnostics (`self-check`) and CI that builds, boots, and tests the image on every PR

When you're ready to go production, move the same Docker setup to your own machine or VPS.

## Prerequisites

- Docker with the compose plugin, or [Colima](https://github.com/abiosoft/colima) if your host has no Docker daemon.
- Ports `3000` (webtop GUI), `8888` (code-server), `7352` (9Router), `20128` (OmniRoute), and `2222` (SSH) free on the host.

## Build and run

Build the image locally:

```
make docker-build
```

Boot it with the locally built image:

```
make start
```

Then open `http://localhost:3000` for the desktop, `http://localhost:8888` for code-server, `http://localhost:20128` for OmniRoute, and `http://localhost:7352` for 9Router.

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

`.github/workflows/docker-publish.yml` builds the image on every PR and push to `main` that touches `docker/**` or the workflow file itself, boots the container, and waits until `http://localhost:3000` and `http://localhost:8888` answer HTTP 200.
It then asserts OmniRoute's health endpoint (`:20128/healthz`), verifies oh-my-zsh installed for the `abc` user and sshd on `:22`, **audits the boot log itself** (every `[custom-init]` script exited 0, `self-check` never ran in the init path, `[ls.io-init] done.` printed), and runs the container's `self-check`, which polls every service this image ships (Webtop `3000`, code-server `8888`, 9Router `7352`, OmniRoute `20128`, sshd `22`, plus model lists, a Tailscale report, and a disk report) and fails the job only on a critical failure (exit code 2) — warnings, such as a logged-out Tailscale, pass.
`self-check` never runs during boot itself — it is a post-boot diagnostic only. See [CI boot validation (post-mortem)](#-ci-boot-validation-post-mortem) for why the boot-log audit exists.
Boot logs (full container boot log, compose log, service logs) are uploaded as a build artifact on every run.

Pushes to `main` (and manual `workflow_dispatch` runs with `manual_push=yes`) additionally push multi-arch images (`linux/amd64`, `linux/arm64`) to `ghcr.io/gitricko/infinitary-webtop` as `:latest` (or `:test` for manual runs) and `:<commit sha>`.
Pull requests never push images.

## 🔥 CI boot validation (post-mortem)

**The failure class this prevents:** a green CI run whose container never actually booted correctly. On 2026-12-17 (CI run 50098951417) the image was broken on every host boot while CI passed, for three compounding reasons:

1. **Boot-time init ordering.** The lsio base image runs *every* `*.sh` in `/custom-cont-init.d/` at boot, in filename-alphabetical order. `self-check.sh` was copied into that directory (the Dockerfile's `COPY *.sh` glob matched it in addition to the separate copy at `/usr/local/bin/self-check`). Alphabetically `self-check.sh` sorts before `start-*.sh`, so its 600s port-poll ran first, found no services up yet, printed `FAILED — 1 critical`, exited 2, and held every real service start behind that dead wait (~11 minutes of boot time).
2. **A boot script that crashes.** `sync-9router-models.sh` is a host-side maintenance tool, but it matched `*.sh` and was copied into the init dir, where it died every boot with `FileNotFoundError: docker/9router-models.json` (a repo-relative path that does not exist inside the image).
3. **End-state-only checks.** CI probed the ports *after* the boot scripts eventually finished, so by assertion time everything was healthy and the broken boot path left no failing signal. The job log even contained the boot-time self-check's `FAILED` report and passed anyway.

hermes-webtop (the source this repo mirrors) never had this problem because its Dockerfile copies `self-check.sh` out of the init path (`RUN mv /custom-cont-init.d/self-check.sh /usr/local/bin/self-check`) and its init dir contains only `start-*.sh` boot scripts that background their services (`nohup ... &`) instead of blocking each other.

**The fix, and the gate that keeps it fixed** (all in `.github/workflows/docker-publish.yml`):

- The Dockerfile copies **only `start-*.sh` + `*.json`** into `/custom-cont-init.d`; `self-check` ships solely as `/usr/local/bin/self-check`. The sync tool moved to `scripts/`, outside the image's boot path entirely.
- After boot, CI **audits the boot log itself**, not just the end state: every `[custom-init]` script must have `exited 0`, `self-check` must never appear in the `[custom-init]` sequence, and `[ls.io-init] done.` must be present. Any violation fails the job.
- CI still runs `self-check` post-boot and fails on exit 2, waits on a bounded timer for ports 3000/8888/20128, and uploads the full boot log (`container-boot.log`, `docker-compose.log`, service `/tmp/*.log`) as the `boot-logs-<run_id>` artifact on every run — success or failure. A reviewer (or the supervising agent) validating a PR downloads that artifact and checks the boot sequence printed correctly.

**Never regress to:** copying every `*.sh` into `/custom-cont-init.d`; putting any long-polling or diagnostic script in the init dir; or declaring the boot healthy based only on post-boot port probes. The boot log audit is the gate — if it is ever removed or softened, this failure class returns silently.

## Ports and security

`code-server` runs with `--auth none`, so treat port `8888` as development-only: do not expose it publicly, or put an authenticated reverse proxy in front of it.

### Tailscale

This image includes [Tailscale](https://tailscale.com/) for secure LAN access into the webtop container. Tailscale is started on container boot. If Tailscale is not logged in, the container will still boot successfully - a login hint will be printed, but the CI boot assertion on ports `3000`/`8888` will not fail. Log in with:

```
tailscale up
```

No host ports are mapped for Tailscale; it runs on the internal overlay network.

### OmniRoute — Port 20128

This image includes [OmniRoute](https://www.npmjs.com/package/omniroute) as the primary multi-provider LLM router with auto-failover, started on container boot by `docker/start-omniroute.sh`.
It is served (dashboard + API) on port `20128`, exposed on the host.
On first boot (fresh volume) the script waits for `/healthz`, disables the login requirement, and creates the `auto-fastest` combo; the database lives on the persistent volume at `/config/.omniroute/storage.sqlite`.
A flock-guarded supervisor loop keeps `omniroute serve` alive across crashes and re-runs.
If OmniRoute fails to start, the boot self-check reports it as a critical failure by probing `http://localhost:20128/healthz`, and CI fails the job.

### 9Router

This image includes [9Router](https://github.com/decolua/9router) for free LLM API access through OpenCode model endpoints. 9Router is started on container boot on port `7352`. The default login password is `123456` and can be overridden via the `LOGIN_PASSWORD` environment variable (e.g., `-e LOGIN_PASSWORD=mysecret`). The `auto-fastest` model combo is configured using free `/oc/` models from `docker/9router-models.json`. Port `7352` is exposed on the host. No authentication is required after `requireLogin` and `requireApiKey` are disabled at boot.
If 9Router fails to start, the boot self-check reports it as a critical failure by probing `http://localhost:7352/api/health`, and CI fails the job.

### code-server

`code-server` runs with `--auth none`, so treat port `8888` as development-only: do not expose it publicly, or put an authenticated reverse proxy in front of it.

### 🔑 SSH access: key and password

The container runs an SSH server on its own port `22`, published on the Docker host as **port `2222`** — reachable over your tailnet or LAN. Two independent ways in:

```bash
ssh -p 2222 abc@<host>                  # password alone
ssh -p 2222 -i <your key> abc@<host>    # public key alone
```

**Either one alone is sufficient** — key *and* password are separate authentication methods, not two factors of the same one.

- **Public key** — paste it into `/config/.ssh/authorized_keys` (inside the container; on the host at `<vol>/.ssh/authorized_keys`).
- **Password** — one-time setup below. It lives only on the persistent volume, never in the image.

The design tradeoff, stated plainly: a password on a port that is reachable beyond your tailnet is brute-forceable. Tailscale and the physical host are the security layers that make this acceptable; if the port must be exposed publicly, do not set a password and rely on key-only authentication instead.

#### One-time password setup (on the Docker host)

`docker-compose` deploys a volume named `infinitary-webtop-config` mounted at `/config`. The password hash lives in a subdirectory of that volume, `.ssh-host/`:

```bash
openssl passwd -6 \
  | sudo tee /var/lib/docker/volumes/infinitary-webtop-config/_data/.ssh-host/abc.passwd
    # prompts for the new password; writes the sha512-crypt hash, never the cleartext
sudo chmod 600 /var/lib/docker/volumes/infinitary-webtop-config/_data/.ssh-host/abc.passwd
docker restart infinitary-webtop
```

From then on:

```bash
ssh -p 2222 abc@<host>     # type the password. No key involved.
```

Inside the container the same file is `/config/.ssh-host/abc.passwd` — a single sha512-crypt hash line. Rotating the password repeats the same steps with the new hash (`chpasswd -e` replaces the shadow field wholesale). Removing the password is a full stop: delete the hash file and restart, and the boot script writes `PasswordAuthentication no` + `AuthenticationMethods publickey` and forces the account's shadow field to the never-matching marker `*`, so the previously working password is provably dead. Public-key login is unaffected. See [SECURITY.md](./SECURITY.md) for the full invariant.

### Shell

The default shell for both `root` and `abc` is zsh with [oh-my-zsh](https://ohmyz.sh/) installed on first boot (`docker/start-ohmyzsh.sh`).

## 🆙 Upgrade to a new image version

```bash
git pull              # pulls latest version
make update-image     # re-pulls the image; after restart, all history is kept
```

## 💾 Backup & Restore

Your configuration and settings are persisted in a Docker volume.
Convenient `make` targets back up and restore this data (e.g. across Codespace recreation):

```bash
make backup           # creates backup/infinitary_config_backup.tar.gz
make restore          # restores from backup/infinitary_config_backup.tar.gz
```

**💡 Tip:** Always back up before making significant changes. Restore overwrites the existing volume data, so test in a separate environment first if you're unsure.

## Dependency hygiene

Pinned versions live only in `docker/Dockerfile` ARGs. To check them against upstream and bump them:

```bash
make check-deps       # report: which pins have updates available
make check-deps-fix   # rewrite the Dockerfile ARGs + README badges
bash scripts/sync-9router-models.sh --check   # 9Router free-model list vs upstream
```

`.github/dependabot.yml` opens weekly PRs for Dockerfile base updates and GitHub Actions.

## 📄 License

MIT — see [LICENSE](./LICENSE)
