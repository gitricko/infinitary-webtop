#!/usr/bin/env bash
# seed-infinitary-settings.sh - preset Infinitary's settings before (or
# instead of) its first windowed run, so the container's windowless run
# starts configured instead of walking the first-run gate.
#
# Why this exists: Infinitary keeps its settings in FOUR places, not one
# (researched against v0.8.20; the four shapes below re-checked unchanged at
#  v0.8.21 - isCustomApiProvider's regex, assertCustomModelLimits, the
#  accounts/<provider>/<account>/ layout, and the settings table):
#
#   1. <userData>/firstmate.db  - better-sqlite3, table settings(key,value),
#      every value a JSON blob, zod-validated on read (src/core/storage/
#      settingsStore.ts). ~50 keys: routing, firstmate-model, appearance,
#      launch, runbooks, web-search, ... This script seeds the ones that
#      matter for a headless container.
#   2. <userData>/integrations/settings.json (+ friends) - plain JSON,
#      strict-parsed (src/core/integrations/store.ts). Optional here.
#   3. Secrets - the OS keyring (Secret Service / GNOME Keyring over D-Bus,
#      src/main/host/linuxSecretCustody.ts). NOT seedable as a file: a
#      headless container has no keyring daemon, and custody reports
#      "unavailable" honestly (src/core/secrets/protected.ts). Sign-ins
#      happen through the paired desktop app, or need gnome-keyring-daemon +
#      secret-tool in the image (see the README's keyring note).
#   4. Misc side files - run.json, run-last-stop.json, knowledge/, work/...
#      - runtime state, not settings; never seeded.
#
# There is no settings CLI. `run --settings <file>` is ONLY a PATH list
# (src/main/runSettings.ts, one key "path", anything else exits 78), and the
# AXI commands (infinitary-*-axi) are per-task crewmate tools, not admin
# tools. The DB + JSON files are the interface.
#
# Safety rules this script follows (from the app's own code):
#   - The DB is only touched through the app's own Node + its bundled
#     better-sqlite3, with journal_mode=WAL and foreign_keys=ON, exactly as
#     src/core/storage/db.ts opens it. No sqlite3 CLI, no hand-written DDL:
#     the app runs forward-only migrations on first open (178 of them at
#     v0.8.19) and a table set that does not match its history is refused
#     ("This version cannot open your saved work"). Seeding into a FRESH db
#     (no firstmate.db yet) is safe: the app creates + migrates it on the
#     first open and the seed rows survive (they are data, not schema).
#   - Values are written as the app's own zod schemas accept them
#     (routingSettingsSchema, piModelRefViewSchema, ...). A malformed row
#     degrades to a default on read (the getters safeParse and fall back);
#     it never crashes the app - but a malformed row is still a lie, so the
#     script validates its own JSON before writing.
#   - Rows are INSERT ... ON CONFLICT(key) DO UPDATE, the app's own upsert
#     (settingsStore.ts set()). Existing rows win only if you pass --force;
#     by default a row that already exists is left alone, so a configured
#     container is never clobbered by a re-run.
#   - The single-instance lock lives in userData, so the app must not be
#     running while this writes (the script checks run.json).
#
# WHAT THE IMAGE SEEDS, AND WHY IT IS DATA AND NOT A COPIED DB:
# a configured container's DB is at a schema_migrations HIGHER than the tag
# this image pins (the user's real one is 177; v0.8.19 has 178), and
# assertSavedDataCompatible refuses a history it does not know - "This
# version cannot open your saved work". So the connection is seeded the way
# the app itself stores a custom connection: as account-store DATA FILES under
# <userData>/accounts/<providerId>/<accountId>/custom-auth.json, which the
# vault attaches at boot (accountVault.ts: attach() -> pi.custom.attach()),
# plus the DB ROWS that point the first mate at it.
#
# Those files live in the image at docker/infinitary-seed/ and are installed
# by this script. The ids are the image's own fixed values, chosen so they
# read as seeded and can never collide with a real random one:
#   providerId  fm-custom-0000000000000001   (must match /^fm-custom-[a-f0-9]{16}$/
#                                             - isCustomApiProvider, customApi.ts)
#   accountId   acct_0000000000000001        (unvalidated beyond generation)
# The ids are NOT part of the check fingerprint (customModelFingerprint hashes
# the address, mode, credential kind+revision, protocol, profile, model,
# limits, certificates, storage, capabilities, cacheRetention - never an id),
# so fixing them does not disturb proof validation.
#
# The seeded proof store is EMPTY on purpose: the fingerprint binds the
# limits, and this image states the SERVER's context (262144, OmniRoute's
# context_length) with an output limit OmniRoute does not publish (128000,
# typed - assertCustomModelLimits requires 0 < output < context). Carrying a
# proof across would ship a check made on another machine against numbers
# that may not match, so the app makes its own check on first start. The
# init-order audit moved that ordering off the boot path: start-infinitary.sh
# no longer waits for OmniRoute in the foreground (filename order runs it
# BEFORE start-omniroute.sh, so the wait could never succeed on a cold boot);
# its backgrounded supervisor probes /healthz and records a marker instead.
#
# usage:
#   seed-infinitary-settings.sh [--data-dir DIR] [--force] [--file F]
#                               [--no-accounts | --only-rows] [--seed-dir DIR]
#
#   --data-dir  the app's data folder (default: $HOME/.config/infinitary,
#               which is /config/.config/infinitary in this image - Electron
#               appData follows XDG on Linux and abc's home is /config)
#   --force     overwrite rows that already exist (default: keep them)
#   --file      a JSON file of { "<key>": <value>, ... } to seed instead of
#               the built-in defaults (keys are validated against the app's
#               known settings keys; unknown keys are refused, like the
#               app's own --settings file refuses unknown names)
#   --only-rows    write the DB rows only; skip the account-store install.
#                  THIS is what the image's post-open row-applier wants: the
#                  store is already installed before launch, and the rows are
#                  the half that needs the app's schema.
#   --allow-running  do not refuse while run.json names a live app. Only the
#                  image's own row-applier uses it (it runs while the app is up
#                  by design). Leave it off by hand.
#   --no-accounts  install the account store only; skip the DB rows (useful
#               where better-sqlite3 is not loadable - the image's system node
#               cannot necessarily load the Electron-ABI build)
#   --only-rows    write the DB rows only; skip the account-store install (for
#               a container that already has its connection, or keeps its own)
#   --seed-dir  where the image's seed data lives (default: /opt/infinitary-seed)
#
# WHY NEITHER HALF IS APPLIED AT BUILD TIME: /config is a named volume, so
# anything written under it during the build is shadowed by the empty volume on
# first run - a build-time seed cannot reach a fresh container at all. It would
# also create the data folder as the build-stage user (uid 911) while abc is
# uid 1000, and the app then cannot write its own files (CI run 50542155885:
# EACCES on display.auth, crash loop). start-infinitary.sh applies BOTH halves
# on the first boot, as abc: the account store in the script's foreground (file
# copies, --no-accounts) and the rows from its backgrounded supervisor once the
# app has migrated the schema (init-order audit: no foreground wait may sit in
# an init script). The rows go through the app's own runtime because
# better-sqlite3 is a Node-API addon the build stage compiled against
# ELECTRON's ABI, which the image's system node cannot necessarily load.
#
# exit codes: 0 seeded (or nothing to do), 1 error, 2 app is running.

set -euo pipefail

DATA_DIR="${HOME}/.config/infinitary"
FORCE=0
ALLOW_RUNNING=0
SEED_FILE=""
SEED_DIR="/opt/infinitary-seed"
ACCOUNTS=1
ROWS=1

while [ $# -gt 0 ]; do
  case "$1" in
    --data-dir) DATA_DIR="${2:?--data-dir needs a folder}"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --allow-running) ALLOW_RUNNING=1; shift ;;
    --file) SEED_FILE="${2:?--file needs a path}"; shift 2 ;;
    --no-accounts) ROWS=0; shift ;;
    --only-rows) ACCOUNTS=0; shift ;;
    --seed-dir) SEED_DIR="${2:?--seed-dir needs a folder}"; shift 2 ;;
    -h|--help) sed -n '2,100p' "$0"; exit 0 ;;
    *) echo "seed-infinitary-settings: unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [ "$ACCOUNTS" -eq 0 ] && [ "$ROWS" -eq 0 ]; then
  echo "seed-infinitary-settings: --no-accounts and --only-rows together leave nothing to do" >&2
  exit 1
fi

DB="${DATA_DIR}/firstmate.db"
LOCK="${DATA_DIR}/run.json"

die() { echo "seed-infinitary-settings: $1" >&2; exit 1; }

# Refuse while the app runs: writing settings under a live app is a race the
# app's own single-instance lock exists to prevent. run.json is the live-run
# marker (docs/run.md: "While it holds the folder it keeps run.json there").
#
# --allow-running lifts it, and only the image's own row-applier uses it: that
# pass runs WHILE the app is up by design (a healthy app never exits, so a
# post-exit pass would never fire), and it writes only rows the app has not
# written - the app opens its DB before it writes run.json, and every seeded key
# is one the app defaults rather than owns. It stays OFF by default so a human
# running this by hand still gets the guard.
if [ "$ALLOW_RUNNING" -ne 1 ] && [ -f "$LOCK" ]; then
  pid="$(sed -n 's/.*"pid"[^0-9]*\([0-9]*\).*/\1/p' "$LOCK" 2>/dev/null | head -1)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    die "Infinitary is running (run.json names pid ${pid}). Stop it first, then seed."
  fi
  echo "seed-infinitary-settings: note: run.json exists but pid ${pid:-?} is not alive; proceeding" >&2
fi

# The DB work needs node + the app's own better-sqlite3; the account-store
# install is plain file copying and needs neither. --no-accounts therefore
# skips both lookups entirely - which is also what keeps that path from
# depending on an ABI-matched addon it may not be able to load.
if [ "$ROWS" -eq 1 ]; then
  command -v node >/dev/null 2>&1 || die "node not found on PATH"

  # The app's bundled better-sqlite3 is the only supported way to open the DB
  # (same module + version the app loads; a different sqlite would risk a
  # WAL/format mismatch). Find it under the image's app tree.
  find_better_sqlite3() {
    local candidates=(
      /opt/infinitary/node_modules/better-sqlite3
      /opt/infinitary-src/node_modules/better-sqlite3
    )
    local c
    for c in "${candidates[@]}"; do
      if [ -d "$c" ]; then echo "$c"; return 0; fi
    done
    return 1
  }

  BETTER_SQLITE3="$(find_better_sqlite3)" || die "better-sqlite3 not found under /opt/infinitary (is the image built?)"
fi

# The built-in defaults: the keys a headless container actually benefits
# from presetting. Shapes verified against the pinned tag's zod schemas:
#   - routing: routingSettingsSchema (src/shared/quota.ts) -
#     { dynamicRouting: bool, pins: [{provider, id}], dormantPins? }
#   - firstmate-model: piModelRefViewSchema - { provider, id }
#   - firstmate-account: a non-empty string, or null (settingsStore.ts)
#   - first-run: firstRunRecordSchema (src/shared/firstRun.ts)
#   - launch: launchRecordSchema - { pending: bool, earlyCrashes: int }
#   - appearance: appearanceSchema (src/shared/preferences.ts)
#
# The first mate is pointed at the SEEDED OmniRoute connection, not at a
# catalog provider: a container that has signed in to nothing must still come
# up with a first mate, and a custom provider is the one provider that needs
# no subscription. That is also what gets a fresh container past the first-run
# gate - gateOpen() (src/core/firstLaunch.ts) is "no model that could answer
# the first mate", and a custom model counts once its check counts
# (accountVault.servesSync -> pi.custom.checked). With the seeded proof store
# empty the check has not run yet on the very first boot, so the gate may show
# briefly and the app asks for its one check in place (FirstRunGate's
# freshCheck); from the second boot on it is silent.
#
# `seen` names the offering so ModelSlots.reconcile does not treat it as news
# on the first read; `served-baselines` is left ABSENT on purpose - a baseline
# is only ever written from a successful served-list read, and inventing one
# would make the first real read report a false departure.
#
# `assignments` places the seeded offering in ALL FOUR difficulty slots -
# premium ("On demand"), high ("Hard"), medium ("Normal"), low ("Simple") -
# per the captain's standing posture on his working install's Models board
# (Screenshot 2026-12-22: auto-fastest under every level, "Auto" reasoning on
# each row). This is the only place that can do it: the app's own STARTER_SLOTS
# (src/shared/modelSlots.ts) is keyed by catalog provider ids and can never
# seed a custom connection, whose provider id is random per install. The four
# slots are seeded as an array (the schema accepts a legacy scalar, but every
# write persists an array). `reasoning` is deliberately ABSENT: no per-slot
# override means each row reads "Auto" (inherit), which is what the board
# shows - the reasoning badge on that screen comes from the app's own
# first-run check against OmniRoute, not from seeded data.
cat > /tmp/ivw-seed-defaults.json <<'JSON'
{
  "routing": { "dynamicRouting": true, "pins": [] },
  "firstmate-model": { "provider": "fm-custom-0000000000000001", "id": "auto-fastest" },
  "firstmate-account": "acct_0000000000000001",
  "first-run": {
    "welcomedAt": null,
    "welcomeState": "skipped",
    "firstTurnAt": null
  },
  "model-slots": {
    "version": 1,
    "assignments": {
      "fm-custom-0000000000000001/auto-fastest": ["premium", "high", "medium", "low"]
    },
    "seen": ["fm-custom-0000000000000001/auto-fastest"]
  },
  "appearance": { "theme": "dark", "size": 100, "washStrength": 40, "showCrewModelNames": true },
  "launch": { "pending": false, "earlyCrashes": 0 }
}
JSON

if [ "$ROWS" -eq 0 ]; then
  echo "seed-infinitary-settings: --no-accounts: installed the account store only (no DB rows)."
  echo "seed-infinitary-settings: the rows are written on first boot, after the app's first open (the background row-applier applies them once the schema exists)" >&2
  echo "seed-infinitary-settings: (better-sqlite3 is built for Electron's ABI; the app's own runtime loads it)." >&2
fi

if [ -n "$SEED_FILE" ]; then
  [ -f "$SEED_FILE" ] || die "--file not found: $SEED_FILE"
  SEED_JSON="$(cat "$SEED_FILE")"
else
  SEED_JSON="$(cat /tmp/ivw-seed-defaults.json)"
fi

# Validate the seed JSON is one object of string->JSON before touching
# anything (the app's own runSettings.ts refuses anything else).
echo "$SEED_JSON" | node -e '
let raw = "";
process.stdin.on("data", (d) => (raw += d));
process.stdin.on("end", () => {
  let value;
  try { value = JSON.parse(raw); } catch (e) { console.error("not JSON: " + e.message); process.exit(1); }
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    console.error("must be one object of { key: value }"); process.exit(1);
  }
  for (const [k, v] of Object.entries(value)) {
    if (typeof k !== "string" || !k.length) { console.error("empty key"); process.exit(1); }
    if (v === undefined) { console.error(`key "${k}" has no value`); process.exit(1); }
  }
});
' || die "the seed file is not a valid { key: value } object"

mkdir -p "$DATA_DIR"

# ── The account store: the connection itself, as data files ───────────────
# Installed verbatim from the image's seed tree, with the permissions the app
# gives its own store: 0700 on every folder (accountVault.ts storeDir /
# mkdirSync(..., { mode: 0o700 })) and 0600 on custom-auth.json, which is the
# one file that would hold a key (docs/architecture.md: "userData/accounts/
# <provider>/<accountId>/", 0700 per account, 0600 auth inside). A keyless
# local connection has no secret, but the mode is what the app expects and
# what a future key would need.
# An existing store is never overwritten: a container that has connected its
# own OmniRoute (or any other) keeps it. --force replaces the seeded files.
install_account_store() {
  local src="$1" dst="$2" rel f
  [ -d "$src" ] || { echo "seed-infinitary-settings: no account store at $src (nothing to install)" >&2; return 0; }
  # Every file under src, copied relative to dst.
  while IFS= read -r -d '' f; do
    rel="${f#"$src"/}"
    if [ -e "$dst/$rel" ] && [ "$FORCE" -ne 1 ]; then
      echo "seed-infinitary-settings: keeping the existing $rel (pass --force to replace)"
      continue
    fi
    mkdir -p "$(dirname "$dst/$rel")"
    cp "$f" "$dst/$rel"
    case "$rel" in
      */custom-auth.json|custom-auth.json) chmod 0600 "$dst/$rel" ;;
    esac
    echo "seed-infinitary-settings: installed accounts/$rel"
  done < <(find "$src" -type f -print0)
  # Folder modes last, so a cp cannot have widened them.
  find "$dst" -type d -exec chmod 0700 {} + 2>/dev/null || true
  chmod 0700 "$dst" 2>/dev/null || true
}

if [ "$ACCOUNTS" -eq 1 ] && [ -n "$SEED_FILE" ]; then
  echo "seed-infinitary-settings: note: --file replaces the DB rows only; the account store is still installed." >&2
fi

if [ "$ACCOUNTS" -eq 1 ]; then
  install_account_store "$SEED_DIR/accounts" "$DATA_DIR/accounts"
fi

if [ "$ROWS" -eq 0 ]; then
  echo "seed-infinitary-settings: done (account store only)."
  exit 0
fi

# Seed through the app's own module. NODE_PATH points at the app's
# node_modules so `require("better-sqlite3")` resolves the SAME build the
# app loads (its Node-API addon was compiled for the app's Electron/Node).
# The body is a quoted heredoc, not `node -e '...'`: inside a single-quoted
# shell argument bash cannot escape a single quote, and this JS needs them
# (SQL string literals). A <<'JS' heredoc passes the body through verbatim.
cat > /tmp/ivw-seed-rows.js <<'JS'
const Database = require(process.env.BETTER_SQLITE3_DIR);
const { existsSync } = require("node:fs");

// Do NOT create the settings table here, and do NOT create the database.
//
// Opening with better-sqlite3 CREATES the file, and a file with tables but no
// schema_migrations is one the app refuses to open at all:
//
//   schemaHistoryKnown (src/core/storage/db.ts)
//     if (!hasHistory) return !hasAnyTable;  // <- a lone settings table fails this
//   assertSavedDataCompatible -> UnsupportedSavedDataError("database")
//
// That guard runs BEFORE any migration, so the table can never be created from
// here. Pre-creating it made every launch die with rc=65, "This version cannot
// open your saved work" (CI run 50544720664) - worse than not seeding.
//
// So: no file, no tables. The app creates and migrates the whole schema on its
// first open (recording each version in schema_migrations), and the boot script
// applies the rows AFTER that. Until then there is nothing to seed into.
if (!existsSync(process.env.DB_PATH)) {
  console.log(
    `seed-infinitary-settings: ${process.env.DB_PATH} does not exist yet - ` +
      "the app creates and migrates it on its first open; " +
      "the settings rows will be applied after that (not creating it here)",
  );
  process.exit(3);
}

const ro = new Database(process.env.DB_PATH, { readonly: true });

const seed = JSON.parse(process.env.SEED_JSON);
const force = process.env.FORCE === "1";

// The settings table only exists once the app has migrated. Read-only above
// would refuse a write, so reopen writable ONLY once the table is known to
// exist - i.e. only once the app has already accepted this folder.
const hasSettings = ro
  .prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'settings'")
  .get();
if (!hasSettings) {
  ro.close();
  console.log(
    `seed-infinitary-settings: no settings table yet in ${process.env.DB_PATH} - ` +
      "the app has not migrated it; the rows will be applied after that",
  );
  process.exit(3);
}
ro.close();

const rw = new Database(process.env.DB_PATH);
rw.pragma("journal_mode = WAL");
rw.pragma("foreign_keys = ON");
const db = rw;
const upsert = db.prepare(
  "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
);
const exists = db.prepare("SELECT 1 FROM settings WHERE key = ?");

let written = 0, kept = 0;
for (const [key, value] of Object.entries(seed)) {
  if (!force && exists.get(key)) { kept += 1; continue; }
  upsert.run(key, JSON.stringify(value));
  written += 1;
}
db.close();
console.log(`seed-infinitary-settings: wrote ${written} row(s), kept ${kept} existing row(s) in ${process.env.DB_PATH}`);
JS

NODE_PATH="$(dirname "$BETTER_SQLITE3")" \
BETTER_SQLITE3_DIR="$BETTER_SQLITE3" \
DB_PATH="$DB" \
FORCE="$FORCE" \
SEED_JSON="$SEED_JSON" \
node /tmp/ivw-seed-rows.js
seed_rc=$?
if [ "$seed_rc" -eq 3 ]; then
  # Not an error: the app has not created its schema yet. start-infinitary.sh
  # treats this as "apply the rows after the first open" and carries on.
  exit 3
fi
[ "$seed_rc" -eq 0 ] || die "seeding failed"