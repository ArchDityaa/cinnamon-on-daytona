#!/bin/bash
# Start Chrome Remote Desktop (single-process, headless) + Cinnamon di chroot disk besar.
# Exit codes: 0=berhasil, 2=sudah berjalan, 3=wajib pairing ulang, 4=gagal start/instalasi rusak
set -u
[ "${EUID:-$(id -u)}" -eq 0 ] || exec sudo "$0" "$@"

BIG=/var/lib/docker/crd-big
DISK=/mnt/bigdisk
ROOT=$BIG/rootfs
CFGDIR=$ROOT/home/daytona/.config/chrome-remote-desktop
LOGDIR=$BIG/logs
HOSTLOG=$LOGDIR/crd-host.log
PIDFILE=$LOGDIR/crd.pid
LIFECYCLE=$LOGDIR/lifecycle.log
mkdir -p "$LOGDIR" "$BIG"
exec 200>>"$LOGDIR/crd-lifecycle.lock"
flock -n 200 || { echo "❌ Skrip CRD lain sedang berjalan (lock aktif). Coba lagi nanti."; exit 1; }

ts() { date '+%Y-%m-%d %H:%M:%S'; }
loglife() { echo "[$(ts)] start.sh: $*" >> "$LIFECYCLE"; }

find_wrapper_pid() {
  local p=""
  if [ -f "$PIDFILE" ]; then
    p=$(cat "$PIDFILE" 2>/dev/null || true)
    if [ -n "${p:-}" ] && [ -d "/proc/$p" ] && tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q -- '--child-process'; then
      echo "$p"; return 0
    fi
  fi
  p=$(pgrep -f 'chrome-remote-desktop --child-process' 2>/dev/null | head -n 1 || true)
  [ -n "${p:-}" ] && echo "$p"
}

need_repair() {
  local reason="$1"
  loglife "WAJIB PAIRING ULANG: $reason"
  echo ""
  echo "❌ WAJIB PAIRING ULANG: $reason"
  echo ""
  echo "   Config pairing Chrome Remote Desktop tidak bisa dipakai. Host TIDAK dinyalakan."
  echo "   Cara pairing ulang (butuh kode baru dari akun Google kamu, berlaku ±menit):"
  echo "     1) Buka https://remotedesktop.google.com/headless (login Google kamu)"
  echo "     2) Salin kode Linux yang baru DENGAN SEGERA"
  echo "     3) Jalankan: sudo /mnt/bigdisk/restart.sh --repair '<KODE_BARU>' [pin]"
  echo "        (pin wajib diisi)"
  echo ""
  exit 3
}

CFG_FOUND=""
check_pairing() {
  # PENTING: fungsi ini dipanggil langsung (bukan $(...)) supaya exit di need_repair
  # benar-benar menghentikan skrip utama, bukan hanya subshell.
  local cfg
  cfg=$(ls -t "$CFGDIR"/host#*.json 2>/dev/null | head -n 1 || true)
  if [ -z "${cfg:-}" ]; then
    need_repair "config host#*.json tidak ditemukan di $CFGDIR"
  fi
  # Validasi JSON + field wajib (pakai python3 host untuk membaca file di rootfs)
  if ! python3 - "$cfg" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1]))
required = ['host_id', 'oauth_refresh_token', 'private_key', 'host_secret_hash', 'host_name']
missing = [k for k in required if not d.get(k)]
sys.exit(1 if missing else 0)
PY
  then
    cp -a "$cfg" "$LOGDIR/backup-config-$(date +%Y%m%d%H%M%S).json" 2>/dev/null || true
    need_repair "config $cfg rusak atau tidak lengkap (backup disimpan di $LOGDIR/)"
  fi
  CFG_FOUND="$cfg"
}

# --- Sudah jalan? (idempotent, jangan dobel) ---
if wpid=$(find_wrapper_pid) && [ -n "${wpid:-}" ]; then
  echo "ℹ️  Chrome Remote Desktop SUDAH berjalan (wrapper pid $wpid) — tidak dinyalakan ulang."
  loglife "start.sh: sudah berjalan (pid $wpid), exit 2"
  exit 2
fi

# --- Preflight pairing SEBELUM menyalakan apa pun ---
check_pairing
CFG="$CFG_FOUND"
echo "✅ Config pairing ditemukan: $(basename "$CFG")"
[ -x "$ROOT/usr/bin/cinnamon-session" ] || { echo "❌ Instalasi rusak: cinnamon-session tidak ada di rootfs."; loglife "start.sh: cinnamon-session hilang"; exit 4; }
[ -x "$ROOT/opt/google/chrome-remote-desktop/chrome-remote-desktop" ] || { echo "❌ Instalasi rusak: binary CRD tidak ada di rootfs."; loglife "start.sh: binary CRD hilang"; exit 4; }

# --- Siapkan mount disk besar + chroot ---
mountpoint -q "$DISK" || mount --bind "$BIG" "$DISK"
mkdir -p "$ROOT/dev/pts" "$ROOT/dev/shm" "$ROOT/tmp/.X11-unix" "$ROOT/tmp/.ICE-unix" \
         "$ROOT/run/user/1001" "$ROOT/run/dbus" "$LOGDIR"
chown 1001:1001 "$ROOT/run/user/1001" 2>/dev/null || true
chmod 700 "$ROOT/run/user/1001" 2>/dev/null || true
chmod 1777 "$ROOT/tmp/.X11-unix" "$ROOT/tmp/.ICE-unix" "$ROOT/tmp" 2>/dev/null || true
for d in null zero full random urandom tty; do
  mountpoint -q "$ROOT/dev/$d" || { touch "$ROOT/dev/$d"; mount --bind "/dev/$d" "$ROOT/dev/$d"; }
done
# devpts khusus: bind /dev/pts dari sysbox tidak memuat ptmx (gnome-terminal mati tanpa ini)
if [ ! -e "$ROOT/dev/pts/ptmx" ]; then
  umount "$ROOT/dev/pts" 2>/dev/null || true
  mount -t devpts -o ptmxmode=666,mode=620 devpts "$ROOT/dev/pts" 2>/dev/null || mount --bind /dev/pts "$ROOT/dev/pts" || true
fi
if ! mountpoint -q "$ROOT/dev/shm"; then
  mount -t tmpfs -o size=2G,mode=1777 tmpfs "$ROOT/dev/shm" || true
else
  shm_mb=$(df -BM "$ROOT/dev/shm" 2>/dev/null | tail -n 1 | awk '{print $2}' | tr -d 'M')
  [ "${shm_mb:-0}" -lt 1024 ] && mount -t tmpfs -o size=2G,mode=1777 tmpfs "$ROOT/dev/shm" || true
fi
umount "$ROOT/proc" 2>/dev/null || true
mount -t proc proc "$ROOT/proc" 2>/dev/null || mount --bind /proc "$ROOT/proc" || true
mountpoint -q "$ROOT/sys" || mount -t sysfs sysfs "$ROOT/sys" 2>/dev/null || mount --bind /sys "$ROOT/sys" || true
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf" 2>/dev/null || true
# Locale en_US.UTF-8 wajib ada: sesi CRD membawa LC_ALL=en_US.UTF-8, dan
# gnome-terminal-server langsung mati (status 9) bila locale itu tidak ter-generate.
if ! chroot "$ROOT" locale -a 2>/dev/null | grep -qi '^en_US\.utf'; then
  chroot "$ROOT" /usr/bin/env LC_ALL=C.UTF-8 /bin/bash -c 'localedef -i en_US -f UTF-8 en_US.UTF-8' 2>/dev/null || true
fi
hostname > "$ROOT/etc/hostname" 2>/dev/null || true
grep -q "$(hostname)" "$ROOT/etc/hosts" 2>/dev/null || echo "127.0.1.1 $(hostname)" >> "$ROOT/etc/hosts"

# --- Bersihkan Xorg :20 yatim dari crash sebelumnya ---
for p in $(pgrep -x Xorg 2>/dev/null || true); do
  if tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q ':20'; then
    echo "🧹 Membersihkan Xorg :20 yatim (pid $p)..."
    kill "$p" 2>/dev/null || true
  fi
done
sleep 1
for f in "$ROOT/tmp/.X20-lock" "$ROOT/tmp/.X11-unix/X20"; do
  [ -e "$f" ] && rm -f "$f"
done

# --- System bus (wajib untuk cinnamon-session) ---
chroot "$ROOT" /usr/bin/env LC_ALL=C.UTF-8 LANG=C.UTF-8 /bin/bash -c '
  export LC_ALL=C.UTF-8 LANG=C.UTF-8
  mkdir -p /run/dbus /run/user/1001; chown messagebus:root /run/dbus 2>/dev/null; chmod 755 /run/dbus
  chown daytona:daytona /run/user/1001; chmod 700 /run/user/1001
  dbus-send --system --dest=org.freedesktop.DBus --type=method_call --print-reply /org/freedesktop/DBus org.freedesktop.DBus.ListNames >/dev/null 2>&1 || { rm -f /run/dbus/system_bus_socket; dbus-daemon --system --fork; }
' || true

# --- Rotasi log besar ---
if [ -f "$HOSTLOG" ] && [ "$(stat -c%s "$HOSTLOG" 2>/dev/null || echo 0)" -gt 52428800 ]; then
  mv "$HOSTLOG" "$HOSTLOG.1"; touch "$HOSTLOG"
fi
touch "$HOSTLOG"
log_offset=$(stat -c%s "$HOSTLOG")

loglife "start.sh: launching host (config $(basename "$CFG"))"
echo "🚀 Menyalakan Chrome Remote Desktop + Cinnamon..."
setsid chroot "$ROOT" /bin/bash -c '
  exec su daytona -c "export HOME=/home/daytona USER=daytona LOGNAME=daytona DISPLAY= XDG_RUNTIME_DIR=/run/user/1001 XDG_SESSION_CLASS=user XDG_SESSION_TYPE=x11 LANG=C.UTF-8 LC_ALL=C.UTF-8 PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; exec /opt/google/chrome-remote-desktop/chrome-remote-desktop --start --new-session"
' >>"$HOSTLOG" 2>&1 < /dev/null 200>&- &
launcher=$!

# --- Healthcheck s/d 30 detik ---
ready=""
for i in $(seq 1 30); do
  sleep 1
  wpid=$(find_wrapper_pid || true)
  if [ -z "${wpid:-}" ]; then
    kill -0 "$launcher" 2>/dev/null || break
    continue
  fi
  xorg_pid=$(pgrep -x Xorg 2>/dev/null | head -n 1 || true)
  sess_pid=$(pgrep -f 'cinnamon-session-binary' 2>/dev/null | head -n 1 || true)
  if [ -n "${xorg_pid:-}" ] && [ -n "${sess_pid:-}" ] && tail -c "+$((log_offset + 1))" "$HOSTLOG" 2>/dev/null | grep -q 'Host ready to receive connections'; then
    ready=1; break
  fi
  # Handler: token/oauth ditolak Google saat start -> wajib pairing ulang
  if tail -c "+$((log_offset + 1))" "$HOSTLOG" 2>/dev/null | grep -qiE 'OAuth error|Failed to exchange the authorization_code|token.*(expired|revoked|invalid)|401 Unauthorized'; then
    break
  fi
done

if [ -n "${ready:-}" ]; then
  echo "$wpid" > "$PIDFILE"
  echo "✅ Chrome Remote Desktop BERHASIL jalan (wrapper pid $wpid, Xorg pid $xorg_pid)"
  echo "   Connect di https://remotedesktop.google.com/access dengan PIN kamu."
  loglife "start.sh: berhasil (wrapper $wpid, xorg $xorg_pid)"
  exit 0
fi

echo "❌ Gagal start dalam 30 detik. Berikut akhir log host:"
tail -n 20 "$HOSTLOG" 2>/dev/null
echo "   Log lengkap: $HOSTLOG"
loglife "start.sh: GAGAL start"
if tail -c "+$((log_offset + 1))" "$HOSTLOG" 2>/dev/null | grep -qiE 'OAuth error|Failed to exchange the authorization_code|token.*(expired|revoked|invalid)|401 Unauthorized'; then
  need_repair "token pairing ditolak Google (kemungkinan device dihapus / token dicabut)"
fi
exit 4
