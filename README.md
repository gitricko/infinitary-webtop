# infinitary-webtop

A complete Ubuntu MATE desktop and LLM-routing stack for AI agents and developers, in a single Docker container — open `http://localhost:3000` and get a full Linux desktop in your browser, pre-wired to multi-provider LLM routing. Built on the [LinuxServer.io webtop](https://docs.linuxserver.io/images/docker-webtop/) base image, and the runtime the [Infinitary](https://getinfinitary.com/downloads/) app runs inside.

[![Animated walkthrough: opening the Infinitary app windowed in the webtop desktop and configuring it](docs/assets/readme-demo.gif)](https://www.youtube.com/watch?v=7A7lOQVKUCQ)

[![The Ubuntu MATE desktop in a browser at localhost:3000, with the Infinitary app answering a message](docs/assets/readme-hero.png)](https://www.youtube.com/watch?v=7A7lOQVKUCQ)

*Both images link to the video walkthrough, which has higher resolution than either.*

<p align="center">
<!-- versions-begin: managed by scripts/sync-badges.sh — do not edit between markers -->
  <a href="https://www.npmjs.com/package/omniroute">
    <img src="https://img.shields.io/badge/OmniRoute-3.8.56-orange?logo=npm" alt="OmniRoute version">
  </a>
  <a href="https://www.npmjs.com/package/9router">
    <img src="https://img.shields.io/badge/9Router-0.6.5-green?logo=npm" alt="9Router version">
  </a>
  <a href="https://github.com/infinitary-labs/infinitary-apps">
    <img src="https://img.shields.io/badge/Infinitary-0.8.22-blue?logo=github" alt="Infinitary version">
  </a>
  <a href="https://nodejs.org">
    <img src="https://img.shields.io/badge/Node.js-26.15.1-brightgreen?logo=node.js" alt="Node.js version">
  </a>
  <a href="https://github.com/coder/code-server">
    <img src="https://img.shields.io/badge/Code%20Server-4.151.0-blue?logo=code" alt="Code Server version">
  </a>
<!-- versions-end -->
</p>

<p align="center">
<a href="https://github.com/gitricko/infinitary-webtop/actions/workflows/docker-publish.yml">
    <img src="https://github.com/gitricko/infinitary-webtop/actions/workflows/docker-publish.yml/badge.svg" alt="Last Docker Image Push">
  </a>
  <!-- Deliberately OUTSIDE the versions-begin/versions-end managed block:
       sync-badges.sh only rewrites the version block above, so this pill must
       survive every version bump untouched. -->
  <a href="https://github.com/gitricko/infinitary-webtop/actions/workflows/dep-drift-check.yml">
    <img src="https://github.com/gitricko/infinitary-webtop/actions/workflows/dep-drift-check.yml/badge.svg" alt="Dependency drift check">
  </a>
  <a href="https://github.com/gitricko/infinitary-webtop/commits/main">
    <img src="https://img.shields.io/github/last-commit/gitricko/infinitary-webtop" alt="Last commit">
  </a>
  <a href="LICENSE">
    <img src="https://img.shields.io/github/license/gitricko/infinitary-webtop" alt="License">
  </a>
  <a href="https://github.com/gitricko/infinitary-webtop/issues">
    <img src="https://img.shields.io/github/issues/gitricko/infinitary-webtop" alt="GitHub issues">
  </a>
</p>

<p align="center">
  <a href="#-what-you-get">What you get</a> ·
  <a href="#-quick-start">Quick start</a> ·
  <a href="#-build-from-source">Build from source</a> ·
  <a href="#-the-infinitary-app-baked-in-from-source">The Infinitary app</a> ·
  <a href="#-for-ai-agents-and-contributors">AI agents</a> ·
  <a href="#-ports-and-security">Ports and security</a> ·
  <a href="#-ssh-access-key-and-password">SSH</a> ·
  <a href="#ci-and-ghcr">CI and GHCR</a> ·
  <a href="docs/architecture.md">Architecture</a>
</p>

## 🧰 What you get

Open this repo in a GitHub Codespace (or any Docker host), start the container, and you get:

- A complete Ubuntu MATE desktop (Webtop) in your browser on port `3000`
- code-server IDE on port `8888`
- [OmniRoute](https://www.npmjs.com/package/omniroute) multi-provider LLM router on port `20128` (primary router, auto-failover)
- [9Router](https://github.com/decolua/9router) free-LLM proxy on port `7352` with the `auto-fastest` combo pre-configured
- [Infinitary](https://getinfinitary.com/downloads/) desktop app built from source at a pinned release tag and started windowless on container boot — control it from the Infinitary app on your own computer
- zsh + oh-my-zsh default shell
- SSH on host port `2244` — public-key auth by default, optional volume-persisted password ([setup](#-ssh-access-key-and-password))
- Tailscale for secure remote access
- A persistent Docker volume for config and settings
- Post-boot health diagnostics (`self-check`, run by hand and in CI) and CI that builds, boots, and tests the image on every build-relevant PR

When you're ready to go production, move the same Docker setup to your own machine or VPS.

**Designed for:**

- Developers and AI agents who want a full Linux desktop plus a working LLM stack in one container — no per-service installation
- GitHub Codespaces users who want a persistent, recoverable workspace
- Anyone evaluating or building on [Infinitary](https://getinfinitary.com/downloads/) who needs a ready-made runtime for its windowless app

This image gives you a booted desktop and a pre-wired LLM router in a few minutes — no per-service installation, no powerful PC, no GPU, no manual configuration. The first `make start` pulls a prebuilt multi-arch image (`linux/amd64` + `linux/arm64`); you only build from source if you are changing the image itself.

## 🚀 Quick start

### Prerequisites

- Docker with the compose plugin, or [Colima](https://github.com/abiosoft/colima) if your host has no Docker daemon (then run `make colima-start` first).
- Ports `3000` (webtop GUI), `8888` (code-server), `7352` (9Router), `20128` (OmniRoute), and `2244` (SSH) free on the host.

### The one command to try first

```bash
git clone https://github.com/gitricko/infinitary-webtop.git && cd infinitary-webtop
make start
```

This pulls the prebuilt multi-arch image from `ghcr.io/gitricko/infinitary-webtop:latest` — no source build required. Wait a few minutes: the first run pulls the image (several minutes on a slow link), then the container boots its services and prints `[ls.io-init] done.` in the log when initialization is complete. That marker means the boot scripts have finished — not that every service is answering yet: the routers can finish coming up in the background for another minute or two, so `http://localhost:20128` may refuse a connection right after it prints. Then open:

- `http://localhost:3000` — the desktop
- `http://localhost:8888` — code-server
- `http://localhost:20128` — OmniRoute
- `http://localhost:7352` — 9Router

> [!WARNING]
> Do not expose ports `8888` (code-server runs with `--auth none`) or `20128` (OmniRoute's login is disabled at boot) to the public internet. Keep this container on localhost, your LAN, or your tailnet — see [Ports and security](#-ports-and-security).

Start minimal: confirm the command above works before adding anything. Add options one at a time — a volume, an env var, a GPU flag — and keep the first run as close to the default as possible. When you need more: the codespace override below, or `make dev` after a source build.

Inside this codespace (or anywhere the default compose networks conflict), use the local override, which switches the container to the plain bridge network:

```bash
make start-codespace
```

Stop and remove the container, image, and config volume:

```bash
make stop
make clean
```

On a host without Docker, start and stop a Colima machine profile first:

```bash
make colima-start
make colima-stop
```

## 🔧 Build from source

You almost never need this — `make start` above already runs the published image. Build from source only when you are changing the image itself (Dockerfile, boot scripts, seed data), or to run a locally modified build:

```bash
make docker-build   # ~70-minute source build (Electron + pnpm build)
```

To boot what you just built, use `make dev` — one step that stops the pulled container, rebuilds, and starts compose against the local image (`DOCKER_URI=infinitary-webtop:latest`); plain `make start` never sets that and always pulls the published image:

```bash
make dev
```

## 📱 The Infinitary app (baked in, from source)

The [Infinitary](https://getinfinitary.com/downloads/) app is baked into the image **built from source** ([issue #11](https://github.com/gitricko/infinitary-webtop/issues/11), option B) and started windowless on container boot — pre-configured with a working OmniRoute connection, zero-click. There is nothing to `docker cp` and no manual install step.

First-run notes:

- The app has **no fixed port** — its task channel (`infinitary-axi` and friends) listens on an ephemeral loopback port of its own — so there is nothing to map or curl. `self-check` verifies it with a process check on the app's `run` marker plus a launch-path check that the running process is the source-build one (warning-level: a fresh container with no subscription connected has no running first mate, and boot succeeds regardless).
- To use it, install the [Infinitary desktop app](https://getinfinitary.com/downloads/) on your own computer, then join the container's run from it with the one-time link the app's headless guide describes ([app's headless guide](https://docs.getinfinitary.com/a-computer-with-no-screen/)). The packaged `infinitary link` CLI is not in the image (there is no package); the link flow runs through the desktop app pairing with the container's windowless run.
- **Seeing the UI in webtop (two built-in helpers).** The windowless `run` has no window — its pages draw on a private Xvfb display the app starts for itself — so there is nothing to look at in the webtop desktop. To configure the intelligence options by hand, open a real window inside webtop instead (same data folder, same first mate): run **`infinitary-ui`** from a terminal **as `abc`** (no `runuser`/`sudo` needed — you are already the user; `runuser` is root-only and refuses `abc`). It stops the headless supervisor and run (the supervisor is a keep-alive loop, so it must be stopped too, or it relaunches the app and fights the window for the single-instance lock), then relaunches the app windowed on the webtop's display. A webtop-desktop terminal already knows its display and the helper uses it as-is; over SSH (no `DISPLAY`) the helper detects the webtop's X server and says which display it picked — note the headless run's private Xvfb is **not** the desktop, so the helper never guesses `:0` blindly. The window appears in the webtop desktop (port 3000); the app's output goes to `/tmp/infinitary-ui.log`. `--no-sandbox` stays for the same reason as the boot path (Chromium's sandbox can't start unprivileged; the dialog stays structurally impossible either way). To put the container back to its normal headless state, run **`infinitary-headless`**: it kills the windowed app and re-establishes the flock-guarded headless supervisor in place — no container restart needed — and confirms the headless run is genuinely back (the same `run` marker `self-check` reads) before reporting success. Both helpers are idempotent and safe to run twice.
- **Pre-setting settings headlessly (`docker/seed-infinitary-settings.sh`).** Infinitary's settings are **not one file**: the main store is one SQLite DB (`~/.config/infinitary/firstmate.db`, table `settings(key, value)`, ~50 JSON rows, zod-validated on read); integrations are plain JSON files (`~/.config/infinitary/integrations/settings.json`); and **secrets live in the OS keyring** (Secret Service / GNOME Keyring over D-Bus). A headless container has no keyring daemon, so sign-ins are the one thing that can't be templated and must go through the paired desktop app. There is no settings CLI (`run --settings` is only a PATH list). The seed script presets the DB rows a headless container benefits from, using the app's own bundled `better-sqlite3` and the app's own upsert. It refuses to touch a running app's data, keeps existing rows unless `--force`, and accepts a custom `{ key: value }` file with `--file`. Run it before the first boot (or after stopping the app); the app applies its migrations on first open and the seeded rows survive. In the image, `start-infinitary.sh` installs the account-store half in its foreground and the rows half runs from its backgrounded supervisor once the app's schema exists (init-order audit: nothing waits in an init script's foreground); it is idempotent, so a restart changes nothing and a container that has since connected its own is never clobbered.
- Bump `INFINITARY_VERSION` (via `make check-deps-fix`, which also rewrites `INFINITARY_SHA` to the tag's commit) and rebuild to upgrade.

Apt lists are stripped from the image to keep it small, so run `apt-get update` inside the container before installing anything else.

<details>
<summary><strong>How the source build works, and why from source</strong></summary>

The Dockerfile clones `infinitary-labs/infinitary-apps` at the pinned release tag (`ARG INFINITARY_VERSION` + `ARG INFINITARY_SHA` — the exact commit the tag points at, verified at build time), runs `pnpm install --frozen-lockfile` and the production `pnpm build`, and ships the built tree under `/opt/infinitary` (build output `out/`, `node_modules/`, `resources/`, and the source tree the app's own self-source reads use).

Why from source: the packaged `.deb`'s launcher adds `--no-sandbox` where Chromium's sandbox cannot start (an unprivileged container), and the packaged app then shows the “Infinitary cannot turn its sandbox on here” dialog. An **unpackaged run from source never asks** — the app's startup check (upstream `infinitary-apps`'s `src/main/linuxStartup.ts`) only fires for packaged runs — so building from source and launching unpackaged makes the dialog structurally impossible, independent of container capabilities. A source build also has no in-place updater: the pin in the Dockerfile *is* the version control (bump via `make check-deps-fix`, rebuild — the distro-package way, with no stub needed).

On container boot, `docker/start-infinitary.sh` starts that build windowless — `node_modules/electron/dist/electron --no-sandbox out/main/index.js run`, the unpackaged-run launch (`run` is the app's headless command, docs: “A computer with no screen”) — under a flock-guarded keep-alive supervisor (same shape as OmniRoute's) so it never blocks boot and survives crashes. `--no-sandbox` is still passed on purpose: Chromium's own sandbox (not the dialog) cannot start in an unprivileged container, and the windowless run reports sandbox-off and runs anyway. Its state lives in `~/.config/infinitary` (Electron's XDG data dir; `~` is the persistent `/config` volume in this image) — the **same data folder the installed app opens** (docs: saved-data-compatibility — a run from source and the installed app share `<appData>/infinitary`, and the source run keeps a rollback copy of the record in `before-source-run/` when the build changes how it is saved) — so sign-ins and saved work survive restarts and image upgrades, and carry over from a `.deb`-installed app on the same volume (this image no longer ships the `.deb` path — it is a source build only).

</details>

<details>
<summary><strong>Zero-click seed: what the image pre-configures, and why</strong></summary>

**Zero-click headless configuration — the image ships pre-configured.** A fresh container starts with the OmniRoute connection already connected and the first mate already pointed at it; there is no UI pass and no typing. The image carries the connection as **data** (`docker/infinitary-seed/`, copied into `/opt/infinitary-seed` and applied to the data folder on **first boot** — never at build time, because `/config` is a named volume, so anything written under it during the build is shadowed by the empty volume on first run):

| What | Where | Why there |
|---|---|---|
| the connection itself | `~/.config/infinitary/accounts/<providerId>/<accountId>/custom-auth.json` + `accounts/registry.json` | a custom connection's whole definition lives in the account store, **never** in the DB; the vault attaches these files at boot |
| the first mate's pick | DB rows `firstmate-model`, `firstmate-account`, `model-slots`, `first-run`, `appearance`, `routing`, `launch` | these are settings rows, so they go in the DB |
| Diagnostics **off** | `/etc/infinitary/managed-policy.json` | the app's own administrator policy — see below |

The ids are the image's own fixed values, `fm-custom-0000000000000001` / `acct_0000000000000001`. The provider id **must** match `isCustomApiProvider`'s regex (`/^fm-custom-[a-f0-9]{16}$/`, upstream `infinitary-apps`'s `src/shared/customApi.ts`) or the vault never attaches it and the connection silently vanishes; the account id is unvalidated. Both are chosen so they read as seeded and can never collide with a real random one. The ids are **not** part of the check fingerprint, so fixing them does not disturb proof validation.

**Why data and not a copied DB:** a configured container's DB sits at a `schema_migrations` *higher* than the pinned tag (upstream `infinitary-apps` figures: 177 vs 178 at v0.8.19; the pin now sits at 197 with v0.8.22), and `assertSavedDataCompatible` refuses a history it does not know — "This version cannot open your saved work". Data files migrate with the app; a DB file cannot.

**Why the check runs on first start:** the seeded proof store is **empty** on purpose. The connection states the *server's* context (262144, OmniRoute's `context_length`) with an output limit OmniRoute does not publish (128000, typed — `assertCustomModelLimits` requires `0 < output < context`, and the app's own reader finds no `max_output_tokens` on this server). A carried-over proof would be a check made on another machine against numbers that may not match, so the app makes its own check against *this* container's OmniRoute. The lsio init runs `start-*.sh` in filename order, which puts `start-infinitary.sh` (i) **before** `start-omniroute.sh` (o) — so an earlier version waited for OmniRoute's `/healthz` in the script's foreground, and on a cold boot that wait could never succeed: it burned its full 180 s bound on every fresh container while sshd and tailscale stood behind it. The wait is **gone** (init-order audit): the supervisor probes `/healthz` in the background and records a marker once the router answers, the connection-store files are installed in the foreground (plain file copies, milliseconds), and the settings rows are applied by the background row-applier once the app's schema exists. With no OmniRoute the app still starts, its connection just comes up unchecked and `self-check` reports it as a warning.

**Diagnostics is off, and cannot be turned back on from the UI.** `/etc/infinitary/managed-policy.json` holds `{ "disableDiagnostics": true }`, read on every system (upstream `infinitary-apps`'s `src/core/policy/readPolicy.ts` → `folders: ["/etc/infinitary"]`). While that policy holds, `SharingService.followPolicy` drops the install ID and everything queued, `open()` refuses to send, and `setSwitch` refuses to turn it on. This is stronger than seeding a `sharing` row (which a person could flip back), and `/etc` is not writable by `abc`, so the switch cannot be undone from inside the container.

**Re-seeding by hand:** `make seed-infinitary` (or `docker exec -u abc <container> seed-infinitary`). It is idempotent — it never overwrites a file or a row a container already has, and refuses while the app runs. `--no-accounts` seeds only the account-store files (no DB rows); `--only-rows` seeds only the DB rows; `--force` replaces what is there. `scripts/check-deps.sh` validates the seed data against the pinned tag (ids, store layout, limits, policy) and **exits non-zero** if it went stale, so a version bump cannot silently ship a connection that never attaches.

</details>

## 🤖 For AI agents and contributors

> **🤖 AI agents: read this first.** Before changing anything in this repo or opening a PR, load the [developing-in-infinitary-webtop skill](.agents/skills/webtop-development/SKILL.md) — the non-negotiables, the boot model, the validation ladder, the known pitfalls with their CI evidence, and what "done" means here. It points into the other `.agents/skills/` (`ci-lint-check`, `dependency-version-check`, `docker-test-shell`) instead of duplicating them.

The full system design — container layers, the boot sequence, networking, and probes — is documented in [docs/architecture.md](docs/architecture.md).

## 🔒 Ports and security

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
On first boot (fresh volume) a background subshell of the script waits for `/healthz` (bounded, non-fatal — never in the init script's foreground, so no later boot script is held up), disables the login requirement, and creates the `auto-fastest` combo (bounded retry; it includes `openrouter/openrouter/free`, OpenRouter's free-model router); the database lives on the persistent volume at `/config/.omniroute/storage.sqlite`. On **every** boot the same backgrounded subshell then converges the router wiring: it appends `openrouter/openrouter/free` to the existing combo if missing (so upgraded volumes get it too) and runs `add-ninerouter-provider` to register the local 9Router as an OmniRoute provider whose free `oc/` models join the combo — all idempotent, all failures warnings, never boot failures. See [Built-in helpers](#built-in-helpers).
A flock-guarded supervisor loop keeps `omniroute serve` alive across crashes and re-runs.
If OmniRoute fails to start, the post-boot `self-check` reports it as a critical failure by probing `http://localhost:20128` (root), and CI fails the job; CI's separate bounded wait step is the one that asserts `http://localhost:20128/healthz` answers HTTP 200.

### Infinitary

This image bakes in the [Infinitary](https://getinfinitary.com/downloads/) desktop app **built from source** at the pinned `INFINITARY_VERSION` tag (issue #11, option B) and starts it windowless at boot (`docker/start-infinitary.sh`), unpackaged — which is what makes the sandbox dialog structurally impossible. It exposes no fixed port; see [The Infinitary app (baked in, from source)](#-the-infinitary-app-baked-in-from-source) for first-run and control instructions.

### 9Router

This image includes [9Router](https://github.com/decolua/9router) for free LLM API access through OpenCode model endpoints. 9Router is started on container boot on port `7352`. The default login password is `123456` and can be overridden via the `LOGIN_PASSWORD` environment variable — set `LOGIN_PASSWORD` in your host shell before `make start` (e.g., `LOGIN_PASSWORD=mysecret make start`); docker-compose passes it into the container. The `auto-fastest` model combo is configured using free `/oc/` models from `docker/9router-models.json`. Port `7352` is exposed on the host. Authentication is disabled once the boot script has logged in and flipped `requireLogin` and `requireApiKey` off; until then there is a brief login wall at `:7352`.
If 9Router fails to start, the post-boot `self-check` reports it as a critical failure by probing `http://localhost:7352/api/health`, and CI fails the job.

### code-server

A VS Code IDE in the browser at `http://localhost:8888`. It runs without authentication by design — see the [Ports and security](#-ports-and-security) warning at the top of this section before exposing it anywhere.

### 🔑 SSH access: key and password

The container runs an SSH server on its own port `22`, published on the Docker host as **port `2244`** — reachable over your tailnet or LAN. Two independent ways in:

```bash
ssh -p 2244 abc@<host>                  # password alone
ssh -p 2244 -i <your key> abc@<host>    # public key alone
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
ssh -p 2244 abc@<host>     # type the password. No key involved.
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

## 🛟 Support

- **Questions and help:** open a [GitHub issue](https://github.com/gitricko/infinitary-webtop/issues) — include what you ran and what you saw.
- **Bugs:** open a [GitHub issue](https://github.com/gitricko/infinitary-webtop/issues) too, but label the report as a bug and include the CI run id or the `boot-logs-<run_id>` artifact if you have one — it makes the diagnosis much faster.
- **Deeper reading:** [docs/architecture.md](docs/architecture.md) (system design and boot sequence) and [SECURITY.md](./SECURITY.md) (security policy).

## Built-in helpers

Four idempotent helpers ship in the image at `/usr/local/bin/` — on PATH for every user (`abc` included), so you can run them by name from any shell or over SSH (`docker exec -u abc <container> add-ninerouter-provider`). The two **router-provider helpers** register an OpenAI-compatible provider in OmniRoute and wire it into OmniRoute's `auto-fastest` combo — find-or-create node, dummy-credential connection, activate, import model, update the combo (never duplicate) — mirroring the OmniRoute "Add OpenAI Compatible" flow. **`add-ninerouter-provider`** registers the container's own 9Router (`http://127.0.0.1:7352/v1`) as the `ninerouter` provider and adds ONE entry, `ninerouter/auto-fastest`: 9Router's OpenAI-compatible API routes that id through its own `auto-fastest` combo (it picks the member free model per request), so one entry replaces a per-model fan-out; a re-run also folds away legacy per-model entries from earlier builds in the same update. Boot already runs it for you from `start-omniroute.sh`'s backgrounded subshell on every boot (bounded wait, degrades to warnings when a router is down — never a boot failure), so by hand it is only for re-wiring after a failure. **`add-tailscale-provider`** is the generalized twin (adapted from the minions `minions-llm-proxy-ops` skill) for registering any tailnet peer's OpenAI-compatible endpoint: `add-tailscale-provider <tailscale-ip>`, importing the model `qwen` (override with `MODEL_NAME=...`) and inserting it at the FRONT of the combo (it leads the declared order; `TSC_COMBO_POSITION=append` restores the old append behavior), with `--dry-run` to print the plan. On every boot the automation also ensures OmniRoute's `auto-fastest` carries `openrouter/openrouter/free` (OpenRouter's free-model router); `self-check` reports both wiring states as warnings when they are missing.

The two **Infinitary helpers** toggle the app between the headless run and a window in the webtop desktop: **`infinitary-ui`** stops the headless supervisor/run and opens the app windowed (port 3000) so the intelligence options can be configured by hand; **`infinitary-headless`** kills the windowed app and restores the headless run in place — no container restart. Both are safe to run as `abc` from a webtop terminal and idempotent; the full procedure and rationale live in [The Infinitary app](#-the-infinitary-app-baked-in-from-source) ("Seeing the UI in webtop").

## Dependency hygiene

Pinned versions live only in `docker/Dockerfile` ARGs. To check them against upstream and bump them:

```bash
make check-deps       # report: which pins have updates available
make check-deps-fix   # rewrite the Dockerfile ARGs + README badges
bash scripts/sync-9router-models.sh --check   # 9Router free-model list vs upstream
```

`.github/dependabot.yml` opens weekly PRs for Dockerfile base updates and GitHub Actions.

**Drift is also checked in CI, and drift fails.** `.github/workflows/dep-drift-check.yml` runs the same `scripts/check-deps.sh` on **every pull request** (no `paths:` filter — see below) and daily on a cron. Its pill is the one at the top of this README, so its colour is the fastest answer to "are we behind upstream?". Two different failures both go **red**, under different error titles so the log says which one fired:

- **drift found** (a pin is behind upstream — an `[UPDATE AVAILABLE]` or `[DESYNC]` row) → **red**. This is deliberate: the red *is* the signal, and it stays red until someone runs `make check-deps-fix` and re-bakes the image. The consequence is accepted on purpose — every upstream release turns the check red until a bump PR lands. There is no auto-bump and no allowlist here by design.
- **the check itself is broken** (a pin resolves to `UNAVAILABLE`, a seed invariant fails, README badges drifted from the Dockerfile) → **red**. A check that cannot resolve upstream reads as "nothing to report" while learning nothing, so it must not be allowed to rot quietly.

The distinction only survives in the messages: a drift failure means "upstream moved, go bump", a broken-check failure means "something in this repo is wrong". Both exit non-zero.

It is a separate workflow from the image build because it needs a `schedule:` trigger that `docker-publish.yml` must never have (a weekly cron there would re-push `:latest` every week for a ~70-minute build), and because it consumes a different set of paths — `scripts/check-deps.sh`, `scripts/sync-badges.sh`, `docker/infinitary-seed/**`, README's badge block — none of which the Docker build reads, so it cannot sit behind that build's `paths:` filter without widening it. Its own `pull_request` trigger is deliberately **unfiltered**: on a PR that matches no path GitHub records *no checks at all*, which is why `docker-publish.yml` must never be marked a required status check — this workflow always records a check, so marking **it** required cannot hang a PR.

## CI and GHCR

`.github/workflows/docker-publish.yml` builds the image on every PR and push to `main` that touches `docker/**`, the workflow file itself, the compose files, or the `Makefile`, boots the container, and waits until `http://localhost:3000` and `http://localhost:8888` answer HTTP 200.
It then asserts OmniRoute's health endpoint (`:20128/healthz`), verifies oh-my-zsh installed for the `abc` user and sshd on `:22`, **audits the boot log itself** (every `[custom-init]` script exited 0, `self-check` never ran in the init path, `[ls.io-init] done.` printed, and a wall-time gate: each init script's foreground span — measured from `[init-clock]` epoch stamps the scripts print — must stay inside a per-script budget, and the whole sequence inside an aggregate bound, so a foreground-wait regression fails the job instead of silently stalling a real host), and runs the container's `self-check`, which polls every service this image ships (Webtop `3000`, code-server `8888`, 9Router `7352`, OmniRoute `20128`, sshd `22`, plus model lists, a Tailscale report, and a disk report) and fails the job only on a critical failure (exit code 2) — warnings, such as a logged-out Tailscale, pass.
`self-check` never runs during boot itself — it is a post-boot diagnostic only. See [CI boot validation (post-mortem)](#-ci-boot-validation-post-mortem) for why the boot-log audit exists.
Boot logs (full container boot log, compose log, service logs) are uploaded as a build artifact on every run.

**Which commits build:** the workflow's `paths:` filters cover every path the Docker build consumes — `docker/**` (the build context: Dockerfile, boot scripts, JSON), the workflow file itself, the compose files and the `Makefile` (CI starts the container through `make start`). A README-only or docs-only commit does **not** trigger a build; `release: published` and manual `workflow_dispatch` runs always do. See the comment at the top of `.github/workflows/docker-publish.yml` for the full reasoning.

Pushes to `main` (and manual `workflow_dispatch` runs with `manual_push=yes`) additionally push multi-arch images (`linux/amd64`, `linux/arm64`) to `ghcr.io/gitricko/infinitary-webtop` as `:latest` (or `:test` for manual runs) and `:<commit sha>`.
Pull requests never push images.

## 🔥 CI boot validation (post-mortem)

<details>
<summary><strong>The incident, the failure class, and the gate that keeps it fixed (kept verbatim — read this before touching CI or the boot path)</strong></summary>

**The failure class this prevents:** a green CI run whose container never actually booted correctly. On 2026-12-17 (CI run 50098951417) the image was broken on every host boot while CI passed, for three compounding reasons:

1. **Boot-time init ordering.** The lsio base image runs *every* `*.sh` in `/custom-cont-init.d/` at boot, in filename-alphabetical order. `self-check.sh` was copied into that directory (the Dockerfile's `COPY *.sh` glob matched it in addition to the separate copy at `/usr/local/bin/self-check`). Alphabetically `self-check.sh` sorts before `start-*.sh`, so its 600s port-poll ran first, found no services up yet, printed `FAILED — 1 critical`, exited 2, and held every real service start behind that dead wait (~11 minutes of boot time).
2. **A boot script that crashes.** `sync-9router-models.sh` is a host-side maintenance tool, but it matched `*.sh` and was copied into the init dir, where it died every boot with `FileNotFoundError: docker/9router-models.json` (a repo-relative path that does not exist inside the image).
3. **End-state-only checks.** CI probed the ports *after* the boot scripts eventually finished, so by assertion time everything was healthy and the broken boot path left no failing signal. The job log even contained the boot-time self-check's `FAILED` report and passed anyway.

hermes-webtop (the source this repo mirrors) never had this problem because its Dockerfile copies `self-check.sh` out of the init path (`RUN mv /custom-cont-init.d/self-check.sh /usr/local/bin/self-check`) and its init dir contains only `start-*.sh` boot scripts that background their services (`nohup ... &`) instead of blocking each other.

**The fix, and the gate that keeps it fixed** (all in `.github/workflows/docker-publish.yml`):

- The Dockerfile copies **only `start-*.sh` + `common.sh` + `*.json`** into `/custom-cont-init.d`; `self-check` ships solely as `/usr/local/bin/self-check`. The sync tool moved to `scripts/`, outside the image's boot path entirely.
- After boot, CI **audits the boot log itself**, not just the end state: every `[custom-init]` script must have `exited 0`, `self-check` must never appear in the `[custom-init]` sequence, `[ls.io-init] done.` must be present, and every script's foreground wall time (its `[init-clock]` epoch stamps) must stay inside its budget with the whole sequence inside an aggregate bound. Any violation fails the job.
- CI still runs `self-check` post-boot and fails on exit 2, waits on a bounded timer for ports 3000/8888/20128, and uploads the full boot log (`container-boot.log`, `docker-compose.log`, service `/tmp/*.log`) as the `boot-logs-<run_id>` artifact on every run — success or failure. A reviewer (or the supervising agent) validating a PR downloads that artifact and checks the boot sequence printed correctly.

**Never regress to:** copying every `*.sh` into `/custom-cont-init.d`; putting any long-polling or diagnostic script in the init dir; or declaring the boot healthy based only on post-boot port probes. The boot log audit is the gate — if it is ever removed or softened, this failure class returns silently.

</details>

## 📄 License

MIT — see [LICENSE](./LICENSE)
