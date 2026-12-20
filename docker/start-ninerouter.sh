#!/bin/bash
# Ownership handling is inlined below rather than via common.sh, which this
# script does not need.

SRC="/custom-cont-init.d/9Router.desktop"

# INIT-ORDER AUDIT stamps (CI's wall-time gate, budget 15s): this script's
# foreground work is the chowns and the nohup launch below; the readiness
# wait, configuration and smoke test run in the background subshell.
echo "[init-clock] start-ninerouter.sh $(date +%s)"

# Sync desktop file for desktop icon
# sync_desktop_file "$SRC" "/config/Desktop/9Router.desktop"

chown abc:abc -R /usr/local/bin/9router

# Ensure 9Router state dir exists and is writable by abc (fixes EACCES on jwt-secret/model-catalog)
mkdir -p /config/.9router
chown -R abc:abc /config/.9router

# Ensure 9Router's install tree is owned by the user running this init script
if [ -d /usr/local/lib/node_modules/9router ]; then
    chown -R "$(id -un):$(id -gn)" /usr/local/lib/node_modules/9router
fi

# Start 9Router (persistent daemon — no restart loop needed)
echo "[start-ninerouter] Starting 9Router..."
nohup 9router --host 0.0.0.0 --log --port 7352 --no-browser --skip-update >> /tmp/9router.log 2>&1 &

# INIT-ORDER AUDIT (the hermes-webtop pattern): everything past the launch runs
# in the BACKGROUND. The lsio init runs /custom-cont-init.d/start-*.sh in
# filename order, and start-ohmyzsh/start-omniroute/start-sshd come after this
# one alphabetically — a foreground health wait here (300 attempts) plus a
# foreground smoke test that hits an upstream provider (429-prone under rate
# limiting: the captain's boot log) held every later script for minutes.
# What stays in the foreground above is the launch itself (instant). The
# subshell's output goes to its own log AND is teed back to stdout, so the boot
# log keeps the readiness/config/smoke lines CI and a post-mortem read.
{
# Wait for 9Router to become ready (poll /api/health, bounded; the bound is
# generous because this no longer blocks any boot script)
MAX_ATTEMPTS=300
for ((attempt=1; attempt<=MAX_ATTEMPTS; attempt++)); do
    if curl -s --max-time 3 -o /dev/null http://localhost:7352/api/health; then
        echo "[start-ninerouter] 9Router ready after ${attempt}s"
        break
    fi
    if [ "$attempt" -eq "$MAX_ATTEMPTS" ]; then
        echo "[start-ninerouter] WARNING: 9Router may not be fully ready after $MAX_ATTEMPTS attempts (continuing anyway)"
    fi
    sleep 1
done

# Configure 9Router: login, disable auth, create auto-fastest combo
echo "[start-ninerouter] Configuring 9Router..."

BASE_URL="http://localhost:7352"
COOKIE_JAR="/tmp/9router-cookie.txt"
rm -f "$COOKIE_JAR"

# 1) login via POST /api/auth/login — 9Router uses HttpOnly cookie (auth_token)
# Login password is env-overridable: LOGIN_PASSWORD env var, default 123456 (matching reference)
LOGIN_PASSWORD="${LOGIN_PASSWORD:-123456}"
echo "[start-ninerouter] Logging in with password..."
LOGIN_RESPONSE=$(curl -s -c "$COOKIE_JAR" -X POST "$BASE_URL/api/auth/login" -H "Content-Type: application/json" -d "{\"password\":\"${LOGIN_PASSWORD}\"}" 2>&1 || echo '{}')
if ! echo "$LOGIN_RESPONSE" | jq -e '.success // empty' >/dev/null 2>&1; then
    echo "[start-ninerouter] WARNING: login body: $LOGIN_RESPONSE"
fi
if [ ! -f "$COOKIE_JAR" ] || ! grep -q "auth_token" "$COOKIE_JAR" 2>/dev/null; then
    echo "[start-ninerouter] WARNING: no auth_token cookie set — login may have failed"
else
    echo "[start-ninerouter] Login successful (auth cookie set)"
fi

# Cookie-based auth for all subsequent requests
AUTH_ARGS=("-b" "$COOKIE_JAR")

# 2) disable requireLogin and requireApiKey via PATCH /api/settings
echo "[start-ninerouter] Disabling requireLogin and requireApiKey..."
curl -s -X PATCH "$BASE_URL/api/settings" -H "Content-Type: application/json" "${AUTH_ARGS[@]}" -d '{"requireLogin":false,"requireApiKey":false}' > /dev/null
echo "[start-ninerouter] Settings updated: requireLogin=false, requireApiKey=false"

# 3) delete the combo if it already exists (lookup by ID)
COMBO_ID="$(curl -fsS -b "$COOKIE_JAR" "$BASE_URL/api/combos" | jq -r '.combos[] | select(.name=="auto-fastest") | .id' | head -n 1)"
if [[ -n "$COMBO_ID" ]]; then
  echo "[start-ninerouter] Deleting existing auto-fastest combo (ID: $COMBO_ID)..."
  curl -fsS -b "$COOKIE_JAR" -X DELETE "$BASE_URL/api/combos/$COMBO_ID" | jq
else
  echo "[start-ninerouter] No existing auto-fastest combo found"
fi

# 4) create new auto-fastest combo with free oc/ models from 9router-models.json
echo "[start-ninerouter] Creating new auto-fastest combo with free oc/ models..."

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODELS_JSON="${MODELS_JSON:-${SCRIPT_DIR}/9router-models.json}"
if [[ -f "$MODELS_JSON" ]]; then
  MODELS="$(jq -c '.models' "$MODELS_JSON")"
  echo "[start-ninerouter] Loaded $(echo "$MODELS" | jq 'length') models from $MODELS_JSON"
else
  echo "[start-ninerouter] WARN: $MODELS_JSON not found, using built-in fallback"
  MODELS='["oc/mimo-v2.6-flash-free","oc/deepseek-v4.1-flash-free","oc/iceman-free","oc/nemotron-3.5-super-vl-free","oc/nemotron-3.5-lightning-free","oc/hy4-flash-free","oc/subq-savant-1.4-free","oc/muse-ember-1.1-free","oc/flint-v1.1-free"]'
fi

CREATE_RESPONSE=$(curl -s -X POST "$BASE_URL/api/combos" -H "Content-Type: application/json" "${AUTH_ARGS[@]}" -d "{\"name\":\"auto-fastest\",\"models\":$MODELS}")

if echo "$CREATE_RESPONSE" | jq -e '.name // empty' >/dev/null 2>&1; then
    echo "[start-ninerouter] Combo auto-fastest created successfully"
else
    echo "[start-ninerouter] WARNING: Failed to create combo: $CREATE_RESPONSE"
fi

# 5) smoke test via /v1/chat/completions - degrade to warning, not exit 1.
#    BOUNDED and non-fatal (init-order audit): the request hits an upstream
#    provider, which rate-limits (the captain's boot log: a 429). A short
#    connect+total timeout keeps this quick; any failure is a warning.
echo "[start-ninerouter] Running smoke test via /v1/chat/completions..."
SMOKE_RESPONSE=$(curl -fsS --connect-timeout 5 --max-time 45 "$BASE_URL/v1/chat/completions" \
    -H "Content-Type: application/json" \
    "${AUTH_ARGS[@]}" \
    -d '{"model":"auto-fastest","messages":[{"role":"user","content":"Reply with exactly: OK"}],"stream":false,"max_tokens":16}')

SMOKE_CONTENT=$(echo "$SMOKE_RESPONSE" | jq -r '.choices[0].message.content // empty')

if [ -n "$SMOKE_CONTENT" ]; then
    echo "[start-ninerouter] Smoke test PASSED - received response from model"
    echo "[start-ninerouter] Response preview: ${SMOKE_CONTENT:0:100}"
else
    echo "[start-ninerouter] WARNING: Smoke test completed but no model response (continuing without smoke test failure)"
fi

echo "[start-ninerouter] 9Router configuration complete!"
} 2>&1 | tee -a /tmp/9router-init.log &
disown 2>/dev/null || true
echo "[init-clock] start-ninerouter.sh $(date +%s)"
echo "[start-ninerouter] readiness wait, configuration and smoke test run in the background (/tmp/9router-init.log)"