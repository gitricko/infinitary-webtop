#!/usr/bin/env bash
# ci_lint_check.sh — Run repo lint validation locally before pushing.
# Retargeted for infinitary-webtop from the .minions/hermes variant: this repo
# has no wiki/skills/mnemon trees — the checks below mirror what
# .github/workflows/docker-publish.yml actually exercises:
#   shell syntax for every boot/tooling script, JSON validity for the
#   docker/*.json consumed at boot, README badge sync, and workflow YAML.

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}" )" && pwd)"
# This script lives at .agents/skills/ci-lint-check/scripts/ → repo root is 4 up
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../../../.." && pwd)"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo "=== CI Lint Check ==="
echo "Repo: $REPO_ROOT"
echo ""

cd "$REPO_ROOT"

FAIL=0

# 1. Shell script syntax (boot scripts + tooling)
echo -e "${YELLOW}[1/5] Shell scripts syntax (bash -n)...${NC}"
for script in docker/*.sh scripts/*.sh .agents/skills/*/scripts/*.sh; do
  [ -f "$script" ] || continue
  if bash -n "$script" 2>&1; then
    echo -e "  ${GREEN}✅ $(basename "$script")${NC}"
  else
    echo -e "  ${RED}❌ $(basename "$script"): syntax error${NC}"
    FAIL=1
  fi
done
[ "$FAIL" -eq 0 ] || { echo -e "${RED}Shell syntax checks failed${NC}"; exit 1; }
echo ""

# 2. JSON validity (docker/*.json are consumed at boot)
echo -e "${YELLOW}[2/5] JSON validity...${NC}"
for json in docker/*.json; do
  [ -f "$json" ] || continue
  if python3 -m json.tool "$json" > /dev/null 2>&1; then
    echo -e "  ${GREEN}✅ $(basename "$json")${NC}"
  else
    echo -e "  ${RED}❌ $(basename "$json"): invalid JSON${NC}"
    FAIL=1
  fi
done
[ "$FAIL" -eq 0 ] || { echo -e "${RED}JSON checks failed${NC}"; exit 1; }
echo ""

# 3. README version badges in sync with Dockerfile ARGs
echo -e "${YELLOW}[3/5] README badges in sync (scripts/sync-badges.sh --check)...${NC}"
if bash scripts/sync-badges.sh --check; then
  echo -e "  ${GREEN}✅ badges in sync${NC}"
else
  echo -e "  ${RED}❌ badge drift — run: bash scripts/sync-badges.sh${NC}"
  FAIL=1
fi
echo ""

# 4. GitHub Actions workflow YAML
echo -e "${YELLOW}[4/5] Workflow YAML validity...${NC}"
for wf in .github/workflows/*.yml .github/workflows/*.yaml; do
  [ -f "$wf" ] || continue
  if python3 -c "import yaml, sys; yaml.safe_load(open(sys.argv[1]))" "$wf" 2>/dev/null; then
    echo -e "  ${GREEN}✅ $(basename "$wf")${NC}"
  else
    echo -e "  ${RED}❌ $(basename "$wf"): invalid YAML (or PyYAML missing)${NC}"
    FAIL=1
  fi
done
[ "$FAIL" -eq 0 ] || { echo -e "${RED}YAML checks failed${NC}"; exit 1; }
echo ""

# 5. Boot-path invariant: only start-*.sh (+ common.sh) may be copied into
# /custom-cont-init.d. Every *.sh landing in that dir EXECUTES at boot in
# filename-alphabetical order; a helper/diagnostic there blocks or crashes the
# boot (the 2026-12-17 incident: self-check.sh polled ports for 600s before any
# service started, sync-9router-models.sh crashed on a repo-relative path).
echo -e "${YELLOW}[5/5] Boot-path invariant (docker/Dockerfile init-dir contents)...${NC}"
DOCKERFILE=docker/Dockerfile
INIT_COPY_LINES=$(grep -E '^COPY .* /custom-cont-init\.d/?$|^COPY .* /custom-cont-init\.d$' "$DOCKERFILE" || true)
BAD_INIT_COPIES=$(echo "$INIT_COPY_LINES" | grep -vE 'start-\*\.sh|common\.sh|\*\.json' || true)
if [ -n "$BAD_INIT_COPIES" ]; then
  echo -e "  ${RED}❌ COPY into /custom-cont-init.d matches non-boot scripts:${NC}"
  echo "$BAD_INIT_COPIES" | sed 's/^/     /'
  echo "     Only start-*.sh, common.sh and *.json belong in the init dir."
  echo "     See README 'CI boot validation (post-mortem)'."
  FAIL=1
else
  echo -e "  ${GREEN}✅ init dir receives only start-*.sh, common.sh, *.json${NC}"
fi
# self-check must ship outside the init dir, as /usr/local/bin/self-check.
if grep -q 'self-check\.sh /usr/local/bin/self-check' "$DOCKERFILE"; then
  echo -e "  ${GREEN}✅ self-check ships as /usr/local/bin/self-check${NC}"
else
  echo -e "  ${RED}❌ docker/Dockerfile no longer installs self-check.sh as /usr/local/bin/self-check${NC}"
  FAIL=1
fi
[ "$FAIL" -eq 0 ] || { echo -e "${RED}Boot-path invariant checks failed${NC}"; exit 1; }
echo ""

echo -e "${GREEN}=== ALL CHECKS PASSED ===${NC}"
