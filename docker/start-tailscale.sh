#!/bin/bash
# Start tailscale when the container boots.
# Adapted from hermes-webtop: if tailscale is not logged in, print the login
# hint and keep going so the CI boot assertion on ports 3000/8888 still passes.

echo "[start-tailscale] Starting tailscale..."
# INIT-ORDER AUDIT stamps (CI's wall-time gate, budget 15s): the daemon is
# backgrounded; the foreground is sleep 2 + one status check. Benign - left
# as-is by the audit; the stamps make the bound measurable.
echo "[init-clock] start-tailscale.sh $(date +%s)"

# Start the daemon with userspace networking
tailscaled --statedir /config/.tailscale > /dev/null 2>&1 &

# Give tailscaled a moment to initialize
sleep 2

# Check if tailscale is logged in; if not, print the login hint but do NOT
# exit 1 - the CI boot must not fail when tailscale is unconfigured.
if ! tailscale status --json 2>/dev/null | jq -e '.Self?.Ephemeral' >/dev/null 2>&1; then
    echo "[start-tailscale] Tailscale not logged in. Run 'tailscale up' to connect."
else
    echo "[start-tailscale] Tailscale logged in."
fi
echo "[init-clock] start-tailscale.sh $(date +%s)"