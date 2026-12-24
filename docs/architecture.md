# Infinitary-Webtop Architecture

Infinitary-webtop is a self-contained Docker container that gives you a full Linux desktop with code-server and multi-provider LLM routing — all accessible from your browser. It's the runtime shell the Infinitary app is built into.

> **🤖 Developing here?** Load the [webtop-development skill](../.agents/skills/webtop-development/SKILL.md) first — the development standard for this repo (boot model, validation ladder, pitfalls, definition of done).

All URIs are explicitly configured without password protection. This is by design: the author expects the container to be run behind a reverse proxy (or GitHub auth via Codespaces) and/or use Tailscale for secure access.

## Architecture Diagram

```mermaid
flowchart TB
    subgraph External["🌐 Outside Container"]
        Browser[🖥️ User Browser]
        LLMProvider[☁️ LLM Provider<br/>External API]
    end

    subgraph Frontend["🎨 Frontend Layer — Browser Accessible"]
        CodeServer[Code-Server<br/>VS Code in Browser<br/>:8888]
        WebTop[WebTop GUI<br/>KasmVNC Desktop<br/>:3000]
        OmniRouteDash[OmniRoute Dashboard<br/>Web UI · Model Router<br/>:20128]
        9RouterDash[9Router Dashboard<br/>Web UI · Free Proxy<br/>:7352]
    end

    subgraph AI["🧠 AI / Model Layer — LLM Backends"]
        OmniRouteAPI[OmniRoute API<br/>LLM Router · Auto-Failover<br/>:20128]
        9RouterProxy[9Router Proxy<br/>Free-Tier LLM Proxy<br/>:7352]
    end

    subgraph Infra["🏗️ Infrastructure — Networking, Persistence, Probes"]
        SSHD[SSHD<br/>:22 → host :2244]
        Tailscale[Tailscale<br/>VPN · Userspace Mode]
        DockerVol[📦 Docker Volume<br/>/config · Persistent]
        DockerNet[🌐 Docker Network<br/>Bridge · Internal]
        SelfCheck[🩺 Self-Check<br/>Health Probes]
    end

    %% Browser access
    Browser -- "HTTPS" --> Frontend

    %% Dashboard ↔ API internal arrows
    OmniRouteDash -.->|"Dashboard ↔ API"| OmniRouteAPI
    9RouterDash -.->|"Dashboard ↔ Proxy"| 9RouterProxy

    %% AI → External
    OmniRouteAPI -- "Configured providers" --> LLMProvider
    9RouterProxy -.-> LLMProvider

    %% Infra
    SSHD -.-> Browser
    Tailscale -.-> Browser
    DockerVol -.- OmniRouteAPI
    DockerNet -.- OmniRouteAPI
    SelfCheck -.- OmniRouteAPI

    %% Styling
    classDef frontend fill:#e0f7fa,stroke:#00acc1,color:#006064
    classDef ai fill:#fff3e0,stroke:#fb8c00,color:#e65100
    classDef infra fill:#eceff1,stroke:#78909c,color:#37474f
    classDef external fill:#f3e5f5,stroke:#ab47bc,color:#4a148c

    class CodeServer,WebTop,OmniRouteDash,9RouterDash frontend
    class OmniRouteAPI,9RouterProxy ai
    class SSHD,Tailscale,DockerVol,DockerNet,SelfCheck infra
    class Browser,LLMProvider external
```

## Components

### 🎨 WebTop GUI — Port 3000

Provides a full Ubuntu MATE desktop environment inside your browser using KasmVNC. Started by the base `lscr.io/linuxserver/webtop` image's ENTRYPOINT; always running while the container is up.

### 📝 Code-Server — Port 8888

VS Code in your browser, installed pinned (`CODE_SERVER_VERSION`) and started by `docker/start-codeserver.sh` with `--auth none --bind-addr 0.0.0.0:8888`. Deliberately a blank scaffold: no agent extensions are preinstalled. Keep the port private (see SECURITY).

### 🚦 OmniRoute API/Dashboard — Port 20128

The primary multi-provider LLM router with auto-failover. Installed pinned (`OMNIROUTE_VERSION`) from npm, launched by `docker/start-omniroute.sh` as a flock-guarded supervisor loop running `omniroute serve --no-open --log` (restarts with bounded backoff; single instance per container). On first boot (no `/config/.omniroute/storage.sqlite`) a background subshell waits for `/healthz` (bounded, non-fatal), disables the login requirement, and creates the `auto-fastest` combo (bounded retry) — none of it in the init script's foreground, so it never blocks the scripts that follow. Redis is disabled (`REDIS_URL=''`). The database lives on the persistent volume.

### 📊 9Router Proxy/Dashboard — Port 7352

A free-tier LLM API proxy over OpenCode model endpoints. Installed pinned (`NINEROUTER_VERSION`) from npm, started by `docker/start-ninerouter.sh`; the `/api/health` poll, login, `requireLogin`/`requireApiKey` flip, `auto-fastest` combo recreation from `docker/9router-models.json` (free `oc/` models) and the one-shot chat smoke test (bounded, non-fatal — an upstream 429 is a warning) all run in a background subshell so they never block the boot sequence. Global `wreq-js`/`playwright-core` packages ship alongside (kept per the captain's ruling on issue #20 comment 7909952413: 9Router needs them at runtime).

### 🏠 Infinitary App — baked in from source, no fixed port

The [Infinitary](https://getinfinitary.com/downloads/) desktop app, **built from source** at a pinned release tag (`INFINITARY_VERSION` + `INFINITARY_SHA`, the exact commit the tag points at — issue #11, option B): a multi-stage Docker build clones `infinitary-labs/infinitary-apps` at the tag, runs `pnpm install --frozen-lockfile` and the production `pnpm build`, and ships the tree under `/opt/infinitary` (`out/` build output, `node_modules/` including the Electron binary, `resources/`, and the source tree). `docker/start-infinitary.sh` starts it at boot windowless and **unpackaged** — `node_modules/electron/dist/electron out/main/index.js run --no-sandbox` — under a flock-guarded supervisor loop, so it never blocks boot and restarts on crashes. Unpackaged is the point: the app's sandbox dialog only fires for packaged runs (`src/main/linuxStartup.ts`), so this launch path never shows it. Its task channel listens on an ephemeral loopback port — nothing to map or probe; control it from the Infinitary desktop app on another computer (the app's headless/link flow). State persists in `~/.config/infinitary` (Electron's XDG data dir on Linux; `/config` in this image) — the same data folder the installed app opens. There is no in-place updater: the Dockerfile pin is the version control.

### 🔑 SSHD — Port 22 (host 2244)

OpenSSH server provisioned at boot by `docker/start-sshd.sh`: host keys, authorized_keys, and the password state all live on the persistent volume, and the script derives one auth state per boot and forces `sshd_config` + `/etc/shadow` to agree with it. See [SECURITY.md](../SECURITY.md) for the full invariant.

### 🔒 Tailscale

Zero-config VPN for secure remote access. Started by `docker/start-tailscale.sh` in userspace mode with statedir at `/config/.tailscale`. Not auto-logged-in — run `tailscale up` manually when needed; boot does not require it.

### 🐚 Shell

zsh is the default shell for `root` and `abc`. `docker/start-ohmyzsh.sh` installs oh-my-zsh on first boot and keeps `~/.local/bin` on PATH.

### 🩺 Self-Check — /usr/local/bin/self-check

Post-boot health diagnostic. Probes the service ports (WebTop `:3000`, CodeServer `:8888`, 9Router `:7352`, OmniRoute `:20128`, sshd `:22`), the SSH auth-state invariant, both routers' model lists, the Infinitary app's process state (run-marker pid, warning-level), Tailscale login state, and disk usage. Exit codes: `0` all ok, `1` warnings only, `2` critical failure. It deliberately lives outside `/custom-cont-init.d/` so the boot init never runs it; CI runs it after boot as the gate — see the README's [CI boot validation](../README.md#-ci-boot-validation-post-mortem) section.

### 💾 Docker Volume — /config

A named Docker volume (`infinitary-webtop-config`) mounted at `/config` that persists everything: OmniRoute's SQLite store, 9Router state, SSH host keys and password hash, Tailscale state, shell config, and user files. Back it up with `make backup` / restore with `make restore`.

## Boot Sequence

The base image runs every `*.sh` in `/custom-cont-init.d/` on boot, in filename-alphabetical order (plus `common.sh` helpers). Only `start-*.sh` files and `common.sh` are copied into that directory; each start script backgrounds its service (`nohup ... &` or a flock-guarded supervisor loop) and the init runs them one after another without any single script blocking the rest for minutes. The rule, after the init-order audit: **an init script's foreground may only do instant work (chowns, file copies, launches) plus short bounded verification — every wait for a service belongs in a backgrounded subshell**, because a wait in script N delays every script alphabetically after N, and filename order can put a script ahead of the very service it waits for (start-infinitary.sh runs before start-omniroute.sh, so Infinitary can never wait-for-OmniRoute in the foreground). CI enforces this with a per-script wall-clock budget gate over `[init-clock]` epoch stamps each script prints (see the workflow's boot-log audit).

1. `common.sh` — helper functions (`sync_desktop_file`, `ensure_ownership`)
2. `start-codeserver.sh` — code-server on :8888 (backgrounded)
3. `start-ninerouter.sh` — 9Router on :7352 (backgrounded); readiness wait, combo and smoke test in a background subshell
4. `start-ohmyzsh.sh` — oh-my-zsh install + PATH wiring (whole script backgrounded)
5. `start-omniroute.sh` — OmniRoute flock supervisor; first-boot initialization (healthz wait, login flip, combo) in a background subshell. On every boot (fresh or existing volume) the same backgrounded subshell also converges the router wiring: ensure `openrouter/openrouter/free` is in the `auto-fastest` combo and run `add-ninerouter-provider` (ships at `/usr/local/bin/add-ninerouter-provider`) to register 9Router as an OmniRoute provider
6. `start-sshd.sh` — sshd on :22 (host :2244)
7. `start-tailscale.sh` — Tailscale (login is manual)
8. `start-infinitary.sh` — Infinitary app (source build at `/opt/infinitary`, `electron out/main/index.js run`, windowless, unpackaged) under a flock supervisor (backgrounded); foreground does only the file-copy account-store install and the launch — the OmniRoute probe and the settings-row applier run in the background. Fresh containers seed `auto-fastest` into all four difficulty slots (on demand / hard / normal / simple) via the `model-slots` settings row, per the captain's standing posture.

`self-check.sh` is copied to `/usr/local/bin/self-check`, NOT into `/custom-cont-init.d/`: it polls service ports for up to 600s and must only ever run post-boot (CI's boot gate), never as an init script holding up service starts. See [Boot validation](#-ci-boot-validation) below.

## Port Map

| Port | Service | What It Does | Exposed on host? |
|------|---------|-------------|----------|
| 3000 | **WebTop GUI** | Ubuntu MATE desktop in browser via KasmVNC | ✅ Yes |
| 8888 | **Code-Server** | VS Code in browser (blank scaffold) | ✅ Yes |
| 20128 | **OmniRoute API/Dashboard** | Primary LLM router, auto-failover | ✅ Yes |
| 7352 | **9Router API/Dashboard** | Free-tier LLM proxy | ✅ Yes |
| 22 → 2244 | **SSHD** | SSH access (tailnet/LAN) | ✅ Yes (as 2244) |
| — | **Tailscale** | Overlay-network VPN | ❌ Internal |

## Tooling

- `scripts/check-deps.sh` — compares Dockerfile ARG pins against upstream registries; `--fix` bumps them and re-syncs README badges (`scripts/sync-badges.sh`).
- `scripts/omniroute-nvidia-scan.py` — token-free NVIDIA Build / OmniRoute qualifying-model scanner; reads OmniRoute's SQLite credential store and cross-checks the NVIDIA catalog. Suitable as a cron/CI gate.
- `docker/add-ninerouter-provider.sh` / `docker/add-tailscale-provider.sh` — shipped as `/usr/local/bin/add-ninerouter-provider` and `/usr/local/bin/add-tailscale-provider` (on PATH for every user): idempotent OpenAI-compatible provider registration in OmniRoute + `auto-fastest` combo wiring. See README "Built-in helpers".
- `docker/infinitary-ui.sh` / `docker/infinitary-headless.sh` — shipped as `/usr/local/bin/infinitary-ui` and `/usr/local/bin/infinitary-headless`: idempotent toggles between the Infinitary headless run and a window in the webtop desktop (run as `abc`, no container restart). See README "Built-in helpers".
- `scripts/sync-9router-models.sh` — host-side maintenance tool; syncs `docker/9router-models.json` from the live upstream free-model list. It is deliberately NOT in `docker/` (and never was meant to run in the container): every `*.sh` copied into `/custom-cont-init.d` executes at boot, and this script's repo-relative `docker/9router-models.json` path does not exist inside the image.
- `.github/dependabot.yml` — weekly Dockerfile + GitHub Actions update PRs.
