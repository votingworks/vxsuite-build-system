#!/usr/bin/env bash
# Writes a built image (result*/vx*.raw) to a machine's internal disk, e.g. from a live USB.
#   sudo ./flash.sh result-qa/vxscan_0.0.1.raw /dev/nvme0n1
# On first boot systemd-repart adds the encrypted /var partition in the rest of the disk.
set -euo pipefail
image=${1:?usage: flash.sh <image.raw[.zst]> <disk>} disk=${2:?usage: flash.sh <image.raw[.zst]> <disk>}
[[ $(id -u) == 0 ]] || exec sudo env PATH="$PATH" "$0" "$@"
[[ -b $disk && $(lsblk -dno TYPE "$disk") == disk ]] || { echo "$disk is not a disk" >&2; exit 1; }
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS "$disk"
read -rp "Erase everything on $disk and write $image? Type yes: " answer
[[ $answer == yes ]] || exit 1
for p in $(lsblk -lno PATH "$disk" | tail -n +2); do umount -q "$p" 2>/dev/null || true; done
wipefs -aq "$disk"
case $image in
  *.zst) zstd -dc "$image" | dd of="$disk" bs=4M oflag=direct status=progress ;;
  *) dd if="$image" of="$disk" bs=4M oflag=direct status=progress ;;
esac
sync
# The image's backup GPT header sits at the end of the image, not the disk.
sfdisk --relocate gpt-bak-std "$disk"
echo "Done. Boot from $disk with Secure Boot off (the image is unsigned; see sign-image.sh)."
