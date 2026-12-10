#!/bin/bash
# Tunnel browsing bebas: GOST client lokal -> GOST server di Railway (*.up.railway.app)
# Server di Railway:  gost -L http://USER:PASS@:8080   (target port domain = 8080)
# Client di sini:     gost -L http://127.0.0.1:18081 -F https://USER:PASS@HOST:443
# Firefox di Cinnamon diarahkan ke proxy lokal 127.0.0.1:18081 (policy Firefox).
#
# Pakai:
#   sudo /mnt/bigdisk/proxy.sh start <host.up.railway.app> <user> <password> [port=443] [scheme=https]
#   sudo /mnt/bigdisk/proxy.sh test     # uji curl via tunnel ke example.com + deb.debian.org
#   sudo /mnt/bigdisk/proxy.sh status
#   sudo /mnt/bigdisk/proxy.sh stop     # matikan client + cabut policy proxy Firefox
# Password proxy WAJIB alfanumerik (dipakai di URL). Kredensial disimpan di proxy.env (600).
set -u
[ "${EUID:-$(id -u)}" -eq 0 ] || exec sudo "$0" "$@"

BIG=/var/lib/docker/crd-big
ROOT=$BIG/rootfs
DISK=/mnt/bigdisk
LOGDIR=$BIG/logs
ENVFILE=$BIG/proxy.env
PIDFILE=$LOGDIR/gost-client.pid
CLIENTLOG=$LOGDIR/gost-client.log
LOCAL_PORT=18081
FFDIR=$ROOT/usr/lib/firefox-esr/distribution
POLICY=$FFDIR/policies.json
mkdir -p "$LOGDIR" "$FFDIR"

load_env() {
  [ -f "$ENVFILE" ] && . "$ENVFILE"
  : "${PHOST:=}"; : "${PUSER:=}"; : "${PPASS:=}"; : "${PPORT:=443}"; : "${PSCHEME:=https}"
}

find_client_pid() {
  local p=""
  if [ -f "$PIDFILE" ]; then
    p=$(cat "$PIDFILE" 2>/dev/null || true)
    if [ -n "${p:-}" ] && [ -d "/proc/$p" ] && tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q 'gost'; then echo "$p"; return 0; fi
  fi
  pgrep -f 'gost -L http://127.0.0.1:18081' 2>/dev/null | grep -v "^$$\$" | head -n 1 || true
}

write_ff_policy() {
  if [ -e "$POLICY" ] && [ ! -e "$POLICY.proxybak" ]; then cp -a "$POLICY" "$POLICY.proxybak"; fi
  cat > "$POLICY" <<JSON
{"policies": {"Proxy": {"Mode": "manual", "HTTPProxy": "127.0.0.1", "HTTPProxyPort": $LOCAL_PORT, "SSLProxy": "127.0.0.1", "SSLProxyPort": $LOCAL_PORT, "FTPProxy": "127.0.0.1", "FTPProxyPort": $LOCAL_PORT, "useHTTPProxyForAllProtocols": true, "NoProxy": "localhost,127.0.0.1"}}}
JSON
  chmod 644 "$POLICY" 2>/dev/null || true
  echo "🍦 Policy proxy Firefox dipasang: $POLICY (Firefox harus dibuka ulang)"
}

find_ff_prefs() {
  ls "$ROOT"/home/daytona/.config/mozilla/firefox/*.default-esr/prefs.js 2>/dev/null | head -n 1
}

write_ff_prefs() {
  # Policy file saja TIDAK cukup di ESR Debian ini (terbukti diuji) — tulis prefs langsung.
  local pf; pf=$(find_ff_prefs || true)
  [ -n "${pf:-}" ] || { echo "ℹ️  Profil Firefox belum ada, prefs proxy dilewati (policy tetap dipasang)."; return 0; }
  grep -q 'network.proxy.type' "$pf" 2>/dev/null && return 0
  cat >> "$pf" <<'PREFS'

user_pref("network.proxy.type", 1);
user_pref("network.proxy.http", "127.0.0.1");
user_pref("network.proxy.http_port", 18081);
user_pref("network.proxy.ssl", "127.0.0.1");
user_pref("network.proxy.ssl_port", 18081);
user_pref("network.proxy.share_proxy_settings", true);
user_pref("network.proxy.no_proxies_on", "localhost, 127.0.0.1");
user_pref("network.proxy.autodetect", false);
PREFS
  chmod 644 "$pf" 2>/dev/null || true
  echo "🍦 Prefs proxy ditulis ke profil Firefox: $(basename "$(dirname "$pf")")"
}

remove_ff_prefs() {
  local pf; pf=$(find_ff_prefs || true)
  [ -n "${pf:-}" ] && sed -i '/network\.proxy/d' "$pf" 2>/dev/null || true
}

remove_ff_policy() {
  if [ -e "$POLICY.proxybak" ]; then mv "$POLICY.proxybak" "$POLICY"; echo "🍦 Policy Firefox lama dikembalikan."
  else rm -f "$POLICY"; echo "🍦 Policy proxy Firefox dicabut (Firefox harus dibuka ulang)."; fi
}

start_client() {
  local scheme="$1"
  local inner="exec /opt/gost/gost -L http://127.0.0.1:$LOCAL_PORT -F ${scheme}://${PUSER}:${PPASS}@${PHOST}:${PPORT}"
  setsid "$DISK/chroot-run.sh" "$inner" >>"$CLIENTLOG" 2>&1 < /dev/null &
  sleep 3
  find_client_pid
}

test_via_proxy() {
  local url="$1"
  curl -sS -m 20 -x "http://127.0.0.1:$LOCAL_PORT" -o /dev/null -w "%{http_code}" "$url" 2>/dev/null || echo "000"
}

cmd_start() {
  load_env
  [ -n "${1:-}" ] && PHOST="$1"
  [ -n "${2:-}" ] && PUSER="$2"
  [ -n "${3:-}" ] && PPASS="$3"
  [ -n "${4:-}" ] && PPORT="$4"
  [ -n "${5:-}" ] && PSCHEME="$5"
  if [ -z "${PHOST:-}" ] || [ -z "${PUSER:-}" ] || [ -z "${PPASS:-}" ]; then
    echo "Pakai: sudo $0 start <host.up.railway.app> <user> <password> [port=443] [scheme=https]"
    exit 1
  fi
  if [ -n "${1:-}" ]; then
    umask 077; printf 'PHOST=%s\nPUSER=%s\nPPASS=%s\nPPORT=%s\nPSCHEME=%s\n' "$PHOST" "$PUSER" "$PPASS" "$PPORT" "$PSCHEME" > "$ENVFILE"; chmod 600 "$ENVFILE"
  fi
  local existing; existing=$(find_client_pid || true)
  if [ -n "${existing:-}" ]; then echo "ℹ️  GOST client sudah jalan (pid $existing)."; return 0; fi

  for scheme_try in wss https ws http; do
    [ "$scheme_try" = "$PSCHEME" ] || PSCHEME="$scheme_try"
    echo "🚀 Menyalakan GOST client (upstream ${scheme_try}://${PHOST}:${PPORT})..."
    pid=$(start_client "$scheme_try")
    [ -n "${pid:-}" ] && echo "$pid" > "$PIDFILE"
    sleep 2
    code=$(test_via_proxy https://example.com/)
    echo "   Tes via tunnel ke example.com -> HTTP $code"
    if [ "$code" = "200" ]; then
      # simpan scheme yang berhasil
      umask 077; printf 'PHOST=%s\nPUSER=%s\nPPASS=%s\nPPORT=%s\nPSCHEME=%s\n' "$PHOST" "$PUSER" "$PPASS" "$PPORT" "$scheme_try" > "$ENVFILE"; chmod 600 "$ENVFILE"
      write_ff_policy
      write_ff_prefs
      code2=$(test_via_proxy https://deb.debian.org/)
      echo "✅ TUNNEL AKTIF (plan $scheme_try, client pid ${pid:-?}, deb.debian.org -> $code2)."
      echo "   Buka ulang Firefox di Cinnamon — browsing bebas lewat proxy lokal 127.0.0.1:$LOCAL_PORT."
      return 0
    fi
    # gagal dengan skema ini: matikan client lalu coba skema berikutnya
    [ -n "${pid:-}" ] && kill "$pid" 2>/dev/null || true
    sleep 2
    pid=$(find_client_pid || true); [ -n "${pid:-}" ] && kill "$pid" 2>/dev/null || true
    sleep 1
  done
  echo "❌ Tunnel gagal dengan scheme https maupun http. Cek:"
  echo "   - Domain Railway sudah benar & service gost-nya listening di port target yang sama dengan domain"
  echo "   - User/pass sama persis dengan yang di-set di Railway"
  echo "   - Log client: $CLIENTLOG"
  tail -n 20 "$CLIENTLOG" 2>/dev/null
  exit 4
}

cmd_stop() {
  local pid; pid=$(find_client_pid || true)
  if [ -n "${pid:-}" ]; then
    kill "$pid" 2>/dev/null || true; sleep 2
    kill -9 "$pid" 2>/dev/null || true
    echo "🛑 GOST client mati (pid $pid)."
  else
    echo "ℹ️  GOST client memang sudah mati."
  fi
  rm -f "$PIDFILE"
  remove_ff_policy
  remove_ff_prefs
  echo "ℹ️  Tutup Firefox sebelum stop/start proxy agar prefs tidak tertimpa sesi lama."
}

cmd_status() {
  load_env
  local pid; pid=$(find_client_pid || true)
  echo "Host upstream : ${PHOST:-<belum diset>} port=${PPORT:-443} scheme=${PSCHEME:-https}"
  if [ -n "${pid:-}" ]; then
    echo "Client GOST   : jalan (pid $pid, lokal 127.0.0.1:$LOCAL_PORT)"
    echo "example.com   : HTTP $(test_via_proxy https://example.com/)"
    echo "deb.debian.org: HTTP $(test_via_proxy https://deb.debian.org/)"
  else
    echo "Client GOST   : mati. Nyalakan: sudo $0 start <host> <user> <pass>"
  fi
}

case "${1:-status}" in
  start)   shift; cmd_start "$@" ;;
  stop)    cmd_stop ;;
  test)
    load_env; pid=$(find_client_pid || true)
    if [ -z "${pid:-}" ]; then echo "Client GOST belum jalan. Jalankan: sudo $0 start <host> <user> <pass>"; exit 1; fi
    echo "example.com   : HTTP $(test_via_proxy https://example.com/)"
    echo "google.com    : HTTP $(test_via_proxy https://www.google.com/)"
    echo "deb.debian.org: HTTP $(test_via_proxy https://deb.debian.org/)"
    ;;
  status)  cmd_status ;;
  *) echo "Pakai: sudo $0 start|stop|status|test [host user pass]"; exit 1 ;;
esac
