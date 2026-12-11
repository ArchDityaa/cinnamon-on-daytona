#!/data/data/com.termux/files/usr/bin/bash
# Watchdog tunnel Termux: if gost/shim3/sshd dies or no established TCP
# connection remains (stale socket), restart everything via start-tunnel.sh.
cd "$HOME" || exit 1
mkdir -p "$HOME/logs"
while true; do
  sleep 30
  need=0
  pgrep -f 'gost -C gost-server.yaml' >/dev/null 2>&1 || need=1
  pgrep -f 'shim3.py --role device' >/dev/null 2>&1 || need=1
  pgrep -x sshd >/dev/null 2>&1 || need=1
  if [ "$need" = 0 ]; then
    est=$(ss -tn state established 2>/dev/null | tail -n +2 | wc -l)
    [ "$est" -lt 1 ] && need=1
  fi
  if [ "$need" = 1 ]; then
    echo "$(date) watchdog: restarting tunnel" >> "$HOME/logs/watchdog.log"
    "$HOME/start-tunnel.sh" >> "$HOME/logs/watchdog.log" 2>&1
  fi
done
