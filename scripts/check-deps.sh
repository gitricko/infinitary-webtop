#!/bin/bash
# Dependency version checker for infinitary-webtop.
# Compares versions pinned in docker/Dockerfile (single source of truth)
# against npm registry / GitHub tags / nodejs.org, plus mirror-pins (pnpm)
# against what the upstream app repo itself declares - see the pnpm block
# below: a mirror-pin mismatch is advisory and is NEVER auto-fixed.
#
# Usage: bash scripts/check-deps.sh [--fix]
#   (no flag)  report only
#   --fix      report, then rewrite the versioned ARG lines in docker/Dockerfile
#              and re-sync the version badges in README.md (scripts/sync-badges.sh)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DOCKERFILE="${REPO_DIR}/docker/Dockerfile"

# --- flag parsing ---
FIX=0
case "${1:-}" in
    --fix)      FIX=1 ;;
    --help|-h)  grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    "")         ;;
    *)          echo "unknown flag: $1 (try --fix or -h)"; exit 2 ;;
esac

# Collected as "ARGNAME<TAB>current<TAB>latest" rows during the report pass.
UPDATES_FILE="$(mktemp)"
trap 'rm -f "$UPDATES_FILE"' EXIT

# --- current versions: read from Dockerfile ARGs, never hardcode here ---
arg() { sed -n "s/^ARG ${1}=//p" "${DOCKERFILE}" | head -1 | tr -d '"'; }

NINEROUTER_VERSION="$(arg NINEROUTER_VERSION)"
OMNIROUTE_VERSION="$(arg OMNIROUTE_VERSION)"
NODE_VERSION="$(arg NODE_VERSION)"
CODE_SERVER_VERSION="$(arg CODE_SERVER_VERSION)"
INFINITARY_VERSION="$(arg INFINITARY_VERSION)"
INFINITARY_SHA="$(arg INFINITARY_SHA)"
PNPM_VERSION="$(arg PNPM_VERSION)"

# --- latest-version sources ---
npm_latest() {  # $1 = npm package name
    curl -s "https://registry.npmjs.org/$1/latest" \
        | python3 -c "import json,sys; print(json.load(sys.stdin).get('version','?'))" 2>/dev/null \
        || echo "?"
}

gh_latest() {  # $1 = owner/repo, $2 = optional tag glob (e.g. 'v0*')
              # -> newest stable tag by semver (rc/beta/alpha/dev/canary excluded, leading v stripped)
              # git ls-remote, not the API: no rate limit, no pagination (API caps at 30/100
              # tags per page and 403s at 60 req/hr per IP, which made every row UNAVAILABLE)
    local tags
    # pipefail: git failure makes the pipeline fail even though python exits 0,
    # so the old `| python ... || echo "?"` fired a SECOND `?` (two-line value
    # broke check()'s UNAVAILABLE test and made --fix write `ARG X=?`).
    tags="$(git ls-remote --tags "https://github.com/$1.git" 2>/dev/null)" || tags=""
    if [ -z "$tags" ]; then
        echo "?"
        return 0
    fi
    printf '%s\n' "$tags" \
        | python3 -c "
import sys,re,fnmatch
names = set()
for line in sys.stdin:
    parts = line.split()
    if len(parts) != 2 or not parts[1].startswith('refs/tags/'):
        continue
    name = parts[1][len('refs/tags/'):]
    if name.endswith('^{}'):
        continue
    names.add(name)
names = sorted(names)
pre = re.compile(r'(?i)(rc|beta|alpha|preview|pre[-.]|dev|nightly|canary|next)')
names = [n for n in names if not pre.search(n)]
names = [n for n in names if re.fullmatch(r'v?\d+(\.\d+)*', n)]  # drop non-semver tags (backup/*, etc.)
glob = sys.argv[1] if len(sys.argv) > 1 else ''
if glob:
    names = [n for n in names if fnmatch.fnmatch(n, glob)]
if not names:
    print('?'); sys.exit()
key = lambda v: [int(p) for p in re.findall(r'\d+', v)]
print(max(names, key=key).lstrip('v'))" "${2:-}" 2>/dev/null \
        || echo "?"
}

# reject anything that is not a plain dotted version before --fix writes it
safe_version() {  # $1 = candidate
    [[ "$1" =~ ^[0-9]+(\.[0-9]+)*$ ]]
}

node_latest() {  # $1 = current version -> newest in the same major line
    curl -s "https://nodejs.org/dist/index.json" \
        | python3 -c "
import json,sys
cur = sys.argv[1]
major = cur.split('.')[0]
d = json.load(sys.stdin)
vs = [x['version'].lstrip('v') for x in d if x['version'].startswith('v'+major+'.')]
print(max(vs, key=lambda v: [int(p) for p in v.split('.')]) if vs else '?')" "$1" 2>/dev/null \
        || echo "?"
}

check() {  # $1 = display name, $2 = ARG name, $3 = current, $4 = latest
    if [ "$4" = "?" ] || [ -z "$3" ]; then
        printf '  %-18s current=%s | latest=UNAVAILABLE\n' "$1" "$3"
    elif [ "$4" != "$3" ]; then
        printf '  %-18s current=%s | latest=%s [UPDATE AVAILABLE]\n' "$1" "$3" "$4"
        printf '%s\t%s\t%s\n' "$2" "$3" "$4" >> "$UPDATES_FILE"
    else
        printf '  %-18s current=%s | latest=%s [OK]\n' "$1" "$3" "$4"
    fi
}

echo "=== Infinitary Webtop Dependency Check ==="
echo "(current versions read from docker/Dockerfile ARGs)"
echo ""
echo "NPM packages:"
check "9router"         "NINEROUTER_VERSION"   "${NINEROUTER_VERSION}"   "$(npm_latest 9router)"
check "omniroute"       "OMNIROUTE_VERSION"    "${OMNIROUTE_VERSION}"    "$(npm_latest omniroute)"
echo ""
echo "GitHub-release binaries:"
check "node"            "NODE_VERSION"         "${NODE_VERSION}"         "$(node_latest "${NODE_VERSION}")"
check "code-server"     "CODE_SERVER_VERSION"  "${CODE_SERVER_VERSION}"  "$(gh_latest coder/code-server)"
# Infinitary app: newest stable GitHub release tag of infinitary-labs/infinitary-apps
# (the image builds it FROM SOURCE at this tag - docker/Dockerfile's
# infinitary-build stage; the pin is also a commit sha, INFINITARY_SHA).
INFINITARY_LATEST="$(gh_latest infinitary-labs/infinitary-apps)"
check "infinitary"      "INFINITARY_VERSION"   "${INFINITARY_VERSION}"   "${INFINITARY_LATEST}"

# Mirror-pin: pnpm. PNPM_VERSION is not a "use latest" dependency - it is a
# MIRROR of the packageManager field the Infinitary app repo declares at the
# pinned tag. Its correct state is "equals what upstream declares", so a
# mismatch means "the app moved", not "update me".
#
# !!! DELIBERATELY NOT on the check()/UPDATES_FILE path: --fix rewrites every
# UPDATES_FILE row's Dockerfile ARG, so wiring pnpm through check() would make
# `make check-deps-fix` blindly rewrite the pin to npm's latest pnpm - exactly
# the silent desync this block exists to prevent. The mismatch below is
# ADVISORY ONLY: a human decides the new value in the same PR that bumps
# INFINITARY_VERSION. Do not "helpfully" add PNPM_VERSION to $UPDATES_FILE.
app_pnpm_pin() {  # $1 = tag (without leading v) -> version declared in the app's package.json, or "?"
    # raw.githubusercontent.com, same reasoning as gh_latest using git ls-remote
    # instead of the API: unauthenticated, no rate limit. Equivalent of
    # `gh api repos/infinitary-labs/infinitary-apps/contents/package.json?ref=v$1`.
    local pkgmgr
    pkgmgr="$(curl -sf "https://raw.githubusercontent.com/infinitary-labs/infinitary-apps/v$1/package.json" 2>/dev/null)" || pkgmgr=""
    printf '%s' "$pkgmgr" | python3 -c "
import json, sys
try:
    v = json.load(sys.stdin).get('packageManager', '')
except Exception:
    v = ''
if not v.startswith('pnpm@'):
    print('?'); sys.exit()
v = v[len('pnpm@'):].split('+')[0]  # tolerate pnpm@11.1.2+sha512... forms
print(v if v else '?')" 2>/dev/null || echo "?"
}

PNPM_APP_PIN="$(app_pnpm_pin "${INFINITARY_VERSION}")"
if [ "$PNPM_APP_PIN" = "?" ]; then
    printf '  %-18s current=%s | app v%s packageManager=UNAVAILABLE\n' "pnpm" "${PNPM_VERSION}" "${INFINITARY_VERSION}"
elif [ "$PNPM_APP_PIN" != "${PNPM_VERSION}" ]; then
    printf '  %-18s current=%s | app v%s pins pnpm@%s [DESYNC - app moved; bump PNPM_VERSION with the Infinitary bump]\n' "pnpm" "${PNPM_VERSION}" "${INFINITARY_VERSION}" "${PNPM_APP_PIN}"
else
    printf '  %-18s %s (app v%s pins pnpm@%s) [OK]\n' "pnpm" "${PNPM_VERSION}" "${INFINITARY_VERSION}" "${PNPM_APP_PIN}"
fi

# The pinned commit must match what the tag actually points at: the Dockerfile
# build verifies this too and refuses an unpinned commit, so a drift here is
# caught before the build burns minutes on it.
if [ "$INFINITARY_LATEST" = "${INFINITARY_VERSION}" ] && [ -n "$INFINITARY_SHA" ]; then
    TAG_SHA="$(git ls-remote --tags https://github.com/infinitary-labs/infinitary-apps.git "refs/tags/v${INFINITARY_VERSION}" 2>/dev/null | awk '{print $1}' | head -1)"
    if [ -z "$TAG_SHA" ]; then
        printf '  %-18s tag v%s NOT FOUND upstream (INFINITARY_SHA=%s)\n' "infinitary-sha" "${INFINITARY_VERSION}" "${INFINITARY_SHA}"
    elif [ "$TAG_SHA" != "$INFINITARY_SHA" ]; then
        printf '  %-18s current=%s | tag v%s now points at %s [UPDATE AVAILABLE]\n' "infinitary-sha" "${INFINITARY_SHA}" "${INFINITARY_VERSION}" "${TAG_SHA}"
    else
        printf '  %-18s %s (tag v%s) [OK]\n' "infinitary-sha" "${INFINITARY_SHA}" "${INFINITARY_VERSION}"
    fi
fi

# The seed data is written against the PINNED tag's storage shapes, so a bump
# can invalidate it silently: the seeded ids must still satisfy
# isCustomApiProvider's regex (/^fm-custom-[a-f0-9]{16}$/, customApi.ts), the
# account store layout must still be <userData>/accounts/<provider>/<account>/,
# and the seeded limits must still satisfy assertCustomModelLimits
# (0 < output < context). These are cheap local checks - no build needed - and
# they fail loudly here rather than as a silently absent connection at boot.
SEED_DIR="${REPO_DIR}/docker/infinitary-seed"

# The seed script ships TWICE: scripts/ is the repo copy (`make seed-infinitary`,
# the README points at it) and docker/ is the copy the build context carries
# (the context is ./docker, so a COPY of ../scripts/** is outside it and fails
# the build). Two copies of one script drift; this catches it before a build
# ships a stale one.
REPO_SEED_SCRIPT="${SCRIPT_DIR}/seed-infinitary-settings.sh"
SHIPPED_SEED_SCRIPT="${REPO_DIR}/docker/seed-infinitary-settings.sh"
if [ -f "$REPO_SEED_SCRIPT" ] && [ -f "$SHIPPED_SEED_SCRIPT" ]; then
    if ! cmp -s "$REPO_SEED_SCRIPT" "$SHIPPED_SEED_SCRIPT"; then
        printf '  %-18s docker/seed-infinitary-settings.sh has drifted from scripts/ [FAIL]\n' "seed-script"
        printf '     (the build context is ./docker - re-copy: cp scripts/seed-infinitary-settings.sh docker/)\n'
        exit 1
    fi
    printf '  %-18s %s [OK]\n' "seed-script" "scripts/ and docker/ copies identical"

    # Every flag the Dockerfile and the boot script pass must EXIST in the
    # script's argument parser. CI run 50539998145 burned ~12 minutes on a
    # build that died at `unknown argument: --no-rows` - the Dockerfile said
    # --no-rows, the script defined --no-accounts. A typo'd flag is a hard
    # failure at build time, so check it here instead.
    SEED_FLAGS_OK=1
    for caller in "${REPO_DIR}/docker/Dockerfile" "${REPO_DIR}/docker/start-infinitary.sh"; do
        [ -f "$caller" ] || continue
        for flag in $(grep -oE 'seed-infinitary[a-z-]*[^|]*--[a-z-]+' "$caller" 2>/dev/null | grep -oE '\-\-[a-z-]+' | sort -u); do
            case "$flag" in
                --help) continue ;;
            esac
            if ! grep -qE "^\s*${flag}\)" "$SHIPPED_SEED_SCRIPT"; then
                printf '  %-18s %s passes %s, which the seed script does not define [FAIL]\n' "seed-flags" "$caller" "$flag"
                SEED_FLAGS_OK=0
            fi
        done
    done
    if [ "$SEED_FLAGS_OK" -eq 1 ]; then
        printf '  %-18s %s [OK]\n' "seed-flags" "every flag the callers pass is defined"
    else
        exit 1
    fi
fi

if [ -d "$SEED_DIR/accounts" ]; then
    SEED_PROVIDER_ID="fm-custom-0000000000000001"
    SEED_ACCOUNT_ID="acct_0000000000000001"
    SEED_AUTH="${SEED_DIR}/accounts/${SEED_PROVIDER_ID}/${SEED_ACCOUNT_ID}/custom-auth.json"
    SEED_BAD=0
    seed_fail() { printf '  %-18s %s [FAIL]\n' "seed" "$1"; SEED_BAD=1; }

    if [ ! -f "${SEED_DIR}/accounts/registry.json" ]; then
        seed_fail "accounts/registry.json missing"
    elif ! grep -q "$SEED_PROVIDER_ID" "${SEED_DIR}/accounts/registry.json" \
         || ! grep -q "$SEED_ACCOUNT_ID" "${SEED_DIR}/accounts/registry.json"; then
        seed_fail "registry.json does not name ${SEED_PROVIDER_ID} / ${SEED_ACCOUNT_ID}"
    fi
    if [ ! -f "$SEED_AUTH" ]; then
        seed_fail "${SEED_PROVIDER_ID}/${SEED_ACCOUNT_ID}/custom-auth.json missing"
    else
        # The provider id must match isCustomApiProvider's own regex: anything
        # else is never attached as a custom connection, and the connection
        # vanishes without an error.
        if ! printf '%s' "$SEED_PROVIDER_ID" | grep -qE '^fm-custom-[a-f0-9]{16}$'; then
            seed_fail "provider id does not match isCustomApiProvider (/^fm-custom-[a-f0-9]{16}$/)"
        fi
        # The seeded limits must survive assertCustomModelLimits, or every
        # check of the connection throws "limits".
        SEED_LIMITS="$(python3 - "$SEED_AUTH" <<'PY' 2>/dev/null
import json, sys
try:
    data = json.load(open(sys.argv[1]))
    model = data["input"]["models"][0]
    print(model["context"], model["output"])
except Exception:
    pass
PY
)"
        if [ -z "$SEED_LIMITS" ]; then
            seed_fail "custom-auth.json has no readable first model"
        else
            read -r SEED_CONTEXT SEED_OUTPUT <<< "$SEED_LIMITS"
            if ! python3 -c "import sys; c, o = int(sys.argv[1]), int(sys.argv[2]); sys.exit(0 if c > 0 and o > 0 and o < c else 1)" "$SEED_CONTEXT" "$SEED_OUTPUT" 2>/dev/null; then
                seed_fail "limits do not satisfy assertCustomModelLimits (context=${SEED_CONTEXT}, output=${SEED_OUTPUT}; need 0 < output < context)"
            else
                printf '  %-18s context=%s output=%s, ids match isCustomApiProvider [OK]\n' "seed" "$SEED_CONTEXT" "$SEED_OUTPUT"
            fi
        fi
    fi
    if [ ! -f "${SEED_DIR}/managed-policy.json" ]; then
        seed_fail "managed-policy.json missing (Diagnostics would be on)"
    elif ! grep -q '"disableDiagnostics"[[:space:]]*:[[:space:]]*true' "${SEED_DIR}/managed-policy.json"; then
        seed_fail "managed-policy.json does not set disableDiagnostics: true"
    fi
    # Non-zero exit on a stale seed: this runs as the pre-push gate too, and a
    # silent [FAIL] line is exactly the failure mode the seed data has (a
    # connection that never attaches, with no error anywhere).
    if [ "$SEED_BAD" -ne 0 ]; then
        echo "  !! the seed data is stale for this tag - fix it before bumping INFINITARY_VERSION" >&2
        exit 1
    fi
else
    printf '  %-18s %s not found [WARN]\n' "seed" "$SEED_DIR/accounts"
fi

# --- --fix: rewrite versioned ARG lines in place ---
if [ "$FIX" -ne 1 ]; then
    exit 0
fi

if [ ! -s "$UPDATES_FILE" ]; then
    echo ""
    echo "Nothing to update — all versions current."
fi

# --fix also keeps the source-build pin's commit sha honest: when the version
# below moved, INFINITARY_SHA must be rewritten to the sha the (new) tag
# points at, or the Dockerfile build stage refuses the mismatch.
# The sha must be resolved for the NEW version (from the updates table) -
# resolving it for the current $INFINITARY_VERSION here rewrites the OLD
# tag's sha and leaves version/sha split.
if [ -n "$INFINITARY_SHA" ] && grep -q "^INFINITARY_VERSION	" "$UPDATES_FILE"; then
    NEW_INF_VERSION="$(awk -F'	' '$1=="INFINITARY_VERSION" {print $3}' "$UPDATES_FILE" | head -1)"
    NEW_TAG_SHA="$(git ls-remote --tags https://github.com/infinitary-labs/infinitary-apps.git "refs/tags/v${NEW_INF_VERSION}" 2>/dev/null | awk '{print $1}' | head -1)"
    if [[ "$NEW_TAG_SHA" =~ ^[0-9a-f]{40,64}$ ]]; then
        python3 - "$DOCKERFILE" "$NEW_TAG_SHA" <<'PY'
import re, sys
path, sha = sys.argv[1], sys.argv[2]
src = open(path).read()
new, n = re.subn(r"^(ARG INFINITARY_SHA=)[^\n\r]*", r"\g<1>" + sha, src, count=1, flags=re.M)
if n != 1:
    print("!! could not update ARG INFINITARY_SHA", file=sys.stderr)
    sys.exit(1)
open(path, "w").write(new)
PY
        echo "  INFINITARY_SHA: ${INFINITARY_SHA} -> ${NEW_TAG_SHA} (tag v${NEW_INF_VERSION})"
    else
        echo "  !! warning: could not resolve the sha of tag v${NEW_INF_VERSION} - INFINITARY_SHA left as is (the Docker build will refuse a mismatch)"
    fi
fi

if [ -s "$UPDATES_FILE" ]; then
    echo ""
    echo "=== Applying updates to docker/Dockerfile ==="
    while IFS=$'\t' read -r name current latest; do
        if ! safe_version "$latest"; then
            echo "  SKIP ${name}: unsafe latest value '${latest}' (lookup failed?)"
            continue
        fi
        # Replace only the first (defining, versioned) occurrence of this ARG.
        python3 - "$DOCKERFILE" "$name" "$latest" <<'PY'
import re, sys
path, name, version = sys.argv[1], sys.argv[2], sys.argv[3]
src = open(path).read()
new, n = re.subn(r"^(ARG %s=)[^\n\r]*" % name, r"\g<1>" + version, src, count=1, flags=re.M)
if n != 1:
    print(f"!! could not update ARG {name}", file=sys.stderr)
    sys.exit(1)
open(path, "w").write(new)
PY
        echo "  ${name}: ${current} -> ${latest}"
    done < "$UPDATES_FILE"

    echo ""
fi

echo "docker/Dockerfile: review with: git diff docker/Dockerfile"

# --- --fix also keeps README version badges in sync with the Dockerfile ---
SYNC_BADGES="${SCRIPT_DIR}/sync-badges.sh"
echo ""
if [ -f "$SYNC_BADGES" ]; then
    bash "$SYNC_BADGES"
else
    echo "!! warning: scripts/sync-badges.sh not found — README badges were NOT updated"
fi
