#!/usr/bin/env bash
# Writes a VxDev image to a disk (a USB stick, or a machine's internal disk) for bare metal.
#   sudo ./flash.sh out/vxdev-debian12-main.qcow2 /dev/sdX
# The root filesystem grows to fill the disk on first boot. From a USB stick you can then copy
# the system onto the machine's internal disk with `sudo vxdev-install-to-disk /dev/nvme0n1`.
set -euo pipefail
image=${1:?usage: flash.sh <image.qcow2> <disk>} disk=${2:?usage: flash.sh <image.qcow2> <disk>}
[[ $(id -u) == 0 ]] || exec sudo env PATH="$PATH" "$0" "$@"
command -v qemu-img >/dev/null || { echo "qemu-img is required (e.g. nix shell nixpkgs#qemu-utils)" >&2; exit 1; }
[[ -b $disk && $(lsblk -dno TYPE "$disk") == disk ]] || { echo "$disk is not a disk" >&2; exit 1; }
need=$(qemu-img info --output=json "$image" | sed -n 's/.*"virtual-size": *\([0-9]*\).*/\1/p')
have=$(blockdev --getsize64 "$disk")
((have >= need)) || { echo "$disk is $((have >> 30))G; the image needs $((need >> 30))G" >&2; exit 1; }
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS "$disk"
read -rp "Erase everything on $disk and write $image? Type yes: " answer
[[ $answer == yes ]] || exit 1
for p in $(lsblk -lno PATH "$disk" | tail -n +2); do umount -q "$p" 2>/dev/null || true; done
qemu-img convert -p -n -O raw "$image" "$disk"
sync
echo "Done. Boot from $disk."
