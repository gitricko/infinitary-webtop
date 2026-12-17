---
name: dependency-version-check
description: Check all Dockerfile ARG-pinned dependency versions against their upstream sources before push/merge.
version: 0.1.0
author: gitricko
license: MIT
platforms: [linux]
---

# Dependency Version Check Skill

Runs `scripts/check-deps.sh` — compares every dependency version pinned in
`docker/Dockerfile` (the single source of truth) against its upstream registry.

**No hardcoded versions in the script** — it reads Dockerfile ARGs at runtime,
so the Dockerfile is always the authoritative place to bump versions.

## When to Use

- **Before every push / PR merge** that touches `docker/Dockerfile`
- When CI build fails on a version-specific error
- Periodically to check for upstream releases
- After editing any `ARG *_VERSION` line

## How to Run

```bash
make check-deps        # report only
make check-deps-fix    # report, bump the Dockerfile ARGs, re-sync README badges
```

Expected output format:

```
=== Infinitary Webtop Dependency Check ===
(current versions read from docker/Dockerfile ARGs)

NPM packages:
  9router              current=0.6.3 | latest=0.6.3 [OK]
  omniroute            current=3.8.55 | latest=3.8.55 [OK]

GitHub-release binaries:
  node                 current=26.15.0 | latest=26.15.0 [OK]
  code-server          current=4.150.0 | latest=4.150.0 [OK]
```

Status markers:
- `[OK]` — current == latest
- `[UPDATE AVAILABLE]` — a newer stable release exists → bump the Dockerfile ARG (or run `make check-deps-fix`)
- `UNAVAILABLE` — upstream source query failed (no tags, rate limit, or different repo layout)

## What It Checks

| Check | Source | Function |
|-------|--------|----------|
| 9router, omniroute | npm registry | `npm_latest` |
| code-server | GitHub tags (git ls-remote) | `gh_latest` |
| node | nodejs.org dist index (same major line) | `node_latest` |

## Pre-release Filtering

`gh_latest` filters out pre-release tags: `rc`, `beta`, `alpha`, `preview`,
`pre-`, `dev`, `nightly`, `canary`, `next` (case-insensitive, anywhere in tag
name). Leading `v` is stripped. This prevents false "update available" on
tags like `v0.40.0-rc0`.

`node_latest` compares only plain `x.y.z` versions in the same major line.

## Adding a New Dependency Check

1. Add the `ARG` to `docker/Dockerfile`
2. Add a version variable at the top of `scripts/check-deps.sh`:
   ```bash
   NEWPKG_VERSION="$(arg NEWPKG_VERSION)"
   ```
3. Add a `check` call in the appropriate section:
   ```bash
   check "newpkg" "NEWPKG_VERSION" "${NEWPKG_VERSION}" "$(npm_latest newpkg)"
   # or for GitHub-release binaries:
   check "newpkg" "NEWPKG_VERSION" "${NEWPKG_VERSION}" "$(gh_latest owner/repo)"
   ```
4. If the package should show as a README badge, add it to the `BADGES` table
   in `scripts/sync-badges.sh` and re-run `bash scripts/sync-badges.sh`.

## Related

- `scripts/check-deps.sh` — the implementation
- `scripts/sync-badges.sh` — README version badges from Dockerfile ARGs
- `.github/workflows/docker-publish.yml` — uses Dockerfile ARGs at build time
- `.agents/skills/dependency-version-check` — this skill
