#!/usr/bin/env bash
# usage: test.sh <image.qcow2> <workdir> [ref] [app]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
if command -v qemu-system-x86_64 >/dev/null && command -v python3 >/dev/null; then
  exec python3 "$here/test.py" "$@"
fi
exec nix shell nixpkgs#qemu_kvm nixpkgs#python3 -c python3 "$here/test.py" "$@"
