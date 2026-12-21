#!/usr/bin/env bash
# seed-infinitary-data.sh - seed Infinitary's data (connection store +
# settings rows) by hand, once OmniRoute has been fixed - NO container
# restart needed. The boot gate (start-infinitary.sh) seeds only on a PROVEN
# router (healthz + a real auto-fastest completion); when it is not proven in
# time the app still starts, unseeded. Sign a provider into OmniRoute
# (http://localhost:20128), then run this to seed.
#
# Usage:
#   seed-infinitary-data          # prove the router, then seed (idempotent)
#   seed-infinitary-data --help
#
# Safe to run repeatedly: the store install never overwrites, the rows keep
# existing values (no --force), and the row pass runs under the live app
# exactly like the boot row-applier does.
#
# Exit codes: 0 seeded, 1 router not proven / router down.

set -euo pipefail

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
fi

DATA_DIR="${HOME}/.config/infinitary"

# The helper may run as root (docker exec, CI); the seed writes into abc's
# data folder and must stay abc-owned (the uid-911/abc EACCES class, CI run
# 50542155885). Root therefore re-execs as abc - with abc's HOME, which IS
# /config in this image, so DATA_DIR and the seed's default agree.
if [ "$(id -u)" = 0 ] && id abc >/dev/null 2>&1; then
  exec runuser -l abc -c "$0 $*"
fi

# Router down right now: nothing to prove against.
if ! curl -s --max-time 3 -o /dev/null http://localhost:20128/healthz 2>/dev/null; then
  echo "seed-infinitary-data: OmniRoute is not up - start/fix it first (http://localhost:20128), then re-run this." >&2
  exit 1
fi

# ONE attempt at the shared proof (no deadline: report the concrete answer).
source /usr/local/bin/infinitary-seed-gate
if ! omniroute_proof; then
  echo "seed-infinitary-data: router not proven (see the line above) - fix OmniRoute (e.g. sign a provider in; a 429 means the free-tier limit) then re-run." >&2
  exit 1
fi

# Proven: run both seed halves (both idempotent; the row pass needs the
# app's migrated schema and exits 3 until it exists - not an error here).
runuser -l abc -c "HOME=/config /usr/local/bin/seed-infinitary --data-dir $DATA_DIR --no-accounts"
if runuser -l abc -c "HOME=/config /usr/local/bin/seed-infinitary --data-dir $DATA_DIR --only-rows --allow-running"; then
  echo "seed-infinitary-data: done - store + settings rows seeded."
else
  echo "seed-infinitary-data: store installed; the settings rows will land once the app's schema exists (re-run after the app's first open, or at the next boot)."
fi
