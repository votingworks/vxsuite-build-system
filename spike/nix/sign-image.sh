#!/usr/bin/env bash
# Signs an image's UKI for Secure Boot, outside Nix so the key never enters the store.
#   sign-image.sh sign <unsigned.raw> <db.key> <db.crt> <signed.raw>
#   sign-image.sh verify <signed.raw> <unsigned.raw> <db.crt>
# verify checks the signature, then that the signed image is the unsigned one plus that signature.
# The key can also be a PKCS#11 URI with SBSIGN_ENGINE=pkcs11 (YubiKey/HSM).
set -euo pipefail
if [[ -z ${IN_NIX_SHELL_SIGN:-} ]]; then
  IN_NIX_SHELL_SIGN=1 exec nix shell nixpkgs#sbsigntool nixpkgs#mtools nixpkgs#util-linux nixpkgs#jq \
    -c "$0" "$@"
fi

uki=::EFI/BOOT/BOOTX64.EFI
esp_offset() {
  sfdisk -J "$1" | jq '.partitiontable as $t | $t.partitions[]
    | select(.type == "C12A7328-F81F-11D2-BA4B-00A0C93EC93B") | .start * ($t.sectorsize // 512)'
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

case $1 in
sign)
  in=$2 key=$3 crt=$4 out=$5
  cp --reflink=auto "$in" "$out"
  chmod u+w "$out"
  esp="$out@@$(esp_offset "$out")"
  mcopy -m -i "$esp" "$uki" "$tmp/unsigned.efi"
  sbsign ${SBSIGN_ENGINE:+--engine "$SBSIGN_ENGINE"} --key "$key" --cert "$crt" \
    --output "$tmp/signed.efi" "$tmp/unsigned.efi"
  mcopy -m -o -i "$esp" "$tmp/signed.efi" "$uki"
  sbverify --cert "$crt" "$tmp/signed.efi"
  ;;
verify)
  signed=$2 unsigned=$3 crt=$4
  mcopy -i "$signed@@$(esp_offset "$signed")" "$uki" "$tmp/signed.efi"
  mcopy -i "$unsigned@@$(esp_offset "$unsigned")" "$uki" "$tmp/unsigned.efi"
  sbverify --cert "$crt" "$tmp/signed.efi"
  sbattach --remove "$tmp/signed.efi"
  # sbattach recomputes the PE checksum, which Authenticode doesn't cover; the build leaves it 0.
  pe=$(od -An -tu4 -j60 -N4 "$tmp/signed.efi")
  dd if=/dev/zero of="$tmp/signed.efi" bs=1 seek=$((pe + 88)) count=4 conv=notrunc status=none
  cmp "$tmp/signed.efi" "$tmp/unsigned.efi"
  echo "UKI: signed copy is the reproducible UKI plus a signature"
  # Everything outside the ESP must be byte-identical.
  esp=$(esp_offset "$unsigned")
  size=$(sfdisk -J "$unsigned" | jq '.partitiontable as $t | $t.partitions[]
    | select(.type == "C12A7328-F81F-11D2-BA4B-00A0C93EC93B") | .size * ($t.sectorsize // 512)')
  cmp -n "$esp" "$signed" "$unsigned"
  cmp -i $((esp + size)) "$signed" "$unsigned"
  echo "image: identical outside the ESP"
  ;;
*)
  echo "usage: $0 sign|verify ..." >&2
  exit 2
  ;;
esac
