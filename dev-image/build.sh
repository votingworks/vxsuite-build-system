#!/usr/bin/env bash
# Builds a VxDev image: Debian + XFCE + VS Code + Nix, with vxsuite cloned and bootstrapped.
#
# usage: build.sh [--debian 12|13] [--ref <branch|tag|sha>] [--repo <url>] [--size 20G]
#                 [--kiosk-browser-ref <ref>] [--complete-system-ref <ref>] [--apt-snapshot <time>]
#                 [--deskpro-driver <install_scamaxusb3.tar.gz>]
#                 [--cpus N] [--memory 12G] [--out <dir>] [--compress]
#
# Starts from the Debian generic cloud image pinned in pins.env (checked against Debian's
# SHA512SUMS), boots it headless in QEMU with a cloud-init seed that runs guest/provision.sh, and
# writes <out>/vxdev-debian<N>-<ref>.qcow2 plus a .manifest/ of what went into it. The image boots
# in a VM or, written to a disk, on bare metal (see README.md).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

args=("$@")
debian=12 ref=main repo=https://github.com/votingworks/vxsuite.git size=20G
cpus=8 memory=12G out=$here/out compress=false
deskpro_driver=
# shellcheck source=pins.env
source "$here/pins.env"
while [[ $# -gt 0 ]]; do
  case $1 in
  --debian) debian=$2; shift 2 ;;
  --ref) ref=$2; shift 2 ;;
  --repo) repo=$2; shift 2 ;;
  --kiosk-browser-ref) KIOSK_BROWSER_REF=$2; shift 2 ;;
  --complete-system-ref) COMPLETE_SYSTEM_REF=$2; shift 2 ;;
  --apt-snapshot) APT_SNAPSHOT=$2; shift 2 ;;
  --deskpro-driver) deskpro_driver=$(readlink -f "$2"); shift 2 ;;
  --size) size=$2; shift 2 ;;
  --cpus) cpus=$2; shift 2 ;;
  --memory) memory=$2; shift 2 ;;
  --out) out=$2; shift 2 ;;
  --compress) compress=true; shift ;;
  -h | --help) sed -n '2,12p' "$0"; exit 0 ;;
  *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
case $debian in
12) codename=bookworm ;;
13) codename=trixie ;;
*) echo "--debian must be 12 or 13" >&2; exit 2 ;;
esac

tools=(qemu-system-x86_64 qemu-img xorriso curl sha512sum tar)
missing=$(for t in "${tools[@]}"; do command -v "$t" >/dev/null || echo "$t"; done)
if [[ -n $missing && -z ${VXDEV_IN_NIX_SHELL:-} ]] && command -v nix >/dev/null; then
  VXDEV_IN_NIX_SHELL=1 exec nix shell nixpkgs#qemu_kvm nixpkgs#xorriso nixpkgs#curl nixpkgs#coreutils \
    -c "$0" "${args[@]}"
fi
for t in "${tools[@]}"; do
  command -v "$t" >/dev/null || { echo "missing tool: $t" >&2; exit 1; }
done

name=vxdev-debian$debian-$(tr -c 'A-Za-z0-9._\n-' '_' <<<"$ref")
mkdir -p "$out" "$here/cache"
work=$out/$name.work
rm -rf "$work"
mkdir -p "$work/seed/payload"

# Base image, verified against Debian's published checksums.
image_var=DEBIAN_${debian}_IMAGE
base_name=debian-$debian-generic-amd64-${!image_var}.qcow2
base_url=https://cloud.debian.org/images/cloud/$codename/${!image_var}
base=$here/cache/$base_name
curl -fsSL "$base_url/SHA512SUMS" -o "$work/SHA512SUMS"
want=$(awk -v f="$base_name" '$2 == f { print $1 }' "$work/SHA512SUMS")
[[ -n $want ]] || { echo "no checksum for $base_name" >&2; exit 1; }
if [[ ! -f $base ]] || [[ $(sha512sum "$base" | cut -d' ' -f1) != "$want" ]]; then
  echo "Downloading $base_url/$base_name"
  curl -fL $([[ -t 2 ]] && echo --progress-bar || echo -sS) "$base_url/$base_name" -o "$base.part"
  [[ $(sha512sum "$base.part" | cut -d' ' -f1) == "$want" ]] || { echo "checksum mismatch for $base_name" >&2; exit 1; }
  mv "$base.part" "$base"
fi

disk=$work/disk.qcow2
qemu-img convert -O qcow2 "$base" "$disk"
qemu-img resize -q "$disk" "$size"

# cloud-init NoCloud seed: config plus the guest/ payload, mounted by label in the guest.
cp -r "$here/guest/." "$work/seed/payload/"
cp "$here/../inventories/vxdev-latest/group_vars/all/udev-rules.yaml" "$work/seed/payload/"
if [[ -n $deskpro_driver ]]; then
  # Private vendor driver: goes into the image only when asked for, and never into git.
  mkdir -p "$work/seed/payload/deskpro"
  cp "$deskpro_driver" "$work/seed/payload/deskpro/install_scamaxusb3.tar.gz"
fi
{
  cat "$here/pins.env"
  cat <<EOF
KIOSK_BROWSER_REF=$(printf %q "$KIOSK_BROWSER_REF")
COMPLETE_SYSTEM_REF=$(printf %q "$COMPLETE_SYSTEM_REF")
APT_SNAPSHOT=$(printf %q "$APT_SNAPSHOT")
VXDEV_REF=$(printf %q "$ref")
VXDEV_REPO=$(printf %q "$repo")
VXDEV_DEBIAN=$debian
VXDEV_BUILD_SYSTEM_REV=$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo unknown)
EOF
} >"$work/seed/payload/config.env"
printf 'instance-id: %s\nlocal-hostname: vxdev\n' "$name-$(date +%s)" >"$work/seed/meta-data"
cat >"$work/seed/user-data" <<'EOF'
#cloud-config
users: []

growpart: {mode: auto, devices: ['/']}
runcmd:
  - [bash, -c, 'mkdir -p /mnt/seed && mount -o ro LABEL=cidata /mnt/seed && bash /mnt/seed/payload/provision.sh > >(tee /var/log/vxdev-provision.log) 2>&1; echo "VXDEV-PROVISION-RC=$?" > /dev/ttyS0']
power_state: {mode: poweroff, timeout: 60, condition: true}
EOF
xorriso -as mkisofs -quiet -V cidata -J -r -o "$work/seed.iso" "$work/seed"

qemu-img create -q -f raw "$work/manifest.img" 64M
echo "Provisioning $name in QEMU (log: $work/serial.log)"
qemu-system-x86_64 -enable-kvm -machine q35 -cpu host -smp "$cpus" -m "$memory" \
  -drive "file=$disk,if=none,id=disk,discard=unmap,detect-zeroes=unmap" -device virtio-blk-pci,drive=disk,bootindex=0 \
  -drive "file=$work/seed.iso,media=cdrom,readonly=on" \
  -drive "file=$work/manifest.img,if=none,id=manifest,format=raw" -device virtio-blk-pci,drive=manifest,serial=vxdev-manifest \
  -nic user,model=virtio-net-pci -display none -serial "file:$work/serial.log" &
qemu=$!
trap 'kill $qemu 2>/dev/null || true' EXIT

# Wait for poweroff, reporting progress and failing if the console goes quiet for too long.
last=0 quiet=0
while kill -0 $qemu 2>/dev/null; do
  sleep 15
  n=$(stat -c %s "$work/serial.log" 2>/dev/null || echo 0)
  if [[ $n == "$last" ]]; then quiet=$((quiet + 15)); else quiet=0 last=$n; fi
  if ((n == 0 && quiet >= 300)); then
    echo "The VM printed nothing in 5 minutes; it probably didn't boot." >&2
    exit 1
  fi
  if ((quiet >= 2400)); then
    echo "No console output for 40 minutes; stopping. See $work/serial.log" >&2
    exit 1
  fi
  step=$(grep -ao '==> [^\r]*' "$work/serial.log" | tail -1 || true)
  [[ -n $step && $step != "${shown:-}" ]] && { echo "  $step"; shown=$step; }
done
wait $qemu || true
trap - EXIT

if ! grep -aq 'VXDEV-PROVISION-RC=0' "$work/serial.log"; then
  echo "Provisioning failed. Last console output:" >&2
  tail -n 40 "$work/serial.log" >&2
  exit 1
fi

image=$out/$name.qcow2
echo "Writing $image"
qemu-img convert -O qcow2 $($compress && echo -c) "$disk" "$image"
cp "$work/serial.log" "$out/$name.provision.log"
rm -rf "$out/$name.manifest"
mkdir -p "$out/$name.manifest"
tar -C "$out/$name.manifest" -xf "$work/manifest.img"
rm -rf "$work"
echo "Done: $image ($(du -h "$image" | cut -f1) on disk)"
echo "Run it with: $here/run.sh $image"
