# Spike: Nix-built trusted build images

Experiments to check whether NixOS can produce VxSuite trusted build images, and what that buys us for reproducibility and the online/offline split. Everything here was run on a NixOS host (32 cores) on 2026-12-07 against nixpkgs `nixos-26.11` and vxsuite `bb49ccb3c5` (main).

## Layout

There is no nixpkgs fork. The equivalent of today's apt snapshot is the nixpkgs revision in `flake.lock`; the equivalent of our aptly repo is `overlay.nix`, which only overrides leaves (Node, pnpm, Rust, Playwright's Chromium) and leaves the rest of nixpkgs' binaries usable from cache.nixos.org.

| File | What it is |
| --- | --- |
| `flake.nix` / `flake.lock` | Pins nixpkgs, rust-overlay and the vxsuite, kiosk-browser and vxsuite-complete-system commits; defines `vxscan` and `vxscan-qa` machines and the `image-*` outputs |
| `overlay.nix` | `pkgs.vx.*`: toolchain versions read from vxsuite itself (`.nvmrc`, `packageManager`, `rust-toolchain.toml`, the `playwright` dependency); the pnpm store and Cargo crates as fixed-output fetches |
| `pins.json` | Hashes for those versions, keyed by version (and by lockfile hash for the pnpm store) |
| `update-pins.sh` | Online: adds any missing `pins.json` entries for the locked vxsuite commit |
| `pkgs/vxsuite-app.nix` | Builds one app with turbo in the sandbox (`mkApp "scan"`) |
| `pkgs/playwright-chromium-headless-shell.nix` | The exact Chromium build vxsuite's Playwright expects, from Playwright's CDN |
| `pkgs/openssl-fips-provider.nix` | OpenSSL 3.0.9's FIPS provider (`fips.so`) from the pristine tarball |
| `pkgs/kiosk-browser.nix` | kiosk-browser, packaged like its `build-deb.sh` (tsc + electron-packager from the pinned Electron zip) |
| `pkgs/app-scripts.nix` | vxsuite-complete-system's `app-scripts` (`pactl.sh`, `paplay.sh`) with a fixed `PATH` |
| `modules/fips.nix` | The `/etc/ssl/openssl.cnf` → `/vx/config/openssl.cnf` chain libs/auth expects, first-boot `fipsinstall` |
| `modules/kiosk.nix` | X + openbox + kiosk-browser on tty1 as `vx-ui` |
| `modules/appliance.nix` | Shared appliance: UKI, dm-verity erofs `/nix/store`, tmpfs `/`, TPM-encrypted `/var` created on first boot; `vx.machineType`, `vx.qa`; `/vx/config` machine files, sudoers, pcscd polkit rule |
| `modules/vxscan.nix` | VxScan services |
| `flash.sh` | Writes a built image to a machine's internal disk (e.g. from the VxDev stick or another live USB) |
| `sign-image.sh` | `sign`: Secure Boot–signs a built image's UKI with a key held outside Nix; `verify`: checks a signed image is the reproducible one plus that signature |
| `boot-test.sh` / `.py` | Boots an image in QEMU with OVMF + swtpm and checks verity/LUKS/app/Playwright over serial (`CORRUPT=` flips bytes first, `QEMU_CPU=` picks the CPU model, `DISK_IF=nvme` attaches the disk as NVMe, `DISK_GROW=` sets the free space for `/var`, `SB_KEYS=` enforces Secure Boot with only those keys enrolled, `EXPECT_REJECT=` expects the firmware to refuse the image) |
| `online-export.sh` / `offline-build.sh` | Online phase writes a signed `file://` binary cache ("the USB"); offline phase imports it and builds with no network |

Version bumps:
- **vxsuite** (incl. its Node/pnpm/Rust/Playwright versions): move the `vxsuite` rev in `flake.nix`, run `./update-pins.sh`. A version with no pin fails evaluation with `pins.json: no … for … (run ./update-pins.sh)`, and the app build checks `node`/`pnpm --version` and Playwright's browser revision against vxsuite.
- **OS packages**: `nix flake update nixpkgs`.

## Results

1. **The image works.** UKI boots directly from the ESP in ~12 s. `/nix/store` is erofs behind dm-verity and is read-only. On first boot systemd-repart creates `/var` and encrypts it to the TPM; boot 2 unlocks it with no prompt and the data persists. The cmdline carries `usrhash=<root hash>`, known at build time, so the SHV is known before the image is ever booted (no on-machine lockdown step).
2. **Tamper detection works.** Flipping bytes in the store partition gives `device-mapper: verity: data block … is corrupted` and boot stops. (Production would add reboot-on-error.)
3. **VxScan builds in the sandbox with no network.** Rust addons, `pdictl`, and the native npm modules compile from source; turbo build ~1 min. The backend starts from the read-only store and runs its scanner state machine; on the QA image `vx-playwright-smoke` renders a PDF through `playwright` with Chromium 140.0.7339.186 (headless shell rev 1193, what vxsuite's Playwright 1.55.1 expects).
4. **Bit-for-bit reproducibility.** `nix build --rebuild` of the system, the app (also with different parallelism) and the disk image: identical. Online vs offline (fresh store, no network, rebuilding all VotingWorks derivations from the USB): same image SHA-256 and verity root hash.
5. **The online/offline split maps cleanly onto Nix.** Fixed-output derivations are exactly the "online" downloads (each pinned by hash); everything else builds in a sandbox with no network anyway. The USB is a signed binary cache (7.7 GB zstd for VxScan). Swapped NARs and untrusted signatures are rejected on import.
6. **Debian control.** `mmdebstrap` from snapshot.debian.org with `SOURCE_DATE_EPOCH`, run twice, differs only in the random snakeoil key/cert. Debian packages are nearly reproducible too; our ansible-on-a-live-VM pipeline is what isn't.

## Size vs Debian

Debian reference: VxCentralScan QA image (`offline-deskpro-pr`), after setup-machine (includes X, kiosk-browser, FIPS OpenSSL). Nix: VxScan QA image, headless (first round) and with FIPS + kiosk (second round).

| | Debian | Nix, headless | Nix, FIPS + kiosk |
| --- | --- | --- | --- |
| Root filesystem / store | 9.0 GB LV (whole LV verity-hashed), 6.04 GB used | 2.7 GiB closure (602 paths); erofs 1.5 GB lz4hc | 4.1 GiB closure (790 paths); erofs **2.2 GB** lz4hc |
| OS part | `/usr` 3.43 GB, 1,136 packages | ~1.3 GiB | ~2.4 GiB |
| App | `/vx/code` 1.73 GB (vxsuite 1.39 GB + Chromium 336 MB) | 1.0 GiB app + 321 MiB Chromium | same + kiosk-browser 282 MiB |
| Disk image | 17.8 GB allocated (incl. 7.5 GB build tree removed at shutdown) | 1.83 GB raw (lz4hc), ~1.1 GB zstd | **2.57 GB** raw (lz4hc), 1.65 GB zstd |

- The app shrank from 2.8 GiB (first spike) to 1.0 GiB by dropping other apps, `target/`, `.turbo` and node-gyp intermediates. `pnpm deploy --prod`-style pruning of dev deps would cut more, for either pipeline.
- ~330 MiB of the OS part is CUPS defaults (python3, samba, perl, mupdf, ghostscript via cups-filters and extra backends); trimming those to the drivers we use is the next easy win.
- lz4hc erofs boots fine (both boots pass) and costs nothing at build time worth noting.
- The kiosk's biggest cost is mesa (272 MiB) plus the LLVM it links for software GL (550 MiB). Debian ships mesa and libLLVM too; a mesa built with only the drivers we need (e.g. iris + llvmpipe-less) would shrink it.

## FIPS

Same shape as the Debian build, with one difference: the FIPS module is loaded by a newer, maintained OpenSSL instead of a full OpenSSL 3.0.9 install.

- `vx.openssl` is nixpkgs' OpenSSL 3.5.9 built with nixpkgs' own `providers` option, which copies the validated **OpenSSL 3.0.9 FIPS provider** (built from the upstream tarball with `./Configure enable-fips`) and `tpm2-openssl` into its modules dir. That is what Debian does by copying `fips.so` into the system modules dir, and it's the setup OpenSSL documents for using a validated 3.0 module with later 3.x releases. Only this one package is rebuilt; nothing else in nixpkgs changes.
- nixpkgs' OpenSSL reads its config from its own store path; `vx.openssl`'s is a one-line `.include /etc/ssl/openssl.cnf`. From there the chain is the one `setup-machine.sh` builds: `/etc/ssl/openssl.cnf` → `/vx/config/openssl.cnf` (on `/var`, reset at boot) → `/etc/ssl/openssl.default.cnf` (the build-system's `openssl-3.0.9.cnf`, `fips=yes`) or libs/auth's `openssl.vx-tpm.cnf`. libs/auth's `manage-openssl-config` symlink swap works unchanged, and the app build applies `setup-machine.sh`'s `openssl.vx.cnf` include fix.
- `vx-fips-install.service` runs `openssl fipsinstall` on first boot and writes `/vx/config/fipsmodule.cnf` (like `fipsinstall.sh`).
- Checked on the booted image: all self-tests pass, `openssl list -providers` shows `OpenSSL FIPS Provider 3.0.9` active, SHA-256 works and MD5 is refused; with the TPM config swapped in, the `tpm2` provider generates a P-256 key in the (sw)TPM and exports its public key.
- `fips.so` and `vx.openssl` both rebuild bit-for-bit.
- Not done: Node's own crypto (as on Debian, Node doesn't use the system config), strongswan's `fips_mode`.

## kiosk-browser

- **Package:** the same steps as kiosk-browser's `build-deb.sh`: its lockfile's pnpm (12.9.1, a second pinned pnpm) installs deps offline, `tsc`, then `electron-packager --electron-zip-dir` with the Electron 44.9.2 zip pinned by hash (matches upstream `SHASUMS256.txt`). The output is the packager's `app.asar` dropped into nixpkgs' ELF-patched copy of that same Electron zip, with the binary renamed so `app.isPackaged` is true (devtools stay off). Rebuilds bit-for-bit.
- **Session:** like Debian's getty autologin → `startx` → xinitrc: a systemd unit starts X on tty1 as `vx-ui` with a logind session, the xinitrc loops kiosk-browser at `http://localhost:3000/` and execs `openbox-session`. `vx-scan-frontend` runs the frontend's `prodserver`, both services source complete-system's own `read-vx-machine-config.sh`, and the `/vx/config` files are build-time facts (read-only, from the store) plus a per-machine `machine-id` on `/var`.
- **Result:** in QEMU the kiosk shows VxScan's real "Card Reader Not Detected" screen (correct with no reader attached). The test boots with an HDA sound card and replaces `set-card-profile` at runtime, because VxScan switches to an HDMI audio profile that QEMU can't emulate.

Gnarly bits, in order of discovery:
- The stdenv fixup's RUNPATH shrinking strips every library Electron `dlopen`s (libGL, pulse, vulkan, …): GPU init failed with `Could not dlopen libGL.so.1`. Needs `dontPatchELF`.
- The backend's start waits on audio: `sudo /vx/code/app-scripts/pactl.sh` (needs complete-system's `app-scripts`, the sudoers rules, PulseAudio for `vx-ui`, and `/run/wrappers/bin` on `PATH`; NixOS defaults to PipeWire with X).
- NixOS's pcscd lets non-root clients in only with polkit authorization (`SCardEstablishContext: Access denied`), so the image has a polkit rule for `vx-services`.
- The app needs the `/vx/config` / `/vx/code` metadata files and `VX_CONFIG_ROOT`, otherwise "Something went wrong".
- X's NixOS defaults are heavy: speech-dispatcher (espeak, mbrola voices, flite: ~800 MiB), the default font set incl. Noto CJK, and Electron's rpath pulling GTK 4 (with GStreamer plugins) and PipeWire. All turned off. VxMark will want a voice back.

## Secure Boot

The Nix build stays unsigned and reproducible; signing is a separate step on whatever machine holds the key, so the private key never enters a build or the store. This is `lockdown.sh`'s `sbsign` step, minus the `objcopy`/`veritysetup` work that the build already did.

- `sign-image.sh sign <unsigned.raw> DB.key DB.crt <signed.raw>` copies the image, pulls `EFI/BOOT/BOOTX64.EFI` out of the ESP with mtools, `sbsign`s it and writes it back (~1 s). `SBSIGN_ENGINE=pkcs11` takes a PKCS#11 URI instead of a key file, for a YubiKey/HSM.
- Signing the UKI covers everything: the kernel, initrd and command line are inside it, and the command line carries `usrhash=`, the dm-verity root hash of the whole `/nix/store`. Nothing else needs signing.
- `sign-image.sh verify <signed.raw> <unsigned.raw> DB.crt` checks the signature, strips it, and checks the result is byte-identical to the reproducible UKI (apart from the PE checksum, which Authenticode doesn't cover) and that every byte outside the ESP matches. So anyone can rebuild the unsigned image from source and confirm a signed release is exactly that plus a signature, without the key.
- Tested in QEMU with Secure Boot enforced (secure-boot OVMF with SMM, only a test PK/KEK/db enrolled, no Microsoft keys):
  - the unsigned image is refused: `BdsDxe: failed to load Boot0002 … Access Denied`;
  - the signed image boots twice: `bootctl` shows `Secure Boot: enabled (user)`, the UKI is measured, and `/var` unlocks from the TPM;
  - a signed image whose UKI command line was edited (the `usrhash`) is refused.
- Key enrollment on hardware is unchanged from "Making Keys.md" (or `sbctl`/`efi-updatevar`). `rekey-via-tpm.sh`'s Secure Boot and PK checks have equivalents in `bootctl status`.

**Open: kernel lockdown.** Debian's kernel turns on `lockdown=integrity` by itself under Secure Boot and its modules are Debian-signed. nixpkgs' kernel does neither: lockdown is `[none]`, and raising it makes `modprobe` fail with `Lockdown: unsigned module loading is restricted`, because nixpkgs builds modules unsigned. The UKI + verity chain already covers every module on disk, so this only matters against a root attacker loading their own module. Options:
1. Load every module the hardware needs at boot, then `security.lockKernelModules` (no more loading) and raise lockdown from a late unit. Cheap, no kernel rebuild.
2. Debian's model: build the kernel trusting a VotingWorks module-signing cert, sign the modules out of band, and feed the detached signatures back in as a pinned input, which keeps the build reproducible. Needs a from-source kernel build (~1 h) per kernel bump.

Also needed: vxsuite's `compute-system-hash` (the vendor menu's system hash, and the SHV) reads Debian's `verity.hash=` from the kernel command line. The Nix image's verity root hash is systemd's `usrhash=`, so the app build patches the script to read that.

## Bumping nixpkgs

`nixos-26.11` hadn't moved since the lock, so the demo goes from a 2026-11-19 commit (`db078c8`) to the locked 2026-12-03 one (`dd3cfca`):

- `nix store diff-closures` lists 39 package changes, all point releases (kernel 6.18.64 → 6.18.66, systemd 262 → 262.2, zlib 1.3.2 → 1.4, openssh 10.6p1 → p2, cups, nss, polkit, …). That list is the human-reviewable changelog for a bump.
- Rebuilt locally: only VotingWorks derivations and NixOS config/glue; everything else is substituted from cache.nixos.org. Building the older pin from scratch took ~17 min plus 12 min for Node.
- The older nixpkgs ships Node 24.22.2 while vxsuite wants 24.22.3, so the overlay builds Node from the pinned nodejs.org tarball (12 min). That exposed a bug worth keeping in mind: nixpkgs' `nodejs_24` is a symlink wrapper around `nodejs-slim_24`, so overriding `src` on the wrapper only renamed it, and the "24.22.3" in the first build was really 24.22.2. The overlay now overrides `nodejs-slim`, and the app build checks `node --version` against `.nvmrc`.

## Edge cases found

- **Nix disables all substituters, even `file://`, when it sees no network interface.** Import the whole cache first (`nix copy --all --from file://...`), as `offline-build.sh` does.
- **Classifying "upstream" paths must be strict.** One upstream output missing from the USB makes the offline side rebuild it and cascades down to the bootstrap. `online-export.sh` aborts on any lookup that isn't a clean 200/404.
- **Stale fixed-output hashes are silently reused.** The pnpm store's name now includes the lockfile hash, so a changed lockfile can't reuse an old store.
- **Overrides can silently not apply** (the Node wrapper above). Build-time version checks catch it.
- **Toolchain paths leak into the runtime closure.** Four Rust artifacts embed vendored crate paths despite `--remap-path-prefix`; node-gyp leaves `config.gypi`/`.d` files pointing at the compiler. The app scrubs them with `remove-references-to`, and `disallowedReferences` (compiler, python, Rust, crates, pnpm, source) fails the build if any slip through.
- **nixpkgs lags pnpm 12** (12.9.0 vs 12.16.1). Built from source; needs `zstd`, `pnpm_config_store_dir`, and `node-gyp`.
- **Debian-shaped assumptions in npm packages:** prebuilt ELF binaries need `autoPatchelf`; musl variants must be ignored; `pcsclite` expects `winscard.h` without `PCSC/`; repo scripts use `#!/usr/bin/env`; the backend shells out to `sudo` and `/vx/code/app-scripts`.
- **Native addons build from source** instead of `prebuild-install` downloads from GitHub: better for trust, but a behavior change to validate.
- **CPU baseline:** oxc's prebuilt `.node` (used by `@votingworks/tsx-hook`) dies with SIGILL on QEMU's `qemu64`; fine with `-cpu host` and physical hardware (QEMU NVMe only so far).
- **perlless profile:** CUPS pulls perl in, so the profile's check is relaxed.
- **Boot disk:** systemd-repart can't infer the disk with a tmpfs root. udev already marks the disk holding the ESP the UKI was booted from (`ID_PART_GPT_AUTO_ROOT_DISK`, from `LoaderDevicePartUUID`), so an initrd rule links it as `/dev/vx-boot-disk`.
- **Full from-source bootstrap** is possible but heavy (2,722 derivations, ~10.5 GiB of sources). Trusting cache.nixos.org binaries is the analog of trusting Debian's `.deb`s.

## Real hardware (QA)

A QA image is written straight onto a machine's internal disk (`sudo ./flash.sh result-qa/vxscan_0.0.1.raw /dev/nvme0n1`, from any live Linux) and boots with Secure Boot off, since it's unsigned. Booting from a USB stick isn't supported. Lessons from the VxDev image (`dev-image/` on `spike/vxdev-image`) applied here:

- **Boot disk:** `/var` is created on whichever disk the firmware booted from (above), instead of `/dev/vda`.
- **Hardware:** redistributable firmware, Intel and AMD microcode, and initrd drivers for NVMe, SATA, USB storage and SD/eMMC. Firmware adds ~0.8 GB to the image (3.56 GB raw).
- **TPM binding:** on HP laptops with VotingWorks' custom Secure Boot keys, turning Secure Boot off changes PCR 7, and the internal VotingWorks install dropped to emergency mode because it couldn't unlock its data. QA images bind `/var` to the TPM with no PCRs (`TPM2PCRs=`) so they survive Secure Boot being toggled. Production images keep the PCR 7 binding.
- **USB:** USBGuard allows every device, like the Debian build's initial rules (the spike only allowed hubs and HID, which would block the scanner, card reader and USB drives). Debian keeps its rules on `/var` for `set-usb-port-status.sh`; here they're read-only.
- **QA access:** boot messages go to the screen as well as serial (`console=tty0` last), and QA images get wired DHCP and SSH as root (`insecure`).

Tested in QEMU with the disk on NVMe, OVMF and swtpm: boot 1 adds `nvme0n1p4` (var, LUKS2) to fill the disk, boot 2 unlocks it from the TPM with the data intact; the backend, frontend and kiosk run and Playwright renders a PDF. Not yet tried on physical hardware.

## TPM2 TOTP and XLibre

- **TPM2 TOTP** (tpm2-totp seals a TOTP secret to PCRs 0,2,4,5,7 so a person can compare the code the machine shows with their phone, which detects firmware/boot tampering). The setup wizard stopped using it in 2022 (complete-system `363bf50`). `reset-totp.sh` is in no menu, and nothing in vxsuite calls it. The Trusted Build still compiles it and grants it in sudoers. It looks safe to drop; nixpkgs has `tpm2-totp` 0.3.0 if it's wanted.
- **XLibre** replaced X.Org (build-system #270) to fix tearing on scroll on newer VxMark/VxScan hardware. The fixes are on xserver's main branch but in no X.Org release. nixpkgs has no XLibre and ships X.Org 21.1.25. Options: package XLibre's xserver in the overlay (an xorg-server override with a new `src`), or backport the relevant patches onto nixpkgs' xserver (modesetting's `TearFree`, for example, is on main but not in 21.1.25). Needs testing on the affected hardware.

## Not covered yet

Kernel lockdown (above), signify / strongswan, the other five apps, XLibre (not in nixpkgs; this uses X.Org 21.1.25, see below), openbox config and the per-device xinitrc tweaks (rotation, brightness, chime), the COTS report (e.g. sbomnix from the closure), CUPS trimming, and real hardware.
