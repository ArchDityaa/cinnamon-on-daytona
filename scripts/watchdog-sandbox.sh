#!/bin/bash
# Sandbox watchdog for the Termux relay chain (README 6.4).
# Every 60s it tests https://example.com/ through the local proxy; after 2
# consecutive failures it restarts the sandbox side via start-termux-chain.sh
# (same env). This covers the observed failure where the sandbox browser
# shim's Realtime websocket silently went stale while the process stayed up.
# Required env: SUPABASE_REF SUPABASE_ANON_KEY ROOM_SECRET GOST_USER GOST_PASS
# Optional env: PYTHON_BIN RELAY_SHIM GOST_BIN LOG_DIR (as in start-termux-chain.sh)
set -u
: "${SUPABASE_REF:?SUPABASE_REF wajib diisi}"
: "${SUPABASE_ANON_KEY:?SUPABASE_ANON_KEY wajib diisi}"
: "${ROOM_SECRET:?ROOM_SECRET wajib diisi}"
: "${GOST_USER:?GOST_USER wajib diisi}"
: "${GOST_PASS:?GOST_PASS wajib diisi}"
export SUPABASE_REF SUPABASE_ANON_KEY ROOM_SECRET GOST_USER GOST_PASS
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
LOG="${LOG_DIR:-$HOME/relay}/watchdog.log"
mkdir -p "$(dirname "$LOG")"
fail=0
while true; do
  sleep 60
  code=$(curl -s -o /dev/null -w '%{http_code}' -m 20 -x http://127.0.0.1:18081 https://example.com/ 2>/dev/null)
  if [ "$code" = "200" ]; then
    if [ "$fail" -gt 0 ]; then echo "$(date -u) tunnel recovered after $fail failures" >> "$LOG"; fi
    fail=0
  else
    fail=$((fail + 1))
    echo "$(date -u) tunnel test failed x$fail (http=$code)" >> "$LOG"
  fi
  if [ "$fail" -ge 2 ]; then
    echo "$(date -u) restarting sandbox chain" >> "$LOG"
    bash "$SCRIPT_DIR/start-termux-chain.sh" >> "$LOG" 2>&1
    fail=0
  fi
done
