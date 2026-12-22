# SM-T530 Cloud Linux Builder

Experimental Linux bring-up for the **Samsung Galaxy Tab 4 10.1 Wi-Fi (SM-T530, `matissewifi`)**. This repository uses GitHub Actions as the Linux build computer; the Windows PC does not need Linux, WSL, a compiler, or pmbootstrap.

## Images produced

- `lk2nd-msm8226.img` — LK2ND secondary bootloader for the MSM8226/APQ8026 family.
- `boot-matissewifi.img` — Android boot-image-v0 container with a mainline ARMv7 Linux kernel, appended T530 DTB, and initramfs.
- `sm-t530-microsd-rootfs.img.xz` — 4 GiB microSD image with Alpine Linux ARMv7, XFCE and Xorg fbdev.
- `BUILD-INFO.txt` — exact refs and notes.

## Start a cloud build

1. Open the **Actions** tab in this repository.
2. Choose **Build SM-T530 Linux images**.
3. Select **Run workflow**. The default kernel ref is `linux-6.18.y` and LK2ND ref is `main`.
4. When the workflow completes successfully, download the artifact named `SM-T530-Linux-experimental-*`.

A push to `main` that changes the workflow, scripts, or README also triggers a build. No repository secrets are needed.

## Experimental status

This is not an official postmarketOS release and has not been boot-tested on a physical tablet. A successful Actions run proves only that the kernel, boot image and root filesystem were produced. Touchscreen and framebuffer paths have upstream device-tree descriptions, but Wi-Fi, Bluetooth, audio, cameras, suspend, battery reporting, acceleration, and complete panel/backlight behavior require device testing. This build does not bundle proprietary Samsung firmware.

The Alpine user is `tablet` with no password set initially; set a local password after first boot. SSH is not enabled by default.

## Safety before flashing

Do not flash these artifacts merely because the cloud build succeeds. First back up user data, save the exact tablet PIT, and make a restorable backup of the original BOOT partition. Confirm Download Mode and Heimdall identify **SM-T530 / matissewifi** and verify the BOOT mapping. The LK2ND documentation describes Samsung installation via Heimdall, but do not use a partition name until the tablet's PIT confirms it. The OS boot image is then installed through LK2ND Fastboot. Never use images for LTE variants (`matisseve` or `matisselte`).

## References

- LK2ND supported device list: https://github.com/msm8916-mainline/lk2nd/blob/main/Documentation/devices.md
- LK2ND installation/build instructions: https://github.com/msm8916-mainline/lk2nd
- Mainline T530 DTS: https://github.com/torvalds/linux/blob/v6.18/arch/arm/boot/dts/qcom/qcom-apq8026-samsung-matisse-wifi.dts
- Linux stable branch: https://github.com/gregkh/linux/tree/linux-6.18.y
- Alpine Linux: https://alpinelinux.org/
