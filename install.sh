#!/bin/bash
# ============================================================================
# Cinnamon-on-Daytona — installer satu perintah
#
# Dari sandbox Daytona kosong sampai: Cinnamon full jalan via Chrome Remote
# Desktop (headless, single-process) + terminal berfungsi.
# Browsing bebas via tunnel Railway/GOST bersifat opsional (lihat README
# bagian 6) — jalankan `proxy.sh start ...` setelah installer selesai.
#
# Pakai:
#   git clone https://github.com/ArchDityaa/cinnamon-on-daytona.git
#   cd cinnamon-on-daytona
#   sudo ./install.sh                # interaktif (pairing di akhir)
#   sudo ./install.sh --dry-run      # lihat rencana + deteksi disk, tanpa mengubah apa pun
#   sudo ./install.sh --skip-pairing --pin 123456
#
# Opsi:
#   --user <nama>      user dalam rootfs        (default: daytona)
#   --pin <6+ digit>   PIN CRD + password user   (default: ditanya interaktif)
#   --big-dir <path>   direktori di disk besar   (default: autodetect)
#   --skip-pairing     jangan pairing sekarang (pakai restart.sh --repair nanti)
#   --no-gost          jangan unduh binary GOST  (proxy tunnel dilewati)
#   --dry-run          cetak rencana saja
#
# Keamanan: JANGAN PERNAH format /dev/sd* apa pun. Installer ini hanya memakai
# direktori di filesystem yang sudah ter-mount (disk besar terdeteksi), dan
# menolak melanjutkan bila kandidatnya adalah overlay root.
# ============================================================================
set -u
USER_NAME="daytona"
PIN=""
BIG_DIR=""
SKIP_PAIRING=0
NO_GOST=0
DRY_RUN=0

while [ $# -gt 0 ]; do
  case "$1" in
    --user) USER_NAME="${2:?--user butuh nilai}"; shift 2 ;;
    --pin) PIN="${2:?--pin butuh nilai}"; shift 2 ;;
    --big-dir) BIG_DIR="${2:?--big-dir butuh nilai}"; shift 2 ;;
    --skip-pairing) SKIP_PAIRING=1; shift ;;
    --no-gost) NO_GOST=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "Opsi tidak dikenal: $1 (pakai --help)"; exit 1 ;;
  esac
done

[ "${EUID:-$(id -u)}" -eq 0 ] || exec sudo "$0" "$@"
SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
log() { echo "==> $*"; }
run() { if [ "$DRY_RUN" = "1" ]; then echo "  [dry-run] $*"; else eval "$*"; fi; }

# ---------- 1) Deteksi disk besar ----------
detect_big_parent() {
  # Kandidat: direktori di filesystem non-overlay terbesar (>50 GB).
  # Di sandbox Daytona kandidatnya /var/lib/docker (mpatha 4 TB).
  local cand size fstype best="" bestsize=0
  for cand in /var/lib/docker /var/lib/buildkit /mnt /srv /data /home; do
    [ -d "$cand" ] || continue
    fstype=$(df -T "$cand" 2>/dev/null | awk 'NR==2{print $2}')
    [ "$fstype" = "overlay" ] && continue
    size=$(df -B1 "$cand" 2>/dev/null | awk 'NR==2{print $2}')
    case "${size:-}" in ''|*[!0-9]*) continue ;; esac
    if [ "$size" -gt "$bestsize" ]; then bestsize=$size; best=$cand; fi
  done
  if [ "$bestsize" -gt 53687091200 ]; then echo "$best"; return 0; fi
  return 1
}
if [ -z "$BIG_DIR" ]; then
  CAND=$(detect_big_parent || true)
  if [ -n "${CAND:-}" ]; then
    BIG_DIR="$CAND/crd-big"
  else
    echo "❌ Tidak menemukan disk besar yang aman (>50 GB, bukan overlay root)."
    echo "   Sebutkan sendiri: sudo $0 --big-dir /path/ke/direktori/besar"
    exit 1
  fi
fi
BIG="$BIG_DIR"
ROOT="$BIG/rootfs"
log "Disk besar terdeteksi: BIG=$BIG"
df -h "$BIG" 2>/dev/null | tail -n 1 || true

if [ "$DRY_RUN" = "1" ]; then
  cat <<PLAN
  [dry-run] mkdir -p $BIG/rootfs $BIG/logs ; mount --bind $BIG /mnt/bigdisk
  [dry-run] apt-get install -y debootstrap wget curl gnupg ca-certificates
  [dry-run] debootstrap trixie $ROOT (bila belum ada Cinnamon)
  [dry-run] salin scripts/*.sh ke $BIG/ (sesuaikan path BIG bila perlu)
  [dry-run] di chroot: install cinnamon-desktop-environment + chrome-remote-desktop,
            user $USER_NAME, locale en_US.UTF-8, file sesi CRD
  [dry-run] unduh GOST 3.3.3 ke rootfs /opt/gost (kecuali --no-gost)
  [dry-run] pairing CRD single-process (kecuali --skip-pairing / config sudah ada), lalu start.sh
PLAN
  exit 0
fi

# ---------- 2) Siapkan big disk + host deps ----------
mkdir -p "$BIG/rootfs" "$BIG/logs" /mnt/bigdisk
mountpoint -q /mnt/bigdisk || mount --bind "$BIG" /mnt/bigdisk
log "apt-get update + host deps (debootstrap, wget, curl, gnupg)…"
apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
  debootstrap wget curl gnupg ca-certificates || { echo "❌ apt gagal di host. Cek koneksi."; exit 1; }

# ---------- 3) Salin skrip operasional ----------
log "Menyalin skrip operasional ke $BIG/ …"
for s in start.sh stop.sh restart.sh proxy.sh chroot-run.sh pair-crd.sh run-crd.sh; do
  if [ -f "$SRC_DIR/scripts/$s" ]; then
    sed "s|^BIG=/var/lib/docker/crd-big|BIG=$BIG|" "$SRC_DIR/scripts/$s" > "$BIG/$s"
    chmod +x "$BIG/$s"
  else
    echo "⚠️  scripts/$s tidak ditemukan di repo — dilewati."
  fi
done

# ---------- 4) Rootfs: debootstrap bila belum ada Cinnamon ----------
if [ -x "$ROOT/usr/bin/cinnamon-session" ]; then
  log "Rootfs sudah berisi Cinnamon — debootstrap & install paket dilewati (mode resume)."
  SKIP_PKGS=1
else
  SKIP_PKGS=0
  log "debootstrap Debian trixie (minbase) ke $ROOT …"
  debootstrap --variant=minbase --arch=amd64 trixie "$ROOT" http://deb.debian.org/debian > "$BIG/logs/debootstrap.log" 2>&1 \
    || { echo "❌ debootstrap gagal, lihat $BIG/logs/debootstrap.log"; exit 1; }
  cp /etc/apt/sources.list.d/debian.sources "$ROOT/etc/apt/sources.list.d/debian.sources" 2>/dev/null || true
  rm -f "$ROOT/etc/apt/sources.list"
fi

# ---------- 5) Isi rootfs di dalam chroot ----------
if [ "$SKIP_PKGS" = "0" ]; then
  log "Install Cinnamon full + CRD di chroot (ini bagian terlama, ±5-10 menit)…"
  "$BIG/chroot-run.sh" '
    echo "lightdm shared/default-display-manager select lightdm" | debconf-set-selections
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y \
      cinnamon-desktop-environment lightdm sudo wget curl gnupg ca-certificates \
      dbus-x11 x11-xserver-utils locales tzdata fonts-noto-core \
      pipewire pipewire-pulse > /var/log/apt-cinnamon.log 2>&1
    echo "apt-cinnamon-exit:$?"
    dpkg --configure -a >> /var/log/apt-cinnamon.log 2>&1
    wget -q -O /tmp/chrome-remote-desktop_current_amd64.deb \
      https://dl.google.com/linux/direct/chrome-remote-desktop_current_amd64.deb
    apt-get install -y /tmp/chrome-remote-desktop_current_amd64.deb pipewire pipewire-pulse \
      > /var/log/apt-crd.log 2>&1
    echo "apt-crd-exit:$?"
  ' || { echo "❌ Install di chroot gagal. Cek $ROOT/var/log/apt-*.log"; exit 1; }
fi

log "User $USER_NAME + sudoers + locale + file sesi…"
"$BIG/chroot-run.sh" "
  getent group $USER_NAME >/dev/null || groupadd -g 1001 $USER_NAME
  id $USER_NAME >/dev/null 2>&1 || useradd -m -u 1001 -g 1001 -G sudo -s /bin/bash $USER_NAME
  echo '$USER_NAME ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/$USER_NAME-nopasswd; chmod 440 /etc/sudoers.d/$USER_NAME-nopasswd
  localedef -i en_US -f UTF-8 en_US.UTF-8 2>/dev/null || true
  printf '#!/bin/sh\nexport XDG_SESSION_TYPE=x11\nexport DESKTOP_SESSION=cinnamon\nexport XDG_CURRENT_DESKTOP=X-Cinnamon\nexport LIBGL_ALWAYS_SOFTWARE=1\nexec /usr/bin/cinnamon-session\n' > /etc/chrome-remote-desktop-session
  chmod +x /etc/chrome-remote-desktop-session
  mkdir -p /home/$USER_NAME/.config/autostart
  printf '[Desktop Entry]\nType=Application\nName=Cinnamon-on-Daytona settings\nExec=sh -c \"gsettings set org.cinnamon.desktop.screensaver lock-enabled false; gsettings set org.cinnamon.desktop.session idle-delay 0\"\nHidden=false\n' > /home/$USER_NAME/.config/autostart/cinnamon-on-daytona-settings.desktop
  chown -R $USER_NAME:$USER_NAME /home/$USER_NAME/.config/autostart
"

# ---------- 6) GOST binary (opsional, untuk tunnel proxy) ----------
if [ "$NO_GOST" = "0" ]; then
  log "Unduh GOST 3.3.3 ke rootfs /opt/gost …"
  mkdir -p "$ROOT/opt/gost"
  curl -sSL -m 180 -o "$ROOT/opt/gost/gost.tar.gz" \
    https://github.com/go-gost/gost/releases/download/v3.3.3/gost_3.3.3_linux_amd64.tar.gz \
    && tar -xzf "$ROOT/opt/gost/gost.tar.gz" -C "$ROOT/opt/gost" gost \
    && chmod +x "$ROOT/opt/gost/gost" && rm -f "$ROOT/opt/gost/gost.tar.gz" \
    && echo "✅ GOST terpasang: $("$ROOT/opt/gost/gost" -V 2>/dev/null | head -n1)" \
    || echo "⚠️  Unduh GOST gagal (tunnel proxy dilewati; pasang manual nanti dari README)."
fi

# ---------- 7) Password user + pairing ----------
if [ -z "$PIN" ]; then
  if [ -t 0 ]; then
    read -rsp "PIN CRD + password user $USER_NAME (6+ digit, tersembunyi): " PIN; echo
  else
    PIN="123456"; echo "ℹ️  stdin bukan terminal — PIN default 123456 dipakai. GANTI setelah pairing."
  fi
fi
"$BIG/chroot-run.sh" "echo '$USER_NAME:$PIN' | chpasswd && echo password-user-diset"

CFG_EXISTS=$(ls "$ROOT/home/$USER_NAME/.config/chrome-remote-desktop"/host#*.json 2>/dev/null | head -n1 || true)
if [ "$SKIP_PAIRING" = "1" ]; then
  log "Pairing dilewati (--skip-pairing). Nanti: sudo $BIG/restart.sh --repair <KODE> <PIN>"
elif [ -n "${CFG_EXISTS:-}" ]; then
  log "Config CRD sudah ada ($(basename "$CFG_EXISTS")) — pairing dilewati."
else
  echo ""
  echo "🔑 PAIRING CHROME REMOTE DESKTOP"
  echo "   1) Dari browser di perangkatmu buka: https://remotedesktop.google.com/headless"
  echo "   2) Salin perintah Linux-nya, ambil bagian --code=\"...\"-nya saja"
  echo "   3) Tempel kodenya di bawah ini SEGERA (berlaku ±menit)"
  read -rp "   Kode pairing: " CODE
  if [ -z "${CODE:-}" ]; then
    echo "ℹ️  Kode kosong — pairing dilewati. Nanti: sudo $BIG/restart.sh --repair <KODE> <PIN>"
  else
    timeout 120 "$BIG/pair-crd.sh" "$CODE" "$PIN" > "$BIG/logs/pairing-install.log" 2>&1 || true
    if ls "$ROOT/home/$USER_NAME/.config/chrome-remote-desktop"/host#*.json >/dev/null 2>&1; then
      echo "✅ Pairing teregistrasi (config ditemukan)."
    else
      echo "❌ Pairing belum menghasilkan config. Cek $BIG/logs/pairing-install.log"
      echo "   Kode kemungkinan kedaluwarsa — ulangi dengan: sudo $BIG/restart.sh --repair <KODE_BARU> <PIN>"
      exit 3
    fi
  fi
fi

# ---------- 8) Start + selesai ----------
log "Menyalakan CRD (start.sh)…"
"$BIG/start.sh" || { echo "❌ start.sh gagal. Log: $BIG/logs/crd-host.log (pairing mungkin belum selesai)"; exit 4; }

cat <<EOF

========================================================================
✅ SELESAI — Cinnamon-on-Daytona jalan.

Connect : https://remotedesktop.google.com/access
Device  : $(hostname)
PIN CRD : (yang kamu masukkan di atas)
Password unlock layar: sama dengan PIN

Kontrol harian:
  sudo $BIG/start.sh | stop.sh | restart.sh
  sudo $BIG/restart.sh --repair <KODE> <PIN>   # bila wajib pairing ulang

Browsing bebas (opsional, butuh server GOST di Railway — lihat README bagian 6):
  sudo $BIG/proxy.sh start <host.up.railway.app> <user> <password>
========================================================================
EOF
