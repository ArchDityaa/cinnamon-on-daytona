#!/bin/bash
set -e
ROOT=/mnt/bigdisk/rootfs
mountpoint -q /mnt/bigdisk || mount --bind /var/lib/docker/crd-big /mnt/bigdisk
mkdir -p "$ROOT/dev/pts" "$ROOT/dev/shm" "$ROOT/tmp" "$ROOT/run/user/1001"
chown 1001:1001 "$ROOT/run/user/1001" 2>/dev/null || true
chmod 700 "$ROOT/run/user/1001" 2>/dev/null || true
for d in null zero full random urandom tty; do
  mountpoint -q "$ROOT/dev/$d" || { touch "$ROOT/dev/$d"; mount --bind /dev/$d "$ROOT/dev/$d"; }
done
if [ ! -e "$ROOT/dev/pts/ptmx" ]; then
  umount "$ROOT/dev/pts" 2>/dev/null || true
  mount -t devpts -o ptmxmode=666,mode=620 devpts "$ROOT/dev/pts" 2>/dev/null || mount --bind /dev/pts "$ROOT/dev/pts" || true
fi
mount -t tmpfs -o size=2G,mode=1777 tmpfs "$ROOT/dev/shm" 2>/dev/null || true
umount "$ROOT/proc" 2>/dev/null || true
mount -t proc proc "$ROOT/proc" 2>/dev/null || mount --bind /proc "$ROOT/proc" || true
mountpoint -q "$ROOT/sys" || mount -t sysfs sysfs "$ROOT/sys" 2>/dev/null || mount --bind /sys "$ROOT/sys" || true
cp -L /etc/resolv.conf "$ROOT/etc/resolv.conf" 2>/dev/null || true
hostname > "$ROOT/etc/hostname" 2>/dev/null || true
exec chroot "$ROOT" /usr/bin/env -i HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin DEBIAN_FRONTEND=noninteractive TERM=xterm LANG=C.UTF-8 /bin/bash -c "$1"
