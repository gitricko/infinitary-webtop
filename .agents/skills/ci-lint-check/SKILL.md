---
name: ci-lint-check
description: Run pre-push lint validation locally (shell syntax, JSON, README badges, workflow YAML, boot-path invariant) before pushing to avoid GitHub Actions failures.
version: 0.1.0
author: gitricko
license: MIT
platforms: [linux]
---

# CI Lint Check Skill

Run the repo's lint validation locally before committing or pushing. This
mirrors the checks the `build-test` job in
`.github/workflows/docker-publish.yml` enforces (minus the Docker build,
which needs the CI runner), and catches shell/JSON/YAML issues that would
fail CI.

## When to Use

- **Before every push** that touches `docker/**`, `scripts/**`, `.github/**`,
  `Makefile`, or `docker-compose*.yml`
- **Before creating a PR** to ensure CI passes
- When CI fails and you need to debug locally

## Prerequisites

- `python3` (JSON/YAML checks)
- `bash` (shell syntax checks)
- optionally `shellcheck` and `markdownlint-cli`

## How to Run

```bash
bash .agents/skills/ci-lint-check/scripts/ci_lint_check.sh
```

## What It Validates

| Check | Files | Why |
|-------|-------|-----|
| Shell syntax (`bash -n`) | `docker/*.sh`, `scripts/*.sh`, `.agents/skills/**/scripts/*.sh` | boot scripts and tooling must parse |
| JSON validity | `docker/*.json` | 9router-models.json is consumed by start-ninerouter.sh at boot |
| README badges in sync | `README.md` vs `docker/Dockerfile` | `scripts/sync-badges.sh --check` |
| GitHub Actions YAML | `.github/workflows/*.yml` | a YAML error fails the whole workflow |
| Boot-path invariant | `docker/Dockerfile` | only `start-*.sh`/`common.sh`/`*.json` may be COPYed into `/custom-cont-init.d` — anything else executes at boot (see README "CI boot validation (post-mortem)") |

## Procedure

1. Run the script; fix anything it flags.
2. Re-run until clean.
3. Push and watch CI: `gh-axi run list` / the Actions tab.

## Related

- `references/dev-prod-parity.md` — the local-script-IS-the-lint-check pattern
- `.github/workflows/docker-publish.yml` — the CI job this pre-emptively mirrors
