#!/bin/bash
# Pairing Chrome Remote Desktop headless di dalam chroot disk besar.
# Pakai kode BARU (sekali pakai, umur menit) dari https://remotedesktop.google.com/headless
# Contoh: sudo /mnt/bigdisk/pair-crd.sh '<kode-baru>' '<pin-6-digit>'
set -e
CODE="${1:?kode headless wajib diisi}"
PIN="${2:?pin 6 digit wajib diisi}"
[ -f /mnt/bigdisk/chroot-run.sh ] || { mountpoint -q /mnt/bigdisk || mount --bind /var/lib/docker/crd-big /mnt/bigdisk; }
exec /mnt/bigdisk/chroot-run.sh "su daytona -c \"DISPLAY= /opt/google/chrome-remote-desktop/start-host --code='$CODE' --redirect-url='https://remotedesktop.google.com/_/oauthredirect' --name=\$(hostname) --pin=$PIN --host-type=single-process\""
