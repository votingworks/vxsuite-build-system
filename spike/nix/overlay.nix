# Everything VotingWorks adds on top of the pinned nixpkgs, under `pkgs.vx`.
#
# Versions come from the vxsuite repo itself (.nvmrc, packageManager,
# rust-toolchain.toml, the playwright dependency); pins.json maps each version
# to the hashes Nix needs. A version bump in vxsuite without a matching pin
# fails evaluation with a message saying what to add.
{
  vxsuite,
  kiosk-browser,
  vxsuite-complete-system,
}:
final: prev:
let
  inherit (prev) lib;
  pins = lib.importJSON ./pins.json;

  pin =
    table: key: what:
    table.${key} or (throw "pins.json: no ${what} for ${key} (run ./update-pins.sh)");

  packageJson = lib.importJSON "${vxsuite}/package.json";
  printingPackageJson = lib.importJSON "${vxsuite}/libs/printing/package.json";

  nodeVersion = lib.trim (builtins.readFile "${vxsuite}/.nvmrc");
  pnpmVersion = lib.removePrefix "pnpm@" packageJson.packageManager;
  rustVersion =
    (builtins.fromTOML (builtins.readFile "${vxsuite}/rust-toolchain.toml")).toolchain.channel;
  playwrightVersion = printingPackageJson.dependencies.playwright;

  kioskPackageJson = lib.importJSON "${kiosk-browser}/package.json";
  # The exact Electron the lockfile resolved, e.g. `  electron@44.9.2:`.
  electronVersion = lib.head (
    lib.concatMap (l: lib.defaultTo [ ] (builtins.match "  electron@([0-9.]+):" l)) (
      lib.splitString "\n" (builtins.readFile "${kiosk-browser}/pnpm-lock.yaml")
    )
  );
in
{
  vx = lib.makeScope final.newScope (self: {
    src = vxsuite;
    inherit
      nodeVersion
      pnpmVersion
      rustVersion
      playwrightVersion
      ;

    # nixpkgs' Node is used as is when it matches .nvmrc; otherwise it is
    # rebuilt from the pinned upstream tarball.
    nodejs-slim =
      if prev.nodejs-slim_24.version == nodeVersion then
        prev.nodejs-slim_24
      else
        prev.nodejs-slim_24.overrideAttrs {
          version = nodeVersion;
          src = final.fetchurl {
            url = "https://nodejs.org/dist/v${nodeVersion}/node-v${nodeVersion}.tar.xz";
            hash = pin pins.nodejs nodeVersion "Node.js source hash";
          };
        };
    nodejs = prev.nodejs_24.override { inherit (self) nodejs-slim; };

    mkPnpm =
      version:
      let
        p = pin pins.pnpm version "pnpm hashes";
      in
      (prev.pnpm_12.override { inherit (self) nodejs-slim; }).overrideAttrs (
        finalAttrs: prevAttrs: {
          inherit version;
          src = final.fetchFromGitHub {
            owner = "pnpm";
            repo = "pnpm";
            tag = "v${version}";
            hash = p.srcHash;
          };
          cargoPatches = [ ];
          patches = [ ];
          cargoDeps = final.rustPlatform.fetchCargoVendor {
            inherit (finalAttrs) src;
            name = "pnpm-${version}-vendor";
            hash = p.cargoHash;
          };
          buildInputs = prevAttrs.buildInputs ++ [ final.zstd ];
          doInstallCheck = false;
        }
      );
    pnpm = self.mkPnpm pnpmVersion;

    # The output name carries the lockfile hash, so a changed lockfile can never
    # silently reuse a stale download.
    mkPnpmDeps =
      {
        name,
        src,
        pnpm,
      }:
      let
        lockHash = builtins.hashFile "sha256" "${src}/pnpm-lock.yaml";
      in
      final.fetchPnpmDeps {
        pname = "${name}-${builtins.substring 0 12 lockHash}";
        version = "0";
        inherit src pnpm;
        fetcherVersion = 5;
        hash = pin pins.pnpmDeps lockHash "pnpm store hash for ${name}'s pnpm-lock.yaml";
      };

    # Official rustup binaries for the toolchain vxsuite pins.
    rust = final.rust-bin.stable.${rustVersion}.minimal;

    playwright-chromium-headless-shell = self.callPackage ./pkgs/playwright-chromium-headless-shell.nix {
      inherit (pin pins.playwright playwrightVersion "Playwright browser pins")
        chromiumRevision
        headlessShellHash
        ;
    };

    pnpmDeps = self.mkPnpmDeps {
      name = "vxsuite";
      src = vxsuite;
      inherit (self) pnpm;
    };

    # Each crate is its own download, checked against the Cargo.lock checksums.
    cargoVendor = final.symlinkJoin {
      name = "vxsuite-cargo-vendor";
      paths =
        map
          (
            f:
            final.rustPlatform.importCargoLock {
              lockFile = builtins.path {
                path = "${vxsuite}/${f}";
                name = "Cargo.lock";
              };
            }
          )
          [
            "Cargo.lock"
            "libs/pdi-scanner/rust/Cargo.lock"
            "libs/deskpro-scanner/rust/Cargo.lock"
            "libs/ballot-interpreter/rust/Cargo.lock"
          ];
    };

    # Upstream's prebuilt Electron (as kiosk-browser's .deb uses), patched for Nix
    # by nixpkgs' own electron-bin recipe.
    inherit electronVersion;
    electron =
      final.callPackage "${final.path}/pkgs/development/tools/electron/binary/generic.nix" { }
        electronVersion
        {
          x86_64-linux = pin pins.electron electronVersion "Electron zip hash";
          headers = throw "Electron headers not pinned";
        };

    kiosk-browser = self.callPackage ./pkgs/kiosk-browser.nix {
      src = kiosk-browser;
      version = kioskPackageJson.version;
      pnpm = self.mkPnpm (lib.removePrefix "pnpm@" kioskPackageJson.packageManager);
    };

    openssl-fips-provider = self.callPackage ./pkgs/openssl-fips-provider.nix {
      version = pins.opensslFips.version;
      inherit (pins.opensslFips) hash;
    };

    # nixpkgs' OpenSSL with the validated FIPS provider and the TPM provider in
    # its modules dir, reading the system config from /etc/ssl like Debian's.
    openssl = final.openssl.override {
      providers = [
        {
          name = "fips";
          package = self.openssl-fips-provider;
        }
        {
          name = "tpm2";
          package = final.tpm2-openssl;
        }
      ];
      conf = final.writeText "openssl.cnf" ".include /etc/ssl/openssl.cnf\n";
    };

    completeSystem = vxsuite-complete-system;
    app-scripts = self.callPackage ./pkgs/app-scripts.nix { src = vxsuite-complete-system; };

    mkApp = app: self.callPackage ./pkgs/vxsuite-app.nix { inherit app; };
    vxscan = self.mkApp "scan";
  });
}
