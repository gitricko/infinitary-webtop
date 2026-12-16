#!/bin/bash
# Boot-time self-check — NON-FATAL diagnostics, run once at the end of the
# container init flow. It prints the health report and its exit code; the init
# script itself always exits 0 so a slow service can never brick boot.
# Enforcement lives in CI: build-test re-runs /usr/local/bin/self-check via
# docker exec and fails the job only on exit code 2.
#
# Backgrounded on purpose: custom-init scripts run BEFORE s6 starts the
# services, so a foreground wait for the :3000 GUI (served by a service) would
# stall boot for the whole poll budget. hermes-webtop backgrounds its boot
# self-check the same way.
(
  echo "[start-selfcheck] Running boot-time health self-check..."
  /usr/local/bin/self-check
  echo "[start-selfcheck] self-check exited with code $?"
) &
