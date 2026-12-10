#!/usr/bin/env bash
# Boots a VxDev image in a QEMU window. Changes are written to the image unless --snapshot.
#   run.sh <image.qcow2> [--snapshot] [--cpus N] [--memory 8G]
# SSH: ssh -p 2222 vx@localhost (password vx).
set -euo pipefail
args=("$@")
image=${1:?usage: run.sh <image.qcow2> [--snapshot] [--cpus N] [--memory 8G]}
shift
snapshot=off cpus=4 memory=8G
while [[ $# -gt 0 ]]; do
  case $1 in
  --snapshot) snapshot=on; shift ;;
  --cpus) cpus=$2; shift 2 ;;
  --memory) memory=$2; shift 2 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
if ! command -v qemu-system-x86_64 >/dev/null && [[ -z ${VXDEV_IN_NIX_SHELL:-} ]] && command -v nix >/dev/null; then
  VXDEV_IN_NIX_SHELL=1 exec nix shell nixpkgs#qemu_kvm -c "$0" "${args[@]}"
fi
audio=()
if command -v pactl >/dev/null && pactl info >/dev/null 2>&1; then
  audio=(-audiodev pa,id=snd0 -device ich9-intel-hda -device hda-output,audiodev=snd0)
fi
exec qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp "$cpus" -m "$memory" \
  -drive "file=$image,if=virtio,discard=unmap,snapshot=$snapshot" \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22 \
  -device virtio-vga -display gtk,zoom-to-fit=on "${audio[@]}"
