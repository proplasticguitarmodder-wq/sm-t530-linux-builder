#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${RUNNER_TEMP:-/tmp}/sm-t530-build"
OUT="$ROOT/out"
KERNEL_REF="${KERNEL_REF:-linux-6.18.y}"
LK2ND_REF="${LK2ND_REF:-main}"
JOBS="$(nproc)"
ROOTFS="$WORK/rootfs"
INITRAMFS="$WORK/initramfs"
MOUNTPOINT="$WORK/rootfs-mount"
LOOP=""

cleanup() {
  if mountpoint -q "$MOUNTPOINT"; then sudo umount "$MOUNTPOINT" || true; fi
  for p in "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev"; do
    if mountpoint -q "$p"; then sudo umount -l "$p" || true; fi
  done
  if [[ -n "$LOOP" ]]; then sudo losetup -d "$LOOP" || true; LOOP=""; fi
}
trap cleanup EXIT

mkdir -p "$WORK" "$OUT"
rm -rf "$WORK/linux" "$WORK/lk2nd" "$WORK/busybox" "$ROOTFS" "$INITRAMFS"
rm -f "$OUT"/*

for tool in arm-linux-gnueabihf-gcc arm-none-eabi-gcc dtc qemu-arm-static parted losetup; do
  command -v "$tool" >/dev/null || { echo "Missing build tool: $tool" >&2; exit 1; }
done

echo "==> Build LK2ND for MSM8226"
git clone --depth 1 --branch "$LK2ND_REF" https://github.com/msm8916-mainline/lk2nd.git "$WORK/lk2nd"
make -C "$WORK/lk2nd" -j"$JOBS" TOOLCHAIN_PREFIX=arm-none-eabi- lk2nd-msm8226
LK2ND_IMAGE="$WORK/lk2nd/build-lk2nd-msm8226/lk2nd.img"
test -s "$LK2ND_IMAGE"
cp "$LK2ND_IMAGE" "$OUT/lk2nd-msm8226.img"

echo "==> Clone Linux stable $KERNEL_REF"
git clone --depth 1 --branch "$KERNEL_REF" https://github.com/gregkh/linux.git "$WORK/linux"
cd "$WORK/linux"
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- multi_v7_defconfig

# Required baseline for APQ8026/MSM8226, T530 DTB and initramfs boot.
scripts/config --enable ARCH_QCOM \
  --enable ARM_APPENDED_DTB \
  --enable BLK_DEV_INITRD --enable RD_GZIP \
  --enable DEVTMPFS --enable DEVTMPFS_MOUNT \
  --enable PROC_FS --enable SYSFS --enable TMPFS \
  --enable EXT4_FS \
  --enable MMC --enable MMC_BLOCK --enable MMC_SDHCI --enable MMC_SDHCI_MSM \
  --enable I2C --enable I2C_QUP \
  --enable COMMON_CLK_QCOM \
  --enable QCOM_SMEM --enable QCOM_SMP2P --enable QCOM_SCM --enable QCOM_RPMPD \
  --enable PINCTRL --enable PINCTRL_MSM \
  --enable REGULATOR --enable REGULATOR_FIXED_VOLTAGE \
  --enable INPUT_EVDEV --enable TOUCHSCREEN_ATMEL_MXT \
  --enable FB --enable FB_SIMPLE --enable FRAMEBUFFER_CONSOLE \
  --enable SERIAL_MSM --enable SERIAL_MSM_CONSOLE \
  --enable USB --enable USB_DWC3 \
  --enable MODULES \
  --set-str LOCALVERSION "-matissewifi"
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- olddefconfig

DTB_SOURCE="arch/arm/boot/dts/qcom/qcom-apq8026-samsung-matisse-wifi.dts"
DTB="arch/arm/boot/dts/qcom/qcom-apq8026-samsung-matisse-wifi.dtb"
if [[ ! -s "$DTB_SOURCE" ]]; then
  echo "ERROR: T530 device-tree source is missing from kernel ref $KERNEL_REF: $DTB_SOURCE" >&2
  exit 1
fi

echo "==> Build mainline kernel, device trees and modules"
make -j"$JOBS" ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- zImage dtbs modules

if [[ ! -s "$DTB" ]]; then
  echo "ERROR: Kernel dtbs target completed but did not produce $DTB" >&2
  echo "Available matisse device-tree outputs:" >&2
  find arch/arm/boot/dts -type f -iname '*matisse*.dtb' -print >&2 || true
  exit 1
fi
KERNEL_RELEASE="$(make -s ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- kernelrelease)"
cat arch/arm/boot/zImage "$DTB" > "$WORK/zImage-dtb"

echo "==> Build static ARM BusyBox initramfs"
curl -fsSL https://busybox.net/downloads/busybox-1.36.1.tar.bz2 -o "$WORK/busybox.tar.bz2"
mkdir -p "$WORK/busybox"
tar -xjf "$WORK/busybox.tar.bz2" -C "$WORK/busybox" --strip-components=1
cd "$WORK/busybox"
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- defconfig
# BusyBox does not ship the Linux kernel's scripts/config helper. Set the
# required options directly in its generated Kconfig file instead.
python3 - <<'PYCONFIG'
from pathlib import Path
import re

config = Path(".config")
lines = config.read_text().splitlines()
required = {
    "STATIC": "y",
    "ASH": "y",
    "SH_IS_ASH": "y",
    "MOUNT": "y",
    "UMOUNT": "y",
    "SWITCH_ROOT": "y",
    "SLEEP": "y",
    "MKDIR": "y",
}
for option, value in required.items():
    key = f"CONFIG_{option}"
    pattern = re.compile(rf"^(?:{re.escape(key)}=.*|# {re.escape(key)} is not set)$")
    replacement = f"{key}={value}"
    for index, line in enumerate(lines):
        if pattern.match(line):
            lines[index] = replacement
            break
    else:
        lines.append(replacement)
config.write_text(chr(10).join(lines) + chr(10))

for option in required:
    if f"CONFIG_{option}=y" not in lines:
        raise SystemExit(f"Failed to enable CONFIG_{option}")
PYCONFIG
make -j"$JOBS" ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- busybox

mkdir -p "$INITRAMFS"/{bin,dev,proc,sys,newroot}
install -m 0755 busybox "$INITRAMFS/bin/busybox"
for applet in sh mount umount sleep mkdir switch_root echo; do
  ln -sf busybox "$INITRAMFS/bin/$applet"
done
cat > "$INITRAMFS/init" <<'INIT'
#!/bin/sh
/bin/busybox mount -t devtmpfs devtmpfs /dev
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t sysfs sysfs /sys
/bin/busybox echo "SM-T530 Linux: waiting for microSD root filesystem..."
count=0
while [ "$count" -lt 90 ]; do
    if [ -b /dev/mmcblk1p1 ]; then
        if /bin/busybox mount -t ext4 -o rw,noatime /dev/mmcblk1p1 /newroot; then
            if [ -x /newroot/sbin/init ]; then
                /bin/busybox echo "Starting Alpine Linux from microSD."
                /bin/busybox mount -o move /dev /newroot/dev
                /bin/busybox mount -o move /proc /newroot/proc
                /bin/busybox mount -o move /sys /newroot/sys
                exec /bin/busybox switch_root /newroot /sbin/init
            fi
            /bin/busybox umount /newroot
        fi
    fi
    /bin/busybox sleep 1
    count=$((count + 1))
done
/bin/busybox echo "ERROR: /dev/mmcblk1p1 not found or not mountable."
exec /bin/busybox sh
INIT
chmod 0755 "$INITRAMFS/init"
(cd "$INITRAMFS" && find . -print0 | cpio --null -o --format=newc 2>/dev/null | gzip -9) > "$WORK/initramfs.cpio.gz"

echo "==> Create Android boot image v0"
python3 "$ROOT/scripts/mkbootimg.py" \
  --kernel "$WORK/zImage-dtb" \
  --ramdisk "$WORK/initramfs.cpio.gz" \
  --output "$OUT/boot-matissewifi.img" \
  --cmdline 'console=ttyMSM0,115200n8 console=tty0 earlycon rdinit=/init loglevel=7' \
  --page-size 2048 --base 0x00000000 \
  --kernel-offset 0x00008000 --ramdisk-offset 0x02000000 \
  --second-offset 0x00f00000 --tags-offset 0x01e00000 \
  --name matissewifi

echo "==> Prepare Alpine ARMv7 XFCE root filesystem"
mkdir -p "$ROOTFS"
ALPINE_INDEX='https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/armv7/'
INDEX="$(curl -fsSL "$ALPINE_INDEX")"
MINIROOTFS="$(printf '%s' "$INDEX" | grep -oE 'alpine-minirootfs-[0-9]+\.[0-9]+\.[0-9]+-armv7\.tar\.gz' | sort -Vu | tail -n 1)"
if [[ -z "$MINIROOTFS" ]]; then
  echo "ERROR: No Alpine ARMv7 minirootfs found at $ALPINE_INDEX" >&2
  exit 1
fi
curl -fsSL "$ALPINE_INDEX$MINIROOTFS" -o "$WORK/alpine-minirootfs.tar.gz"
tar -xzf "$WORK/alpine-minirootfs.tar.gz" -C "$ROOTFS"
mkdir -p "$ROOTFS/etc"
cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
cp /usr/bin/qemu-arm-static "$ROOTFS/usr/bin/qemu-arm-static"
ALPINE_MINOR="$(cut -d. -f1,2 "$ROOTFS/etc/alpine-release")"
cat > "$ROOTFS/etc/apk/repositories" <<REPOS
https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_MINOR}/main
https://dl-cdn.alpinelinux.org/alpine/v${ALPINE_MINOR}/community
REPOS

for p in dev proc sys; do mkdir -p "$ROOTFS/$p"; done
sudo mount --bind /dev "$ROOTFS/dev"
sudo mount -t proc proc "$ROOTFS/proc"
sudo mount -t sysfs sysfs "$ROOTFS/sys"
sudo chroot "$ROOTFS" /usr/bin/qemu-arm-static /bin/sh -ec '
  apk update
  apk add --no-cache \
    alpine-base openrc \
    xfce4 xfce4-terminal \
    xorg-server xf86-video-fbdev xf86-input-libinput \
    lightdm lightdm-gtk-greeter dbus \
    networkmanager bash sudo \
    e2fsprogs util-linux usbutils kmod
  adduser -D -h /home/tablet -s /bin/ash tablet
  for group in wheel video input audio; do addgroup tablet "$group" 2>/dev/null || true; done
  echo "%wheel ALL=(ALL:ALL) NOPASSWD: ALL" >> /etc/sudoers
  rc-update add dbus default
  rc-update add lightdm default
  rc-update add networkmanager default
  mkdir -p /etc/lightdm /etc/X11/xorg.conf.d
  cat > /etc/lightdm/lightdm.conf <<"LIGHTDM"
[Seat:*]
autologin-user=tablet
autologin-session=xfce
autologin-user-timeout=0
LIGHTDM
  cat > /etc/X11/xorg.conf.d/20-fbdev.conf <<"XORG"
Section "Device"
    Identifier "T530 framebuffer"
    Driver "fbdev"
    Option "fbdev" "/dev/fb0"
EndSection
XORG
  echo "SM-T530-Alpine" > /etc/hostname
  cat > /etc/fstab <<"FSTAB"
LABEL=T530ROOT / ext4 defaults,noatime 0 1
proc /proc proc defaults 0 0
sysfs /sys sysfs defaults 0 0
devtmpfs /dev devtmpfs defaults 0 0
tmpfs /tmp tmpfs defaults,nosuid,nodev 0 0
FSTAB
  mkdir -p /home/tablet
  chown -R tablet:tablet /home/tablet
  echo "SM-T530 experimental Linux image. Set a local password with passwd after first boot." > /etc/motd
'

echo "==> Install kernel modules"
cd "$WORK/linux"
make ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf- INSTALL_MOD_PATH="$ROOTFS" modules_install
sudo chroot "$ROOTFS" /usr/bin/qemu-arm-static /bin/sh -ec "depmod -a '$KERNEL_RELEASE' || true"
rm -f "$ROOTFS/usr/bin/qemu-arm-static"
cleanup

echo "==> Create 4 GiB microSD image"
mkdir -p "$MOUNTPOINT"
SD_IMAGE="$OUT/sm-t530-microsd-rootfs.img"
truncate -s 4G "$SD_IMAGE"
parted --script "$SD_IMAGE" mklabel msdos mkpart primary ext4 1MiB 100%
LOOP="$(sudo losetup --find --show --partscan "$SD_IMAGE")"
sudo partprobe "$LOOP"
PART="${LOOP}p1"
for _ in $(seq 1 20); do [[ -b "$PART" ]] && break; sleep 1; done
test -b "$PART"
sudo mkfs.ext4 -F -L T530ROOT "$PART"
sudo mount "$PART" "$MOUNTPOINT"
sudo rsync -aHAX --numeric-ids "$ROOTFS/" "$MOUNTPOINT/"
sync
sudo umount "$MOUNTPOINT"
sudo losetup -d "$LOOP"
LOOP=""
xz -T0 -3 "$SD_IMAGE"

cat > "$OUT/BUILD-INFO.txt" <<INFO
Device: Samsung Galaxy Tab 4 10.1 Wi-Fi (SM-T530 / matissewifi)
SoC: Qualcomm APQ8026 / MSM8226
Kernel source: https://github.com/gregkh/linux.git
Kernel ref: $KERNEL_REF
Kernel release: $KERNEL_RELEASE
LK2ND source: https://github.com/msm8916-mainline/lk2nd.git
LK2ND ref: $LK2ND_REF
LK2ND target: lk2nd-msm8226
Root filesystem: Alpine Linux ARMv7 + XFCE (experimental)
Root filesystem medium: microSD, first partition ext4, label T530ROOT
Root mount device assumed by initramfs: /dev/mmcblk1p1
Initial desktop account: tablet (no password set; set one locally after first boot)
SSH server: not enabled by default
Status: experimental build artifacts; not hardware-tested on a physical SM-T530
INFO

echo "==> Verify generated output files"
file "$OUT/lk2nd-msm8226.img" "$OUT/boot-matissewifi.img" "$OUT/sm-t530-microsd-rootfs.img.xz"
test -s "$OUT/lk2nd-msm8226.img"
test -s "$OUT/boot-matissewifi.img"
test -s "$OUT/sm-t530-microsd-rootfs.img.xz"
ls -lh "$OUT"
