# VxDev image (prototype)

Builds a ready-to-use VxSuite development machine: Debian 12 (or 13), XFCE, VS Code, Nix, Tailscale, kiosk-browser and PostgreSQL, with vxsuite, kiosk-browser and vxsuite-complete-system cloned and set up. A branded **VxDev Launcher** builds any app at any branch, tag, commit or PR and opens it in kiosk-browser, as on real hardware. The image runs in a VM or, written to a disk, on bare metal.

This is separate from the Ansible inventories and playbooks. Nothing here touches the QA, Trusted Build or existing VxDev setup. (It does read the VxDev inventory's udev rules.)

## Build

```sh
./build.sh                          # Debian 12, vxsuite main
./build.sh --debian 13 --ref v4.1.1 # Debian 13, a tag (or any branch/sha)
```

Options:
- `--repo <url>`;
- `--size 20G`: disk size (about 12 GB is used). The root filesystem grows to fill whatever disk it's on at boot, and a smaller size makes `flash.sh` quicker;
- `--kiosk-browser-ref`, `--complete-system-ref`, `--apt-snapshot`: override `pins.env`;
- `--deskpro-driver <install_scamaxusb3.tar.gz>`: include InoTec's DeskPro driver (see below);
- `--cpus 8 --memory 12G`: for the build VM;
- `--out <dir>` (default `out/`);
- `--compress`.

Needs KVM, `qemu-system-x86_64`, `qemu-img`, `xorriso` and `curl`. On a machine with Nix, missing tools come from `nix shell` automatically. A build takes about 15–30 min and needs network access.

How it works:
1. Downloads the Debian generic cloud image pinned in `pins.env`, checks it against Debian's `SHA512SUMS`, and caches it in `cache/`.
2. Boots a copy headless in QEMU with a cloud-init NoCloud seed ISO that carries `guest/`, `pins.env` and the udev rules, then runs `guest/provision.sh` as root:
   - installs packages from snapshot.debian.org at the pinned time: the XFCE desktop, Xorg, NetworkManager, firmware and microcode for bare metal, and the vxsuite build dependencies;
   - installs PostgreSQL 16 from apt.postgresql.org, Tailscale from pkgs.tailscale.com, VS Code and Nix (multi-user, flakes), each at its pinned version and checked against its pinned hash;
   - installs the VxDev tools and branding, plus udev rules and groups for VotingWorks hardware (from `inventories/vxdev-latest`);
   - creates the `vx` user and, as `vx`, clones vxsuite at `--ref` and runs `script/bootstrap`, then builds kiosk-browser's `.deb` and installs it, and clones vxsuite-complete-system. The clones are blobless (`--filter=blob:none`): all commits are there, and file contents download as refs are checked out, so switching to an old ref needs network. Build leftovers (kiosk-browser's `node_modules`, the Electron download, pnpm's metadata cache) are removed;
   - switches apt to the live mirrors, hands networking to NetworkManager, disables cloud-init and resets the machine-id and SSH host keys, so every copy is unique and keeps getting updates.
3. Writes `out/vxdev-debian<N>-<ref>.qcow2` once provisioning reports success, with the console log and a `.manifest/` directory: every installed package and version, the repo commits, and the toolchains.

### Pinning

`pins.env` pins everything the build downloads:
- the Debian image (dated directory) and the apt snapshot time;
- VS Code, Nix, Tailscale and PostgreSQL;
- the kiosk-browser and vxsuite-complete-system commits.

`./update-pins.sh` moves all of them to the latest versions. Review the diff and commit it.

Two builds from the same pins install the same Debian packages and tool versions. The images still aren't bit-for-bit identical: timestamps differ, and npm, crates.io, Node and Rust downloads follow vxsuite's own lockfiles and toolchain files.

## Use in a VM

```sh
./run.sh out/vxdev-debian12-main.qcow2              # QEMU window; changes are saved to the image
./run.sh out/vxdev-debian12-main.qcow2 --snapshot   # throwaway session
ssh -p 2222 vx@localhost                            # while run.sh is running
```

Or import it into virt-manager/libvirt (grow the disk first if you like; the root filesystem follows at boot):

```sh
sudo cp out/vxdev-debian12-main.qcow2 /var/lib/libvirt/images/vxdev.qcow2
sudo qemu-img resize /var/lib/libvirt/images/vxdev.qcow2 64G
virt-install --name vxdev --import --disk /var/lib/libvirt/images/vxdev.qcow2,bus=virtio \
  --osinfo debian12 --memory 8192 --vcpus 4 --graphics spice --video virtio --noautoconsole
```

## Install on bare metal

The image boots with UEFI (including Secure Boot, through Debian's signed shim) or legacy BIOS.
1. Write it to a USB stick of at least 20 GiB:
   ```sh
   sudo ./flash.sh out/vxdev-debian12-main.qcow2 /dev/sdX
   ```
2. Boot the machine from the stick. That's already a complete VxDev system: it logs in, grows to fill the stick, and can build and run apps.
3. To install onto the internal disk, run this from the stick's terminal. It erases the disk, copies the running system onto it, and installs GRUB for both UEFI and BIOS.
   ```sh
   sudo vxdev-install-to-disk /dev/nvme0n1
   ```
4. Remove the stick and reboot.

Alternatively, `flash.sh` can write straight to the machine's internal disk from another computer.

Wi-Fi and wired networking come from NetworkManager (the panel's network icon). The udev rules give the `vx` user access to card readers, scanners, printers, GPIO and uinput, as the production images do.

## Using the system

The `vx` user (password `vx`, passwordless sudo) logs in automatically. The repos are in `~/code`. Set your git identity, and switch the remotes to SSH if you'll push.

- **VxDev Launcher**: in the panel and the menu, and it opens at login. Pick a version (a branch, tag, commit or `pr/123`, with quick picks for `main` and recent releases) and an app, then **Build & launch**. For that version it:
  1. checks out the ref (refusing over uncommitted changes unless you tick "stash");
  2. installs that ref's Node, pnpm and Rust;
  3. runs `pnpm install` and fetches the Rust crates (`install:rust-addon`, as vxsuite's CI does);
  4. builds the app (for VxHub/VxDesign, it also starts PostgreSQL and creates or migrates the `design` dev database);
  5. starts its dev servers;
  6. opens `http://localhost:3000` full screen in **kiosk-browser**, with dev tools allowed (VxHub/VxDesign, which are web apps, open in Chromium instead).

  Press **Ctrl+Alt+K** to close kiosk-browser, and **Open app** to bring it back. Output, including kiosk-browser's, streams into the launcher window. **Stop** closes kiosk-browser and the dev servers.
  - **Mock hardware** sets vxsuite's `REACT_APP_VX_USE_MOCK_*` flags, so you can use the app's dev dock without readers, scanners or printers. The checkbox mocks everything or nothing, and **Choose…** picks individual components (e.g. a real printer with mock cards). It's all on by default in a VM and all off on bare metal; the launcher remembers your choice.
  - The **Version** card shows the commit the entered ref points to, and **Current checkout** shows how far the branch is behind `origin`. Both update after **Fetch**; the checkout itself only moves when you build & launch.
  - The same flow works from a terminal: `vxdev-run v4.1.1 scan`, with any `REACT_APP_VX_*` flags set in the environment. Then run `KIOSK_BROWSER_URL=http://localhost:3000 kiosk-browser`.
- **Per-ref toolchains** (`vx-toolchain`):
  - Node comes from `.nvmrc` (nodejs.org tarball, verified against `SHASUMS256.txt`).
  - pnpm comes from `packageManager`. Older refs without it get the newest pnpm of the major that `engines.pnpm` or the lockfile version implies.
  - Rust comes from `rust-toolchain.toml` (rustup).
  - Each version is kept side by side in `/opt/vxdev/toolchains`, so switching between refs is quick after the first time.
  - New terminals pick up the current checkout's versions through `~/.bashrc`. After switching refs in a terminal you're already in, run `eval "$(vx-toolchain env)"`.
- **kiosk-browser** is built from `~/code/kiosk-browser` and installed as a `.deb`. To rebuild it at another ref, run `vxdev-setup-kiosk-browser <ref>`.
- **DeskPro (InoTec SCAMAX) for VxCentralScan**: the vendor driver is private, so the build only includes it when given `--deskpro-driver`. Keep the tarball in `private/`, which git ignores. The 2026-10-02 `install_scamaxusb3.tar.gz` is the one vxsuite-complete-system's `setup-machine.sh` expects (it's on the vxsuite VM under `~/projects/deskpro/`). On an existing system, run `sudo vxdev-install-deskpro-driver install_scamaxusb3.tar.gz`, which follows the same steps as `setup-machine.sh`. Then pick VxCentralScan in the launcher and tick **Use a real DeskPro scanner**: it sets `REACT_APP_VX_USE_DESKPRO_CENTRAL_SCANNER=TRUE` and leaves the central scanner unmocked, while the other hardware follows the mock checkbox. The scanner needs option code `SCLX` (see `libs/deskpro-scanner/README.md`), and `cd ~/code/vxsuite/libs/deskpro-scanner && pnpm diag probe` checks that the driver loads.
- **VxHub/VxDesign**: run against a local PostgreSQL 16 with auth off. Cloud-backed features (translation, text-to-speech, S3) aren't set up.
- **VS Code** with ESLint, Prettier, rust-analyzer and oxc, and a VotingWorks-purple title and status bar.
- **Nix** (multi-user, flakes), for Nix-based tooling such as `spike/nix`.
- **Tailscale**: run `sudo tailscale up` once to join your tailnet.
- **Desktop**: XFCE with **kitty** as the terminal (the panel button opens it in `~/code/vxsuite`). The screen doesn't lock or blank, touchpads use natural scrolling, and Chromium and kiosk-browser use the desktop portal's file dialog, because their own GTK dialog treats double-click or Enter as cancel.
- **Branding**: VotingWorks wordmark and mark (from `libs/ui`), purple wallpaper, login screen and panel.

## Layout

| Path | What it is |
| --- | --- |
| `build.sh` | Host: downloads and verifies the base image, runs provisioning in QEMU, writes the qcow2 and manifest |
| `pins.env`, `update-pins.sh` | Pinned versions and hashes of everything the build downloads, and the script that updates them |
| `run.sh` | Host: boots an image in a QEMU window |
| `flash.sh` | Host: writes an image to a disk or USB stick for bare metal |
| `test.sh` / `test.py` | Host: boots an image headless and runs the launcher end to end through the guest agent, saving screenshots. `VXDEV_TEST_OVMF=<OVMF.fd>` boots with UEFI |
| `guest/provision.sh` | Guest, as root: everything that goes into the image |
| `guest/bin/` | `vx-toolchain`, `vxdev-checkout`, `vxdev-run`, `vxdev-db`, `vxdev-setup-vxsuite`, `vxdev-setup-kiosk-browser`, `vxdev-install-deskpro-driver`, `vxdev-launcher`, `vxdev-session`, `vxdev-growroot`, `vxdev-install-to-disk` |
| `guest/launcher/` | The launcher: `server.py` (Python stdlib, `127.0.0.1:4567`) and `index.html` |
| `guest/branding/`, `guest/desktop/`, `guest/skel/` | Wallpaper and icons, LightDM/autostart/systemd units, default XFCE and VS Code settings |

## Not done

- USB passthrough to VMs (use virt-manager, or install on bare metal).
