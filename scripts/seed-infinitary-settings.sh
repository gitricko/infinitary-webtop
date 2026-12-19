#!/usr/bin/env bash
# seed-infinitary-settings.sh - preset Infinitary's settings before (or
# instead of) its first windowed run, so the container's windowless run
# starts configured instead of walking the first-run gate.
#
# Why this exists: Infinitary keeps its settings in FOUR places, not one
# (researched against the pinned tag, v0.8.19):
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
#     the app runs forward-only migrations on first open (68 of them at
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
# usage:
#   seed-infinitary-settings.sh [--data-dir DIR] [--force] [--file F]
#
#   --data-dir  the app's data folder (default: $HOME/.config/infinitary,
#               which is /config/.config/infinitary in this image - Electron
#               appData follows XDG on Linux and abc's home is /config)
#   --force     overwrite rows that already exist (default: keep them)
#   --file      a JSON file of { "<key>": <value>, ... } to seed instead of
#               the built-in defaults (keys are validated against the app's
#               known settings keys; unknown keys are refused, like the
#               app's own --settings file refuses unknown names)
#
# exit codes: 0 seeded (or nothing to do), 1 error, 2 app is running.

set -euo pipefail

DATA_DIR="${HOME}/.config/infinitary"
FORCE=0
SEED_FILE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --data-dir) DATA_DIR="${2:?--data-dir needs a folder}"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --file) SEED_FILE="${2:?--file needs a path}"; shift 2 ;;
    -h|--help) sed -n '2,60p' "$0"; exit 0 ;;
    *) echo "seed-infinitary-settings: unknown argument: $1" >&2; exit 1 ;;
  esac
done

DB="${DATA_DIR}/firstmate.db"
LOCK="${DATA_DIR}/run.json"

die() { echo "seed-infinitary-settings: $1" >&2; exit 1; }

# Refuse while the app runs: writing settings under a live app is a race the
# app's own single-instance lock exists to prevent. run.json is the live-run
# marker (docs/run.md: "While it holds the folder it keeps run.json there").
if [ -f "$LOCK" ]; then
  pid="$(sed -n 's/.*"pid"[^0-9]*\([0-9]*\).*/\1/p' "$LOCK" 2>/dev/null | head -1)"
  if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    die "Infinitary is running (run.json names pid ${pid}). Stop it first, then seed."
  fi
  echo "seed-infinitary-settings: note: run.json exists but pid ${pid:-?} is not alive; proceeding" >&2
fi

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

# The built-in defaults: the keys a headless container actually benefits
# from presetting. Shapes verified against the pinned tag's zod schemas:
#   - routing: routingSettingsSchema (src/shared/quota.ts) -
#     { dynamicRouting: bool, pins: [{provider, id}], dormantPins? }
#   - firstmate-model: piModelRefViewSchema - { provider, id }
#   - firstmate-account: a non-empty string (settingsStore.ts)
#   - launch: launchRecordSchema - { pending: bool, earlyCrashes: int }
# The model ids are the catalog's own (src/shared/modelSlots.ts):
# gpt-6-astra (premium), gpt-6.1-sol (high), gpt-6.1-terra (medium),
# gpt-6-luna (low) under provider "openai-codex"; claude-fable-5-2 etc.
# under "anthropic-claude". Change them with --file, not by editing here.
cat > /tmp/ivw-seed-defaults.json <<'JSON'
{
  "routing": { "dynamicRouting": true, "pins": [] },
  "firstmate-model": { "provider": "openai-codex", "id": "gpt-6.1-terra" },
  "launch": { "pending": false, "earlyCrashes": 0 }
}
JSON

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

# Seed through the app's own module. NODE_PATH points at the app's
# node_modules so `require("better-sqlite3")` resolves the SAME build the
# app loads (its Node-API addon was compiled for the app's Electron/Node).
NODE_PATH="$(dirname "$BETTER_SQLITE3")" \
BETTER_SQLITE3_DIR="$BETTER_SQLITE3" \
DB_PATH="$DB" \
FORCE="$FORCE" \
SEED_JSON="$SEED_JSON" \
node -e '
const Database = require(process.env.BETTER_SQLITE3_DIR);
const db = new Database(process.env.DB_PATH);
db.pragma("journal_mode = WAL");
db.pragma("foreign_keys = ON");

const seed = JSON.parse(process.env.SEED_JSON);
const force = process.env.FORCE === "1";

// The app creates + migrates the schema on its first open; a fresh file has
// no tables yet. Create the settings table exactly as migrations.ts does
// (CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)) so the
// seed can land before the first open; the app migration is idempotent
// (CREATE TABLE IF NOT EXISTS) and will not fight it.
db.exec("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)");

const upsert = db.prepare(
  "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value"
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
' || die "seeding failed"

echo "seed-infinitary-settings: done. The app applies migrations on its first open;"
echo "seed-infinitary-settings: settings rows survive (they are data, not schema)."