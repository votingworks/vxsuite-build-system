#!/usr/bin/env bash
# usage: [SB_KEYS=<dir with PK/KEK/DB.crt>] [DISK_IF=nvme] [DISK_GROW=+2G] boot-test.sh <image.raw> <workdir> [boots]
# SB_KEYS boots with Secure Boot enforced and only those keys enrolled (no Microsoft keys).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
nixpkgs() { nix build --inputs-from "$here" --no-link --print-out-paths "nixpkgs#$1"; }
if [[ -n ${SB_KEYS:-} ]]; then
  ovmf=$(nixpkgs OVMFFull.fd)
  mkdir -p "$2"
  guid=$(cat /proc/sys/kernel/random/uuid)
  nix shell --inputs-from "$here" nixpkgs#python3Packages.virt-firmware -c virt-fw-vars \
    --input "$ovmf/FV/OVMF_VARS.fd" --output "$2/vx-vars.fd" --no-microsoft --secure-boot \
    --set-pk "$guid" "$SB_KEYS/PK.crt" --add-kek "$guid" "$SB_KEYS/KEK.crt" --add-db "$guid" "$SB_KEYS/DB.crt"
  export OVMF_FD="$ovmf/FV/OVMF_CODE.fd" OVMF_VARS="$2/vx-vars.fd" SECURE_BOOT=1
else
  ovmf=$(nixpkgs OVMF.fd)
  export OVMF_FD="$ovmf/FV/OVMF_CODE.fd" OVMF_VARS="$ovmf/FV/OVMF_VARS.fd"
fi
exec nix shell nixpkgs#qemu_kvm nixpkgs#swtpm nixpkgs#python3 -c python3 "$here/boot-test.py" "$@"
