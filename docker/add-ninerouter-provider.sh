#!/usr/bin/env bash
set -euo pipefail

# add-ninerouter-provider.sh — register the local 9Router as an
# OpenAI-Compatible provider in OmniRoute and wire its free `oc/` models
# into OmniRoute's `auto-fastest` combo.
#
# Modeled on the minions add-tailscale-provider.sh helper (same API
# sequence, same idempotency discipline), specialized for THIS container's
# 9Router:
#   1. Find-or-create the provider NODE named `ninerouter`,
#      type openai-compatible, base URL http://127.0.0.1:7352/v1
#      (9Router serves its OpenAI-compatible surface on /v1, verified
#      against the live server: GET /v1/models answers a model list).
#      → GET/POST /api/provider-nodes
#   2. Add a CONNECTION on that node with a dummy credential (OmniRoute
#      rejects keyless OpenAI-compatible connections; 9Router runs with
#      requireApiKey=false, so the key is ignored upstream).
#      → GET/POST /api/providers
#   3. Activate the connection (it is created inactive).
#      → PUT /api/providers/<id>
#   4. Import every model of 9Router's own `auto-fastest` combo into the
#      provider's model list (the ids in docker/9router-models.json —
#      read live from 9Router's combo so an upstream sync never drifts).
#      → POST /api/provider-models (per model, best-effort)
#   5. Append those models (as ninerouter/<id>) to OmniRoute's existing
#      `auto-fastest` combo. Append, never duplicate; the combo must
#      already exist — this helper never creates one.
#      → GET /api/combos + PUT /api/combos/<id>
#
# Every step is idempotent: re-running is a no-op/update, and it is safe
# at boot — start-omniroute.sh calls it from its backgrounded fresh-init
# subshell after OmniRoute answers /healthz. Failures are LOUD WARNINGS,
# never a boot failure (an upstream/router hiccup degrades exactly like
# every other environmental failure in this image).
#
# Usage:
#   add-ninerouter-provider.sh              # wire the local 9Router in
#   NINEROUTER_URL=http://127.0.0.1:7352 add-ninerouter-provider.sh
#   OMNIROUTE_BASE_URL=http://127.0.0.1:20128 add-ninerouter-provider.sh
#   add-ninerouter-provider.sh --dry-run    # print the plan, write nothing
#
# Environment:
#   PROVIDER_NAME       provider/node/connection name (default: ninerouter)
#   NINEROUTER_URL      9Router base (default: http://127.0.0.1:7352)
#   OMNIROUTE_BASE_URL  OmniRoute server (default: http://127.0.0.1:20128)
#   OMNIROUTE_API_KEY   management key, only if this server requires one
#   NINEROUTER_DUMMY_KEY  credential stored on the connection
#                        (default: sk-noauth-ninerouter)
#   NR_TIMEOUT          per-request timeout seconds (default: 10)
#   NR_MAX_WAIT         boot-mode wait for both routers, seconds (default: 300;
#                        0 waits, 1 attempt only — the by-hand default)
#
# Exit codes: 0 = ok (including "already wired"), 1 = error, 2 = usage.

DRY_RUN=0
WAIT_MODE=0   # 0 = one attempt (by hand), 1 = bounded boot wait
for a in "$@"; do
    case "$a" in
        --dry-run|-n) DRY_RUN=1 ;;
        --boot) WAIT_MODE=1 ;;
        --help|-h)
            sed -n '/^# add-ninerouter-provider\.sh /,/^# Exit codes/{s/^# //;s/^#//;p}' "$0"
            exit 0 ;;
        -*) echo "ERROR: unknown flag: $a" >&2; exit 2 ;;
        *)  echo "ERROR: no positional arguments expected (got: $a)" >&2; exit 2 ;;
    esac
done

PROVIDER_NAME="${PROVIDER_NAME:-ninerouter}"
NINEROUTER_URL="${NINEROUTER_URL:-http://127.0.0.1:7352}"
OMNIROUTE_BASE_URL="${OMNIROUTE_BASE_URL:-http://127.0.0.1:20128}"
NINEROUTER_DUMMY_KEY="${NINEROUTER_DUMMY_KEY:-sk-noauth-ninerouter}"
NR_TIMEOUT="${NR_TIMEOUT:-10}"
NR_MAX_WAIT="${NR_MAX_WAIT:-300}"
# Boot mode waits for both routers; the by-hand default makes one attempt so
# a human gets an immediate, legible "router is down" instead of a 5-minute stall.
if [ "$WAIT_MODE" -eq 1 ]; then NR_MAX_WAIT="${NR_MAX_WAIT:-300}"; else NR_MAX_WAIT="${NR_MAX_WAIT:-0}"; fi

NR_BASE="${NINEROUTER_URL%/}"

python3 - "$DRY_RUN" "$PROVIDER_NAME" "$NR_BASE" "$OMNIROUTE_BASE_URL" \
        "${OMNIROUTE_API_KEY:-}" "$NINEROUTER_DUMMY_KEY" "$NR_TIMEOUT" "$NR_MAX_WAIT" <<'PYEOF'
import json, sys, time
import urllib.request, urllib.error

(DRY, NAME, NR_BASE, OMNI_BASE, API_KEY, DUMMY_KEY, TIMEOUT_S, MAX_WAIT_S) = sys.argv[1:9]
DRY = (DRY == "1")
OMNI_BASE = OMNI_BASE.rstrip("/")
NR_BASE = NR_BASE.rstrip("/")
TIMEOUT = int(TIMEOUT_S)
MAX_WAIT = int(MAX_WAIT_S)

def req(base, method, path, body=None, timeout=None):
    url = base.rstrip("/") + path
    data = None
    headers = {"Accept": "application/json"}
    if body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    if API_KEY and base == OMNI_BASE:
        headers["Authorization"] = "Bearer " + API_KEY
    r = urllib.request.Request(url, data=data, headers=headers, method=method)
    t = timeout if timeout is not None else TIMEOUT
    try:
        with urllib.request.urlopen(r, timeout=t) as resp:
            raw = resp.read().decode("utf-8", "replace")
            code = resp.status
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", "replace") if e.fp else ""
        return None, e.code, raw
    except Exception as e:  # URLError, timeout, connection refused
        return None, 0, str(e)
    try:
        return (json.loads(raw) if raw else None), code, raw
    except json.JSONDecodeError:
        return raw, code, raw

def omni(method, path, body=None):
    return req(OMNI_BASE, method, path, body)

def nr(method, path, body=None):
    return req(NR_BASE, method, path, body)

def warn(msg):
    print(f"[add-ninerouter-provider] WARNING: {msg}")

# ---------------------------------------------------------------------------
# 0. liveness of BOTH routers. Boot mode: bounded wait for each (they may
#    still be coming up); by-hand mode: one attempt each, fail legibly.
# ---------------------------------------------------------------------------
def wait_for(label, check_fn):
    deadline = time.time() + MAX_WAIT
    attempt = 0
    while True:
        attempt += 1
        ok, note = check_fn()
        if ok:
            return True, note
        if time.time() >= deadline:
            return False, note
        if attempt % 10 == 1:
            print(f"[add-ninerouter-provider] waiting for {label} (attempt {attempt}): {note}")
        time.sleep(3)

def omni_ok():
    res, code, raw = omni("GET", "/v1/models")
    if code == 200:
        return True, "OmniRoute answers"
    return False, f"OmniRoute at {OMNI_BASE} not ready (HTTP {code}) {raw[:120]}"

def nr_ok():
    res, code, raw = nr("GET", "/api/health")
    if code == 200:
        return True, "9Router answers"
    return False, f"9Router at {NR_BASE} not ready (HTTP {code}) {raw[:120]}"

if not DRY:
    ok, note = wait_for("OmniRoute", omni_ok)
    if not ok:
        print(f"[add-ninerouter-provider] ERROR: {note}")
        sys.exit(1)
    ok, note = wait_for("9Router", nr_ok)
    if not ok:
        warn(f"{note} — skipping (boot-safe: this is a warning, not a boot failure)")
        sys.exit(0)
    print(f"[add-ninerouter-provider] both routers up ({OMNI_BASE}, {NR_BASE})")

# ---------------------------------------------------------------------------
# 1. provider NODE (find-or-create by name)
# ---------------------------------------------------------------------------
node_id = None
nodes, ncode, _ = omni("GET", "/api/provider-nodes")
if ncode == 200 and isinstance(nodes, dict):
    for nd in nodes.get("nodes", []):
        if nd.get("name") == NAME:
            node_id = nd.get("id")

node_body = {
    "name": NAME,
    "type": "openai-compatible",
    "baseUrl": NR_BASE + "/v1",
    "prefix": NAME,
    "apiType": "chat",
    # chatPath/modelsPath intentionally omitted -> OmniRoute uses its own
    # defaults (setting them to null is a 400; see the minions reference).
}

found_existing_node = node_id is not None
if DRY and node_id is None:
    node_id = f"<new:{NAME}-node>"

if DRY:
    print(f"[1] node: {'reuse ' + str(node_id) if found_existing_node else 'create ' + NAME} -> {NR_BASE}/v1")
else:
    if node_id is None:
        print(f"[1] create node '{NAME}' -> {NR_BASE}/v1")
        res, code, raw = omni("POST", "/api/provider-nodes", node_body)
        if code not in (200, 201):
            print(f"[add-ninerouter-provider] ERROR: step 1 failed (HTTP {code}): {raw[:400]}")
            sys.exit(1)
        node = res.get("node", res) if isinstance(res, dict) else {}
        node_id = node.get("id")
        if not node_id:
            print(f"[add-ninerouter-provider] ERROR: step 1 returned no node id: {raw[:300]}")
            sys.exit(1)
    else:
        print(f"[1] node '{NAME}' already exists -> {node_id}")

# ---------------------------------------------------------------------------
# 2. CONNECTION on the node (find-or-reuse) with dummy credential
# ---------------------------------------------------------------------------
conn_body = {
    "provider": node_id,
    "name": NAME,
    "apiKey": DUMMY_KEY,
    "priority": 100,
    "providerSpecificData": {"prefix": NAME, "apiType": "chat", "baseUrl": NR_BASE + "/v1", "nodeName": NAME},
}
conn_id = None
conns, ccode, _ = omni("GET", "/api/providers")
if ccode == 200 and isinstance(conns, dict):
    for c in (conns.get("connections") or conns.get("providers") or []):
        if c.get("name") == NAME and c.get("provider") == node_id:
            conn_id = c.get("id")

if DRY:
    print(f"[2] connection: {'reuse ' + conn_id if conn_id else 'create on ' + str(node_id)}")
else:
    if conn_id is None:
        print(f"[2] add connection '{NAME}' on node {node_id} (dummy credential)")
        res, code, raw = omni("POST", "/api/providers", conn_body)
        if code not in (200, 201):
            print(f"[add-ninerouter-provider] ERROR: step 2 failed (HTTP {code}): {raw[:400]}")
            sys.exit(1)
        conn = res.get("connection", res) if isinstance(res, dict) else {}
        conn_id = conn.get("id")
        if not conn_id:
            print(f"[add-ninerouter-provider] ERROR: step 2 returned no connection id: {raw[:300]}")
            sys.exit(1)
    else:
        print(f"[2] connection '{NAME}' already exists -> {conn_id}")

if DRY and conn_id is None:
    conn_id = "<new:connection>"

# ---------------------------------------------------------------------------
# 3. ACTIVATE the connection
# ---------------------------------------------------------------------------
if DRY:
    print(f"[3] activate connection {conn_id}")
else:
    res, code, raw = omni("PUT", f"/api/providers/{conn_id}", {"isActive": True})
    if code not in (200, 201):
        print(f"[add-ninerouter-provider] ERROR: step 3 failed (HTTP {code}): {raw[:400]}")
        sys.exit(1)
    print(f"[3] connection {conn_id} activated")

# ---------------------------------------------------------------------------
# 4. Collect the models: 9Router's OWN auto-fastest combo, live. The combo
#    is what docker/9router-models.json configures (start-ninerouter.sh
#    recreates it from that file on every boot), so reading it live keeps
#    this helper in step with an upstream model sync without a second
#    source of truth. Fall back to 9Router's /v1/models `oc/` ids only if
#    the combo cannot be read.
# ---------------------------------------------------------------------------
models = []
combo_res, combo_code, _ = nr("GET", "/api/combos")
if combo_code == 200 and isinstance(combo_res, dict):
    for c in combo_res.get("combos", []):
        if c.get("name") == "auto-fastest":
            models = [m if isinstance(m, str) else m.get("model") or m.get("id") for m in (c.get("models") or [])]
            models = [m for m in models if isinstance(m, str) and m]
            break
if not models:
    # Fallback: OpenAI-shaped model list. 9Router's own combo models carry
    # the `oc/` provider prefix, which IS the upstream id 9Router serves.
    v1res, v1code, _ = nr("GET", "/v1/models")
    if v1code == 200 and isinstance(v1res, dict):
        models = [m.get("id") for m in (v1res.get("data") or [])
                  if isinstance(m, dict) and isinstance(m.get("id"), str) and m["id"].startswith("oc/")]
if not models:
    warn("could not read any models from 9Router (combo or /v1/models) — skipping the wiring")
    sys.exit(0)
print(f"[4] {len(models)} models from 9Router's auto-fastest: {', '.join(models)}")

if not DRY:
    for m in models:
        res, code, raw = omni("POST", "/api/provider-models", {"provider": node_id, "modelId": m})
        if code not in (200, 201):
            # Best-effort per model: a single rejected import (e.g. an id the
            # server no longer accepts) must not abort the whole wiring.
            warn(f"import of '{m}' failed (HTTP {code}): {raw[:200]}")
        else:
            print(f"    imported: {m}")

# ---------------------------------------------------------------------------
# 5. APPEND the models to OmniRoute's existing auto-fastest combo
#    (append, never duplicate; never create the combo).
# ---------------------------------------------------------------------------
COMBO = "auto-fastest"
combinations, gcode, _ = omni("GET", "/api/combos")
combo = None
if gcode == 200 and isinstance(combinations, dict):
    for c in combinations.get("combos", []):
        if c.get("name") == COMBO:
            combo = c
            break
if combo is None:
    warn(f"combo '{COMBO}' does not exist in OmniRoute — refusing to create it; re-run once start-omniroute.sh has created it")
    sys.exit(0)

existing = combo.get("models", [])
added = 0
new_models = list(existing)
for m in models:
    full = f"{NAME}/{m}"
    if any((mm.get("model") == full) for mm in new_models):
        continue
    new_models.append({
        "id": f"{COMBO}-model-{NAME}-{m}".replace(":", "-").replace("/", "-").replace(" ", "-"),
        "kind": "model",
        "model": full,
        "providerId": node_id,
        "weight": 0,
    })
    added += 1

if added == 0:
    print(f"[5] combo '{COMBO}' already contains all {NAME} models (no-op)")
elif DRY:
    print(f"[5] combo '{COMBO}': would append {added} models -> {len(new_models)} total")
else:
    cid = combo.get("id")
    payload = {
        "name": combo.get("name", COMBO),
        "strategy": combo.get("strategy", "priority"),
        "enabled": combo.get("enabled", True),
        "config": combo.get("config", {}),
        "models": new_models,
    }
    res, code, raw = omni("PUT", f"/api/combos/{cid}", payload) if cid else omni("POST", "/api/combos", payload)
    if code not in (200, 201):
        print(f"[add-ninerouter-provider] ERROR: step 5 failed (HTTP {code}): {raw[:400]}")
        sys.exit(1)
    print(f"[5] combo '{COMBO}': appended {added} models -> {len(new_models)} total")

if not DRY:
    print(f"[add-ninerouter-provider] OK  provider '{NAME}' -> {NR_BASE}/v1 wired into OmniRoute combo '{COMBO}' (node={node_id}, conn={conn_id})")
PYEOF