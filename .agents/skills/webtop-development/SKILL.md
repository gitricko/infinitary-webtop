---
name: webtop-development
description: Load before any change to this repo (start scripts, Dockerfile, CI, seed data, docs) or before opening/validating a PR for infinitary-webtop.
version: 0.1.0
author: gitricko
license: MIT
platforms: [linux]
---

# Developing in infinitary-webtop

The working standard for any agent touching this repo.
Each claim below carries its evidence (CI run id or file path); the docs here point into the owners, they never restate them.

## The non-negotiables

- Work in an isolated worktree on a branch; never the primary checkout, and never commit on the default branch.
- Validation is CI-only: the image is a ~70-minute source build (Electron + `pnpm build`), so never `make docker-build` locally to "quickly" test - push the branch and read the workflow.
  Exception: tiny throwaway probes in `dts` (see the `docker-test-shell` skill) when you only need a shell, not the image.
- For changes the `build-test` job cannot fully prove - the Dockerfile, build stages,
  arch-specific steps, anything multi-arch - prove them on a **branch + `:test` adhoc build**
  BEFORE opening the merge-ready PR: push the branch, then
  `workflow_dispatch` the publish workflow with `manual_push=yes`. That dispatch builds
  BOTH arch legs and pushes a `:test`-tagged multi-arch manifest to GHCR without touching
  `:latest` (the `push-to-ghcr` job's `IMAGE_TAG` branch), then check in the `:test` run
  that both legs built and the manifest carries `linux/amd64` + `linux/arm64`
  (`docker buildx imagetools inspect`, or the registry index). The arm64 updater fix
  (PR #13, run 50289425694) and the QEMU-SIGILL retry (this PR) both validated this way;
  let the PR's own CI confirm afterwards.
- Never weaken the CI boot gates (boot-path audit, wall-time budgets, seed/rows assertions).
  They exist because of real incidents - the README's [CI boot validation (post-mortem)](../../../README.md#-ci-boot-validation-post-mortem) owns the story; deleting a gate re-opens the failure class it was written for.
- Infinitary runs only on a PROVEN router: the supervisor proves OmniRoute (`/healthz` 200 AND a real `auto-fastest` completion, via `/usr/local/bin/omniroute-gate`) BEFORE the app's first open and stops terminally - the rc=65 discipline, loud diagnosis, no crash loop, no data touched - when the proof cannot pass. Never restore the old "app runs regardless" behavior and never weaken the positive (proof line precedes launch) or negative (broken router -> refusal, no app, no re-proof) CI gates; the manual recovery is `start-infinitary` (docker/start-infinitary-manual.sh), which shares the gate's code.
- PRs are direct and non-draft; merging needs the human's word - delete the branch only after a merge.
- Docs/skills-only commits do not trigger the image build (the workflow's `paths:` filter, top comment of `.github/workflows/docker-publish.yml`); that is deliberate - do not widen the filter to make a docs PR "show CI".

## The boot model

The lsio base runs every `*.sh` in `/custom-cont-init.d` at boot in filename-alphabetical order (`docs/architecture.md` "Boot Sequence" owns the map).
- Only `start-*.sh` + `common.sh` + `*.json` may be COPYed into that directory; anything else there executes at boot.
  The Dockerfile copies exactly that set; the `ci-lint-check` skill's boot-path invariant check guards it locally.
  The self-check incident (a stray `self-check.sh` ran first and blocked every service ~11 min, CI run 50098951417) is the canonical example - README's post-mortem owns the story.
- The `start-*.sh` GLOB in the Dockerfile also matches any helper named `start-*.sh` in the build context: `start-infinitary-manual.sh` is the manual recovery helper (`/usr/local/bin/start-infinitary`), NOT a boot script - the Dockerfile moves it out of `/custom-cont-init.d` in a `RUN mv` right after the COPY (the CI run 50824661481 boot log shows the lsio init noticing it: "is not an executable file"; a non-executable stray there is a boot-path-invariant violation even when the init skips it). Name new helpers WITHOUT the `start-` prefix, or keep the mv.
- Each `start-*.sh` must background its service (`nohup ... &` or a flock-guarded supervisor loop) and keep its foreground instant - chowns, file copies, launches only; every wait belongs in a backgrounded subshell.
  hermes-webtop is the reference pattern (services there are nohup'd/supervisor-looped with only short bounded verification in the foreground).
- Filename order can put a script ahead of the very service it wants: `start-infinitary.sh` (i) always runs before `start-omniroute.sh` (o), so a foreground wait for OmniRoute's `/healthz` could never succeed on a cold boot - it burned its full 180 s bound on every fresh container while sshd/tailscale stood behind it (the init-order audit, commit `cfd4961`, is the worked example with the real stall numbers per script).
- `[ls.io-init] done.` in the container log is the completion marker; a missing marker means the init never finished.
- The router gate lives in the BACKGROUND half of `start-infinitary.sh`: before the app's first open, `omniroute-gate proof` (shared with the `start-infinitary` helper at `/usr/local/bin`) requires `/healthz` 200 AND a real completion through the `auto-fastest` combo - "up" means PROVEN, not listening; per-model 429s inside the combo's fallback are absorbed, but a 429 from the combo as a whole (every upstream cooled) is a FAILURE - the gate retries inside its bound and a bound that expires on a 429 wall stops the app. On proof the `/tmp/infinitary-omni-route-up` marker means PROVEN; on bound expiry (`INF_OMNI_GATE_ATTEMPTS`, default 1500s - every free upstream behind the combo can be 429-cooled for 20+ minutes on a fresh container; CI's verdict poll is bounded at 1900s so the gate must land its verdict inside that) the supervisor stops TERMINALLY (rc=65 discipline: loud diagnosis + helper pointer, never a crash loop, never touched app data). Recovery after signing a provider into OmniRoute: run `start-infinitary` - no container restart needed.
- A process probe inside `docker exec sh -c '<pgrep -f pattern>'` SELF-MATCHES: the wrapper's own argv contains the pattern, so `pgrep -f` (and even the `[b]racket-class` trick, when the bracketed literal itself sits in the wrapper's argv) matches its own shell - CI runs 50850994752 AND 50860099237 failed "app process is running" this way on correctly-refused boots. The reliable shape: scan `/proc/[0-9]*/cmdline`, skip any process whose full cmdline carries a unique marker present only in the probe's own argv, then require two standalone NUL-split arguments (`*/electron` AND `--no-sandbox`) - a real electron process matches, no wrapper layer can.

## The validation ladder

What CI already asserts (all in the boot-log audit inside the "Test Docker image" step of `.github/workflows/docker-publish.yml`):
- every `[custom-init]` script exited 0; `self-check` never appears in the init sequence; `[ls.io-init] done.` printed;
- a per-script wall-time budget from the `[init-clock]` epoch stamps (codeserver 10 s, infinitary 30 s, ninerouter/ohmyzsh/omniroute/tailscale 15 s, sshd 120 s) plus a 240 s aggregate - a script with no stamps fails too, because unmeasured is unbounded;
- the seed ran at boot and its account store is present, owned by abc, with the app's store modes (0700 folders, 0600 auth);
- the `firstmate-model` settings row actually landed in `firstmate.db` (read back through the app's own better-sqlite3);
- no saved-data refusal ("cannot open your saved work") and no rc=65 start refusal;
- the option-B proof: the launch line is the source-build path, the sandbox-off notice is absent, the run pid is alive (no crash loop);
- the router-gate proof: the `OmniRoute PROVEN:` line (healthz + real completion) in `/tmp/infinitary-gate.log` (the GATE's own log — the gate must create/touch its log target first; `[ -w ]` is false for a not-yet-existing file and sent every line to /dev/null on rounds 2-3), its timestamp precedes the app's launch line in `/tmp/infinitary.log`, the PROVEN marker exists, and `start-infinitary`/`omniroute-gate` are on abc's PATH; the NEGATIVE leg is a separate CI job (`router-gate-negative`) that boots with OmniRoute's binary replaced by an inert `/bin/true` and a 45s gate bound (heartbeat 10s — the heartbeat MUST fire inside the bound or the refusal carries no diagnosis): it must show the loud refusal + diagnosis + helper pointer, no app process, and no re-proof (crash loop). Env knobs that must cross `runuser -l abc` need the `INF_`-prefixed name whitelisted with `-w` (round 3: `OMNI_GATE_HEARTBEAT` alone never reached the supervisor).

What a human/firstmate checks after a run (CI green is necessary, not sufficient):
- download the `boot-logs-<run_id>` artifact (uploaded `if: always()`, 7-day retention) and read `container-boot.log`: every init script exited 0, no `Traceback`/`FileNotFound`, `[ls.io-init] done.` present, wall-time lines OK;
- skim `infinitary.log` / `infinitary-supervisor.log` for warnings that are not environmental (an upstream 429 is; an EACCES is not);
- for image-affecting changes, eyeball the app itself once it boots (desktop on :3000, the app's process/run marker) - the checks end-state probes cannot express are the ones humans still owe.

Before every push: run the `ci-lint-check` skill (shell syntax, JSON, badges, workflow YAML, boot-path invariant) and, for Dockerfile version changes, the `dependency-version-check` skill.

## Known pitfalls, with their scars

- `/config` is a named volume: build-time writes under it are shadowed by the empty volume on first run, and the build-stage user (uid 911) would own the folder while abc is uid 1000 (CI run 50542155885, EACCES crash loop).
  Anything the app writes must be seeded on FIRST BOOT and `chown abc:abc`.
- Never pre-create the app's DB schema: the compatibility guard refuses a database with tables but no `schema_migrations`, and the app exits rc=65 on every launch (CI run 50544720664).
  Seed the account-store files directly; let the app create and migrate the DB on its own first open; apply settings rows only while the app runs (a healthy app never exits, so a post-exit pass never fires - see the row-applier in `docker/start-infinitary.sh`).
- rc=65 (RUN_REFUSED_EXIT) is terminal: the supervisor must stop, not crash-loop (commit `2f6cbca`).
- better-sqlite3 ships compiled for Electron's ABI: DB access must go through the app's own bundled addon (`/opt/infinitary/node_modules/better-sqlite3`), never the image's system node (see `scripts/seed-infinitary-settings.sh`).
- Provider rate limits (lscr.io pulls, upstream 429s on 9Router/OmniRoute calls) are environmental: degrade to loud warnings, never fail boot - CI fails the job only on critical self-check failures.
- `runuser` is root-only and not on abc's PATH: never call it from inside a shell that was itself opened with `runuser -l abc` (commit `f5bb193`, CI run 50551442618).
- For anything the image itself does not cover (host tooling, an install script, an upstream CLI), reproduce in a throwaway container first - the `docker-test-shell` skill owns that pattern; a host-passing test proves nothing about the image.
- In-container `docker exec` reads of `/tmp/infinitary.log` proved flaky across runs, so all option-B content assertions run on the runner against one pulled snapshot - do not add in-container content greps (workflow comment at the "Option-B evidence" step, CI runs 50431674400..50438704962).
- Multi-arch: the arm64 leg needs a QEMU emulation self-check before building (a broken emulated userland silently built amd64 - CI run 50263182505; guard at the top of the `push-to-ghcr` job).
- The version pins live only in `docker/Dockerfile` ARGs; bump through `make check-deps-fix` (rewrites `INFINITARY_SHA` to the tag's commit and re-syncs README badges), never by hand-editing one side.

## What "done" means done

1. Branch pushed to the forge; PR open and NOT a draft; no merge without the captain's word.
2. CI green - including the boot gates - when the change touches anything the build consumes (`docker/**`, the workflow, compose files, Makefile); docs-only PRs record why no build is expected (paths filter).
3. The `boot-logs-<run_id>` artifact read and validated by a human/firstmate, not just a green checkmark.
4. The branch is deleted only after the merge lands.