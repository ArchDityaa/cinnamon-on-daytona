#!/bin/bash
# Restart Chrome Remote Desktop (single-process) + Cinnamon di chroot disk besar.
#
# Pakai biasa:
#   sudo /mnt/bigdisk/restart.sh
# Pairing ulang bila config/token wajib diganti (skrip akan mengarahkan ke sini
# dengan pesan WAJIB PAIRING ULANG bila start.sh mendeteksi masalah pairing):
#   sudo /mnt/bigdisk/restart.sh --repair '<KODE_BARU>' [pin]
#   - kode baru didapat SEKARANG dari https://remotedesktop.google.com/headless (umur ±menit)
#   - pin kosong = wajib diisi
set -u
[ "${EUID:-$(id -u)}" -eq 0 ] || exec sudo "$0" "$@"

BIG=/var/lib/docker/crd-big
DISK=/mnt/bigdisk
ROOT=$BIG/rootfs
CFGDIR=$ROOT/home/daytona/.config/chrome-remote-desktop
LOGDIR=$BIG/logs
LIFECYCLE=$LOGDIR/lifecycle.log
mkdir -p "$LOGDIR" "$BIG"
ts() { date '+%Y-%m-%d %H:%M:%S'; }
loglife() { echo "[$(ts)] restart.sh: $*" >> "$LIFECYCLE"; }

print_repair_help() {
  echo ""
  echo "❌ WAJIB PAIRING ULANG"
  echo ""
  echo "   Kode pairing baru wajib diambil langsung dari akun Google kamu:"
  echo "     1) Buka https://remotedesktop.google.com/headless (login Google kamu)"
  echo "     2) Salin kode Linux yang baru DENGAN SEGERA (berlaku ±menit)"
  echo "     3) Jalankan: sudo /mnt/bigdisk/restart.sh --repair '<KODE_BARU>' [pin]"
  echo "        (pin wajib diisi)"
  echo ""
}

MODE="${1:-normal}"
case "$MODE" in
  --repair)
    CODE="${2:-}"
    PIN="${3:-}"
    if [ -z "$CODE" ]; then
      print_repair_help
      loglife "restart.sh --repair tanpa kode -> diarahkan pairing ulang, exit 3"
      exit 3
    fi
    echo "🔧 Mode REPAIR: pairing ulang CRD (single-process), pin=${PIN}."
    loglife "restart.sh: mode repair dimulai"
    "$DISK/stop.sh" || true
    sleep 2

    # Backup config lama (jangan langsung hapus)
    stamp=$(date +%Y%m%d%H%M%S)
    for f in "$CFGDIR"/host#*.json; do
      [ -e "$f" ] && cp -a "$f" "$LOGDIR/backup-config-$stamp-$(basename "$f")" && echo "💾 Backup config lama: backup-config-$stamp-$(basename "$f")"
    done

    # Timestamp patokan untuk mendeteksi config baru setelah pairing
    pair_start=$(date +%s)
    echo "🔑 Pairing dengan kode baru..."
    timeout 120 "$DISK/pair-crd.sh" "$CODE" "$PIN" > "$LOGDIR/pairing-repair.log" 2>&1 < /dev/null || true
    # pair-crd.sh exit 1 adalah NORMAL bila registrasi sukses tapi systemctl start gagal;
    # keberhasilan ditentukan dari isi log + config baru, bukan exit code-nya.
    if grep -qiE 'Failed to exchange the authorization_code due to an OAuth error|OAuth error' "$LOGDIR/pairing-repair.log"; then
      echo "❌ Pairing DITOLAK Google: kode kemungkinan sudah kedaluwarsa/terpakai."
      echo "   Generate kode BARU di https://remotedesktop.google.com/headless lalu ulangi perintah ini dengan cepat."
      echo "   Log: $LOGDIR/pairing-repair.log"
      loglife "restart.sh: repair gagal OAuth (kode expired?)"
      exit 3
    fi
    newcfg=""
    for f in "$CFGDIR"/host#*.json; do
      [ -e "$f" ] || continue
      mt=$(stat -c%Y "$f" 2>/dev/null || echo 0)
      [ "$mt" -ge "$pair_start" ] && newcfg="$f"
    done
    if [ -z "${newcfg:-}" ]; then
      echo "❌ Pairing tidak menghasilkan config baru. Cek log: $LOGDIR/pairing-repair.log"
      tail -n 15 "$LOGDIR/pairing-repair.log" 2>/dev/null
      loglife "restart.sh: repair gagal, tidak ada config baru"
      exit 3
    fi
    echo "✅ Pairing ulang berhasil, config baru: $(basename "$newcfg")"
    loglife "restart.sh: repair pairing sukses ($(basename "$newcfg"))"
    echo "🚀 Menyalakan host..."
    exec "$DISK/start.sh"
    ;;
  normal|start|restart|"")
    echo "🔄 Restart Chrome Remote Desktop..."
    loglife "restart.sh: restart normal"
    "$DISK/stop.sh" || { echo "❌ stop.sh gagal, restart dibatalkan."; exit 4; }
    sleep 2
    exec "$DISK/start.sh"
    ;;
  -h|--help)
    echo "Pakai: sudo $0 [--repair '<kode-baru>' [pin]]"
    echo "  tanpa argumen : stop lalu start CRD"
    echo "  --repair      : pairing ulang (butuh kode baru dari remotedesktop.google.com/headless), pin wajib diisi"
    exit 0
    ;;
  *)
    echo "Argumen tidak dikenal: $MODE (pakai --help)"
    exit 1
    ;;
esac
