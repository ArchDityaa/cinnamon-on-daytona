#!/bin/bash
# Stop Chrome Remote Desktop (single-process) + sesi Cinnamon di chroot disk besar.
# Graceful pakai perintah resmi CRD (--stop), fallback SIGTERM/SIGKILL tertarget.
# System-bus dbus SENGAJA dibiarkan hidup (dipakai bersama, di-restart murah oleh start.sh).
# Exit codes: 0=berhasil/sudah berhenti, 4=gagal mematikan sebagian proses
set -u
[ "${EUID:-$(id -u)}" -eq 0 ] || exec sudo "$0" "$@"

BIG=/var/lib/docker/crd-big
DISK=/mnt/bigdisk
ROOT=$BIG/rootfs
LOGDIR=$BIG/logs
PIDFILE=$LOGDIR/crd.pid
LIFECYCLE=$LOGDIR/lifecycle.log
mkdir -p "$LOGDIR" "$BIG"
exec 200>>"$LOGDIR/crd-lifecycle.lock"
flock -n 200 || { echo "❌ Skrip CRD lain sedang berjalan (lock aktif). Coba lagi nanti."; exit 1; }

ts() { date '+%Y-%m-%d %H:%M:%S'; }
loglife() { echo "[$(ts)] stop.sh: $*" >> "$LIFECYCLE"; }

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

xorg20_pid() {
  local p
  for p in $(pgrep -x Xorg 2>/dev/null || true); do
    if tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q ':20'; then echo "$p"; return 0; fi
  done
  return 1
}

ensure_mounts_min() {
  mountpoint -q "$DISK" || mount --bind "$BIG" "$DISK" 2>/dev/null || return 0
  mkdir -p "$ROOT/dev/pts" "$ROOT/dev/shm" "$ROOT/run/user/1001" 2>/dev/null || true
  for d in null zero full random urandom tty; do
    mountpoint -q "$ROOT/dev/$d" || { touch "$ROOT/dev/$d" 2>/dev/null; mount --bind "/dev/$d" "$ROOT/dev/$d" 2>/dev/null || true; }
  done
  if [ ! -e "$ROOT/dev/pts/ptmx" ]; then
    umount "$ROOT/dev/pts" 2>/dev/null || true
    mount -t devpts -o ptmxmode=666,mode=620 devpts "$ROOT/dev/pts" 2>/dev/null || mount --bind /dev/pts "$ROOT/dev/pts" 2>/dev/null || true
  fi
  mountpoint -q "$ROOT/dev/shm" || mount -t tmpfs -o size=2G,mode=1777 tmpfs "$ROOT/dev/shm" 2>/dev/null || true
  mountpoint -q "$ROOT/proc" || mount -t proc proc "$ROOT/proc" 2>/dev/null || true
  chown 1001:1001 "$ROOT/run/user/1001" 2>/dev/null || true
  chmod 700 "$ROOT/run/user/1001" 2>/dev/null || true
}

kill_pattern() {
  # kill_pattern <sinyal> <substring-cmdline-yang-wajib-cocok>
  # Pengaman: jangan pernah sinyalkan ancestor stop.sh (sudo/restart/shell pemanggil)
  # maupun proses dalam process-group stop.sh sendiri. Target CRD yang sah selalu
  # punya session/process-group sendiri karena diluncurkan via setsid.
  local sig="$1" pat="$2" p anc pgid mypgid
  mypgid=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')
  for p in $(pgrep -f "$pat" 2>/dev/null || true); do
    [ "$p" = "$$" ] && continue
    pgid=$(ps -o pgid= -p "$p" 2>/dev/null | tr -d ' ')
    [ -n "${mypgid:-}" ] && [ "$pgid" = "$mypgid" ] && continue
    anc="$$"; is_ancestor=0
    while [ "$anc" -gt 1 ] 2>/dev/null; do
      [ "$anc" = "$p" ] && is_ancestor=1 && break
      anc=$(ps -o ppid= -p "$anc" 2>/dev/null | tr -d ' ')
      [ -z "${anc:-}" ] && break
    done
    [ "$is_ancestor" = "1" ] && continue
    if tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -qF "$pat"; then
      kill -"$sig" "$p" 2>/dev/null || true
    fi
  done
}

wpid=$(find_wrapper_pid || true)
xpid=$(xorg20_pid || true)

if [ -z "${wpid:-}" ] && [ -z "${xpid:-}" ]; then
  echo "ℹ️  Chrome Remote Desktop memang sudah berhenti."
  loglife "stop.sh: sudah berhenti (no-op)"
  rm -f "$PIDFILE"
  exit 0
fi

echo "🛑 Menghentikan Chrome Remote Desktop (wrapper pid ${wpid:-tidak ditemukan}, Xorg ${xpid:-tidak ada})..."
loglife "stop.sh: mulai menghentikan (wrapper=${wpid:-none} xorg=${xpid:-none})"

# --- 1) Graceful: perintah resmi CRD --stop (ExecStop dari unit systemd-nya) ---
ensure_mounts_min
if [ -d "$ROOT" ]; then
  setsid timeout 20 chroot "$ROOT" /bin/bash -c '
    exec su daytona -c "export HOME=/home/daytona USER=daytona LOGNAME=daytona DISPLAY= XDG_RUNTIME_DIR=/run/user/1001 XDG_SESSION_CLASS=user XDG_SESSION_TYPE=x11 LANG=C.UTF-8 PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin; exec /opt/google/chrome-remote-desktop/chrome-remote-desktop --stop"
  ' >>"$LOGDIR/crd-host.log" 2>&1 < /dev/null 200>&- || true
fi
for i in $(seq 1 15); do
  sleep 1
  wpid=$(find_wrapper_pid || true)
  xpid=$(xorg20_pid || true)
  [ -z "${wpid:-}" ] && [ -z "${xpid:-}" ] && break
done

# --- 2) Fallback SIGTERM tertarget (hanya proses CRD/sesi ini) ---
wpid=$(find_wrapper_pid || true)
if [ -n "${wpid:-}" ] || [ -n "$(xorg20_pid || true)" ] || [ -n "$(pgrep -f 'cinnamon-session-binary' 2>/dev/null | head -n 1 || true)" ]; then
  echo "⏳ --stop graceful belum mematikan semua, SIGTERM tertarget..."
  kill_pattern TERM 'cinnamon-session-binary'
  kill_pattern TERM 'chrome-remote-desktop-host --host-config=-'
  [ -n "${wpid:-}" ] && kill -TERM "$wpid" 2>/dev/null || true
  xpid=$(xorg20_pid || true); [ -n "${xpid:-}" ] && kill -TERM "$xpid" 2>/dev/null || true
  for i in $(seq 1 8); do
    sleep 1
    wpid=$(find_wrapper_pid || true); xpid=$(xorg20_pid || true)
    [ -z "${wpid:-}" ] && [ -z "${xpid:-}" ] && break
  done
fi

# --- 3) Terakhir: SIGKILL tertarget ---
wpid=$(find_wrapper_pid || true)
xpid=$(xorg20_pid || true)
if [ -n "${wpid:-}" ] || [ -n "${xpid:-}" ] || [ -n "$(pgrep -f 'cinnamon-session-binary' 2>/dev/null | head -n 1 || true)" ]; then
  echo "🔪 SIGKILL proses CRD yang tersisa..."
  kill_pattern KILL 'cinnamon-session-binary'
  kill_pattern KILL 'chrome-remote-desktop-host --host-config=-'
  [ -n "${wpid:-}" ] && kill -KILL "$wpid" 2>/dev/null || true
  [ -n "${xpid:-}" ] && kill -KILL "$xpid" 2>/dev/null || true
  sleep 2
fi

# --- Verifikasi + bersih-bersih stale ---
# dbus-launch --exit-with-session bisa terlambat keluar beberapa detik setelah
# wrapper/Xorg mati, jadi tunggu sampai benar-benar hilang sebelum menyimpulkan.
for i in $(seq 1 8); do
  wpid=$(find_wrapper_pid || true)
  xpid=$(xorg20_pid || true)
  sess=$(pgrep -f 'cinnamon-session-binary' 2>/dev/null | head -n 1 || true)
  [ -z "${wpid:-}" ] && [ -z "${xpid:-}" ] && [ -z "${sess:-}" ] && break
  sleep 1
done
wpid=$(find_wrapper_pid || true)
xpid=$(xorg20_pid || true)
sess=$(pgrep -f 'cinnamon-session-binary' 2>/dev/null | head -n 1 || true)
if [ -n "${wpid:-}" ] || [ -n "${xpid:-}" ] || [ -n "${sess:-}" ]; then
  echo "❌ Masih ada proses tersisa (wrapper=${wpid:-none} xorg=${xpid:-none} sesi=${sess:-none})."
  loglife "stop.sh: GAGAL, proses tersisa wrapper=${wpid:-none} xorg=${xpid:-none} sesi=${sess:-none}"
  exit 4
fi

rm -f "$PIDFILE"
if [ -e "$ROOT/tmp/.X20-lock" ]; then
  lpid=$(head -n 1 "$ROOT/tmp/.X20-lock" 2>/dev/null | tr -d ' ')
  [ -n "${lpid:-}" ] && kill -0 "$lpid" 2>/dev/null || rm -f "$ROOT/tmp/.X20-lock" "$ROOT/tmp/.X11-unix/X20"
fi
echo "✅ Chrome Remote Desktop berhenti total."
loglife "stop.sh: berhenti total"
exit 0
