#!/bin/bash
# Start the sandbox side of the Termux relay chain (README 6.4):
#   browser shim (relay-shim.py --role browser, ws listen 127.0.0.1:18091)
#   GOST front client (http proxy 127.0.0.1:18081 -> ws://127.0.0.1:18091/ws)
# The Termux side must already be running (gost -C gost-server.yaml +
# relay-shim.py --role device). Order does not matter: both shims reconnect
# to the Realtime channel on their own.
#
# Required environment:
#   SUPABASE_REF       project ref (<ref>.supabase.co)
#   SUPABASE_ANON_KEY  anon / publishable key (Project Settings > API)
#   ROOM_SECRET        random per-installation relay room secret
#   GOST_USER          GOST server username (must match Termux config)
#   GOST_PASS          GOST server password (alphanumeric)
# Optional environment:
#   PYTHON_BIN         python with `websockets` installed (default: python3)
#   RELAY_SHIM         path to relay-shim.py (default: alongside this script)
#   GOST_BIN           GOST binary on the host (default: ~/relay/gost)
#   LOG_DIR            log dir (default: ~/relay)
set -u
: "${SUPABASE_REF:?SUPABASE_REF wajib diisi (project ref Supabase)}"
: "${SUPABASE_ANON_KEY:?SUPABASE_ANON_KEY wajib diisi}"
: "${ROOM_SECRET:?ROOM_SECRET wajib diisi}"
: "${GOST_USER:?GOST_USER wajib diisi}"
: "${GOST_PASS:?GOST_PASS wajib diisi}"
PYTHON_BIN="${PYTHON_BIN:-python3}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RELAY_SHIM="${RELAY_SHIM:-$SCRIPT_DIR/relay-shim.py}"
GOST_BIN="${GOST_BIN:-$HOME/relay/gost}"
LOG_DIR="${LOG_DIR:-$HOME/relay}"
mkdir -p "$LOG_DIR"
[ -f "$RELAY_SHIM" ] || { echo "relay-shim.py tidak ditemukan: $RELAY_SHIM" >&2; exit 1; }
[ -x "$GOST_BIN" ] || { echo "binary GOST tidak bisa dieksekusi: $GOST_BIN (salin dari rootfs /opt/gost/gost lalu chmod 755, atau set GOST_BIN)" >&2; exit 1; }
"$PYTHON_BIN" -c 'import websockets' 2>/dev/null || { echo "modul websockets tidak ada untuk $PYTHON_BIN (pip install websockets di venv) " >&2; exit 1; }

pkill -f 'relay-shim.py --role browser' 2>/dev/null
pkill -f 'gost -L http://127.0.0.1:18081' 2>/dev/null
sleep 1

setsid "$PYTHON_BIN" "$RELAY_SHIM" --role browser \
  --ref "$SUPABASE_REF" --apikey "$SUPABASE_ANON_KEY" --room "$ROOM_SECRET" --port 18091 \
  > "$LOG_DIR/browser-shim.log" 2>&1 < /dev/null &
sleep 5
setsid "$GOST_BIN" -L http://127.0.0.1:18081 \
  -F "ws://$GOST_USER:$GOST_PASS@127.0.0.1:18091/ws" \
  > "$LOG_DIR/gost-front.log" 2>&1 < /dev/null &
sleep 2
echo "browser-shim + GOST front started (logs in $LOG_DIR)"
echo "test: curl -x http://127.0.0.1:18081 https://example.com/ -I"
