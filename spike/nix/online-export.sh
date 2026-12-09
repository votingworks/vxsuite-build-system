#!/usr/bin/env bash
# Online phase: put everything an offline build of <installable> needs into a
# signed file:// binary cache (the "USB drive").
#
# Exported: every .drv in the build graph, every fixed-output (downloaded)
# path, and every upstream package output that cache.nixos.org serves.
# Not exported: anything specific to us (our app, the NixOS system, the image),
# so the offline machine has to build it.
#
# usage: online-export.sh <installable> <usb-dir> <secret-key-file>
set -euo pipefail
installable=$1 usb=$2 key=$3
jq() { nix run nixpkgs#jq -- "$@"; }

drv=$(nix eval --raw "${installable}.drvPath")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "Realising the build locally (fetches every source)"
nix build --no-link "$installable"

# Every path the build graph produces, and the subset that is downloaded.
nix-store -qR --include-outputs "$drv" | grep -v '\.drv$' | sort -u > "$work/all-outputs"
nix derivation show -r "$drv" \
  | jq -r '.derivations | to_entries[] | select(any(.value.outputs[]; .hash != null)) | .key' \
  | sed 's|^|/nix/store/|' | xargs nix-store -q --outputs | sort -u > "$work/fixed-outputs"

# Only paths present locally can be exported.
while read -r p; do [[ -e $p ]] && echo "$p"; done < "$work/all-outputs" > "$work/present"

echo "Asking cache.nixos.org which of $(wc -l < "$work/present") present outputs are upstream"
# 200 = upstream, 404 = ours; anything else after retries aborts the export,
# since a silently dropped upstream path makes the offline side rebuild it
# (and everything under it, down to the bootstrap seeds).
classify() {
  local h code try
  h=$(basename "$1" | cut -c1-32)
  for try in 1 2 3 4 5; do
    code=$(curl -s -o /dev/null -w '%{http_code}' "https://cache.nixos.org/${h}.narinfo")
    case $code in
      200) echo "U $1"; return ;;
      404) echo "L $1"; return ;;
    esac
    sleep "$try"
  done
  echo "E $1 $code"
}
export -f classify
xargs -a "$work/present" -P 16 -I{} bash -c 'classify {}' > "$work/classified"
if grep -q '^E ' "$work/classified"; then
  grep '^E ' "$work/classified" >&2
  echo "ERROR: could not classify some paths" >&2
  exit 1
fi
awk '$1 == "U" {print $2}' "$work/classified" | sort -u > "$work/upstream"

sort -u "$work/upstream" <(grep -Fxf "$work/present" "$work/fixed-outputs") > "$work/export"
echo "Exporting $(wc -l < "$work/export") outputs ($(wc -l < "$work/upstream") upstream, $(grep -cFxf "$work/present" "$work/fixed-outputs") fixed-output) plus the derivation graph"

nix copy --to "file://${usb}?compression=zstd" --derivation "$drv"
xargs -a "$work/export" nix copy --to "file://${usb}?compression=zstd"
nix store sign --store "file://${usb}" --key-file "$key" --all
echo "$drv" > "${usb}/TARGET"
du -sh "$usb"
