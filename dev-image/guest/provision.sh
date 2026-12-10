#!/usr/bin/env bash
# Runs as root inside the VM on its first (build) boot, from the cloud-init seed.
set -euo pipefail
payload=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=/dev/null
source "$payload/config.env"
export DEBIAN_FRONTEND=noninteractive HOME=/root
step() { echo "==> $*"; }
user=vx
codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
pg_ver_var=POSTGRESQL_16_DEBIAN_$VXDEV_DEBIAN

# Downloads a URL to a file, checking its sha256.
fetch() {
  curl -fsSL --retry 5 -o "$2" "$1"
  echo "$3  $2" | sha256sum -c --quiet -
}

debian_sources() {
  local base=$1 security=$2 extra=${3:-}
  cat <<EOF
Types: deb
URIs: $base
Suites: $codename $codename-updates
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
$extra

Types: deb
URIs: $security
Suites: $codename-security
Components: main contrib non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
$extra
EOF
}

step "Pinning Debian packages to snapshot.debian.org at $APT_SNAPSHOT"
rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*
debian_sources "https://snapshot.debian.org/archive/debian/$APT_SNAPSHOT" \
  "https://snapshot.debian.org/archive/debian-security/$APT_SNAPSHOT" "Check-Valid-Until: no" \
  >/etc/apt/sources.list.d/debian.sources
echo 'Acquire::Retries "5";' >/etc/apt/apt.conf.d/80vxdev-retries

step "Installing desktop, hardware support and development packages"
apt-get update
apt-get -y upgrade
desktop=(
  xorg xfce4 kitty xfce4-whiskermenu-plugin xfce4-screenshooter xfce4-taskmanager
  xfce4-power-manager xfce4-pulseaudio-plugin
  lightdm lightdm-gtk-greeter mousepad ristretto thunar-archive-plugin
  fonts-noto-core fonts-noto-mono fonts-noto-color-emoji fonts-wqy-zenhei
  greybird-gtk-theme elementary-xfce-icon-theme
  chromium pulseaudio pavucontrol x11-xserver-utils
  xdg-desktop-portal xdg-desktop-portal-gtk
)
hardware=(
  network-manager network-manager-gnome wpasupplicant
  firmware-linux firmware-misc-nonfree firmware-realtek firmware-iwlwifi firmware-amd-graphics
  firmware-sof-signed intel-microcode amd64-microcode
  spice-vdagent qemu-guest-agent
  grub-pc-bin grub-efi-amd64-bin gdisk parted dosfstools cloud-guest-utils
)
dev=(
  git curl wget ca-certificates gnupg jq yq unzip zip xxd rsync make sudo
  build-essential pkg-config python3 python3-venv swig librsvg2-bin
  libcairo2-dev libpango1.0-dev libjpeg-dev libgif-dev libpixman-1-dev libpng-dev
  libpcsclite-dev pcscd pcsc-tools libusb-1.0-0-dev libudev-dev libx11-dev
  cups cups-client sane-utils pulseaudio-utils alsa-utils exfatprogs
  libtiff6 libtiffxx6 liblcms2-2 libusb-1.0-0
  avahi-daemon avahi-utils default-jdk-headless
)
apt-get install -y "${desktop[@]}" "${hardware[@]}" "${dev[@]}"
apt-get purge -y light-locker xfce4-screensaver xfce4-terminal 2>/dev/null || true
update-alternatives --install /usr/bin/x-terminal-emulator x-terminal-emulator /usr/bin/kitty 60

step "Installing PostgreSQL ${!pg_ver_var} (for VxHub)"
pgdg_key=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc
install -d "$(dirname "$pgdg_key")"
curl -fsSL --retry 5 https://www.postgresql.org/media/keys/ACCC4CF8.asc -o "$pgdg_key"
echo "deb [signed-by=$pgdg_key] https://apt.postgresql.org/pub/repos/apt $codename-pgdg main" \
  >/etc/apt/sources.list.d/pgdg.list
# The archive keeps versions the main repo has dropped, so the pin keeps working.
echo "deb [signed-by=$pgdg_key] https://apt-archive.postgresql.org/pub/repos/apt $codename-pgdg-archive main" \
  >/etc/apt/sources.list.d/pgdg-archive.list
apt-get update
apt-get install -y "postgresql-16=${!pg_ver_var}" "postgresql-client-16=${!pg_ver_var}"
rm /etc/apt/sources.list.d/pgdg-archive.list

step "Installing VS Code $VSCODE_VERSION"
echo "code code/add-microsoft-repo boolean true" | debconf-set-selections
fetch "https://update.code.visualstudio.com/$VSCODE_VERSION/linux-deb-x64/stable" /tmp/code.deb "$VSCODE_SHA256"
apt-get install -y /tmp/code.deb
rm /tmp/code.deb

step "Installing Tailscale $TAILSCALE_VERSION"
fetch https://pkgs.tailscale.com/stable/debian/$codename.noarmor.gpg \
  /usr/share/keyrings/tailscale-archive-keyring.gpg "$TAILSCALE_KEYRING_SHA256"
echo "deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian $codename main" \
  >/etc/apt/sources.list.d/tailscale.list
apt-get update
apt-get install -y "tailscale=$TAILSCALE_VERSION"

step "Installing Nix $NIX_VERSION"
fetch "https://releases.nixos.org/nix/nix-$NIX_VERSION/install" /tmp/nix-install "$NIX_INSTALL_SHA256"
sh /tmp/nix-install --daemon --yes --no-channel-add </dev/null
rm /tmp/nix-install
grep -q '^experimental-features' /etc/nix/nix.conf ||
  echo 'experimental-features = nix-command flakes' >>/etc/nix/nix.conf

step "Installing VxDev tools and branding"
install -d /opt/vxdev /usr/share/vxdev
cp -r "$payload/bin" "$payload/launcher" /opt/vxdev/
chmod 755 /opt/vxdev/bin/*
ln -sf /opt/vxdev/bin/* /usr/local/bin/
cp "$payload"/branding/*.svg /usr/share/vxdev/
rsvg-convert -w 1920 -h 1080 /usr/share/vxdev/wallpaper.svg -o /usr/share/vxdev/wallpaper.png
for s in 48 64 128 256; do
  install -d /usr/share/icons/hicolor/${s}x${s}/apps
  rsvg-convert -w $s -h $s /usr/share/vxdev/vxdev-icon.svg -o /usr/share/icons/hicolor/${s}x${s}/apps/vxdev.png
done
install -Dm644 /usr/share/vxdev/vxdev-icon.svg /usr/share/icons/hicolor/scalable/apps/vxdev.svg
gtk-update-icon-cache -f /usr/share/icons/hicolor || true
install -Dm644 "$payload/desktop/vxdev-launcher.desktop" /usr/share/applications/vxdev-launcher.desktop
install -Dm644 "$payload/desktop/vxdev-launcher.desktop" /etc/xdg/autostart/vxdev-launcher.desktop
install -Dm644 "$payload/desktop/vxdev-session.desktop" /etc/xdg/autostart/vxdev-session.desktop
install -Dm644 "$payload/desktop/lightdm.conf" /etc/lightdm/lightdm.conf.d/50-vxdev.conf
install -Dm644 "$payload/desktop/lightdm-gtk-greeter.conf" /etc/lightdm/lightdm-gtk-greeter.conf.d/50-vxdev.conf
install -Dm644 "$payload/desktop/40-touchpad.conf" /etc/X11/xorg.conf.d/40-vxdev-touchpad.conf
install -Dm644 "$payload/desktop/vxdev-growroot.service" /etc/systemd/system/vxdev-growroot.service
systemctl enable vxdev-growroot.service
cp -rT "$payload/skel" /etc/skel
cat /etc/skel/.bashrc.vxdev >>/etc/skel/.bashrc
rm /etc/skel/.bashrc.vxdev
# Files from the seed ISO are read-only.
chmod -R u+rwX,go+rX,go-w /etc/skel /opt/vxdev /usr/share/vxdev
systemctl set-default graphical.target

step "Installing udev rules for VotingWorks hardware"
yq -r '.udev_rules | keys[]' "$payload/udev-rules.yaml" | while read -r name; do
  yq -r --arg k "$name" '.udev_rules[$k].rules' "$payload/udev-rules.yaml" >"/etc/udev/rules.d/$name.rules"
done
for g in gpio uinput fai100 scanner; do groupadd -rf "$g"; done
echo uinput >/etc/modules-load.d/vxdev.conf

cat >/etc/vxdev-release <<EOF
VXDEV_DEBIAN=$VXDEV_DEBIAN
VXDEV_INITIAL_REF=$VXDEV_REF
VXDEV_BUILD_SYSTEM_REV=$VXDEV_BUILD_SYSTEM_REV
VXDEV_APT_SNAPSHOT=$APT_SNAPSHOT
VXDEV_BUILT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

step "Creating user $user"
id "$user" >/dev/null 2>&1 ||
  useradd -m -s /bin/bash -G sudo,audio,video,plugdev,lpadmin,scanner,lp,dialout,gpio,uinput,fai100 "$user"
echo "$user:$user" | chpasswd
echo "$user ALL=(ALL) NOPASSWD: ALL" >/etc/sudoers.d/90-vxdev
chmod 440 /etc/sudoers.d/90-vxdev
install -d -o "$user" -g "$user" /opt/vxdev/toolchains
as_user() { runuser -l "$user" -c "$1"; }

step "Cloning and bootstrapping vxsuite at $VXDEV_REF"
as_user "VXDEV_REPO=$(printf %q "$VXDEV_REPO") vxdev-setup-vxsuite $(printf %q "$VXDEV_REF")"

step "Building and installing kiosk-browser at $KIOSK_BROWSER_REF"
as_user "vxdev-setup-kiosk-browser $(printf %q "$KIOSK_BROWSER_REF")"

step "Cloning vxsuite-complete-system at $COMPLETE_SYSTEM_REF"
as_user "git clone --filter=blob:none https://github.com/votingworks/vxsuite-complete-system.git ~/code/vxsuite-complete-system &&
  git -C ~/code/vxsuite-complete-system -c advice.detachedHead=false checkout $(printf %q "$COMPLETE_SYSTEM_REF")"

if [[ -f $payload/deskpro/install_scamaxusb3.tar.gz ]]; then
  step "Installing the DeskPro driver"
  vxdev-install-deskpro-driver "$payload/deskpro/install_scamaxusb3.tar.gz"
fi

step "Trimming caches"
# pnpm's metadata cache refills on demand; prune drops store packages only kiosk-browser used.
as_user 'rm -rf ~/.cache/pnpm && eval "$(vx-toolchain env)" && cd ~/code/vxsuite && pnpm store prune'

step "Pre-installing VS Code extensions"
for ext in dbaeumer.vscode-eslint esbenp.prettier-vscode rust-lang.rust-analyzer oxc.oxc-vscode; do
  as_user "code --install-extension $ext" || echo "warning: could not install $ext"
done

step "Writing the build manifest"
m=/var/lib/vxdev/manifest
install -d "$m"
cp /etc/vxdev-release "$m/release.env"
cp "$payload/config.env" "$m/config.env"
dpkg-query -W -f '${Package}\t${Version}\t${Architecture}\n' >"$m/packages.tsv"
for r in vxsuite kiosk-browser vxsuite-complete-system; do
  printf '%s\t%s\n' "$r" "$(as_user "git -C ~/code/$r rev-parse HEAD")"
done >"$m/repos.tsv"
{
  ls /opt/vxdev/toolchains
  as_user '~/.cargo/bin/rustup toolchain list' 2>/dev/null || true
  /nix/var/nix/profiles/default/bin/nix --version
  dpkg-query -W code kiosk-browser postgresql-16 tailscale
  if [[ -f $payload/deskpro/install_scamaxusb3.tar.gz ]]; then
    echo "deskpro-driver $(sha256sum <"$payload/deskpro/install_scamaxusb3.tar.gz" | cut -d" " -f1)"
  fi
} >"$m/tools.txt"
manifest_disk=$(lsblk -dno PATH,SERIAL | awk '$2 == "vxdev-manifest" { print $1 }')
tar -C "$m" -cf "$manifest_disk" .

step "Configuring for bare metal and cleaning up"
# Live mirrors from here on so the system keeps getting updates.
debian_sources https://deb.debian.org/debian https://security.debian.org/debian-security \
  >/etc/apt/sources.list.d/debian.sources
# NetworkManager manages every interface instead of cloud-init's config for the build VM's NIC.
rm -f /etc/netplan/*cloud-init* /etc/network/interfaces.d/*cloud-init*
if command -v netplan >/dev/null; then
  printf 'network:\n  version: 2\n  renderer: NetworkManager\n' >/etc/netplan/01-vxdev.yaml
  chmod 600 /etc/netplan/01-vxdev.yaml
fi
printf 'auto lo\niface lo inet loopback\n' >/etc/network/interfaces
cat >/etc/default/grub.d/90-vxdev.cfg <<'EOF'
GRUB_TIMEOUT=2
GRUB_TIMEOUT_STYLE=menu
GRUB_CMDLINE_LINUX_DEFAULT="quiet"
GRUB_CMDLINE_LINUX="console=ttyS0,115200 console=tty0"
GRUB_TERMINAL="console serial"
EOF
update-grub
echo vxdev >/etc/hostname
apt-get clean
# The image is generic: fresh machine-id and SSH host keys on first boot, no cloud-init.
rm -f /etc/ssh/ssh_host_*
install -Dm644 /dev/stdin /etc/systemd/system/ssh.service.d/vxdev-hostkeys.conf <<'EOF'
[Service]
ExecStartPre=
ExecStartPre=/usr/bin/ssh-keygen -A
ExecStartPre=/usr/sbin/sshd -t
EOF
touch /etc/cloud/cloud-init.disabled
truncate -s 0 /etc/machine-id
rm -f /var/lib/dbus/machine-id
fstrim -av || true
step "Provisioning complete"
