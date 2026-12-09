# One VxSuite app (frontend + backend), built with turbo in the Nix sandbox.
# Ships the repo the way setup-machine.sh does, minus build intermediates.
{
  lib,
  stdenv,
  app,
  src,
  nodejs,
  pnpm,
  rust,
  pnpmDeps,
  cargoVendor,
  playwrightVersion,
  playwright-chromium-headless-shell,
  pnpmConfigHook,
  python3,
  pkg-config,
  autoPatchelfHook,
  node-gyp,
  removeReferencesTo,
  jq,
  cairo,
  pango,
  libjpeg,
  giflib,
  librsvg,
  pixman,
  pcsclite,
  libusb1,
  udev,
}:
stdenv.mkDerivation {
  pname = "vxsuite-${app}";
  version = "0";
  inherit src pnpmDeps;

  # pnpm 12 ignores the hook's `pnpm config set store-dir`.
  prePnpmInstall = ''
    export pnpm_config_store_dir="$STORE_PATH"
  '';

  nativeBuildInputs = [
    nodejs
    pnpm
    pnpmConfigHook
    rust
    python3
    pkg-config
    autoPatchelfHook
    node-gyp
    removeReferencesTo
    jq
  ];
  buildInputs = [
    cairo
    pango
    libjpeg
    giflib
    librsvg
    pixman
    pcsclite
    libusb1
    udev
    stdenv.cc.cc.lib
  ];

  env = {
    TURBO_TELEMETRY_DISABLED = "1";
    TURBO_NO_UPDATE_NOTIFIER = "1";
    DO_NOT_TRACK = "1";
    # node-gyp would otherwise download headers.
    npm_config_nodedir = nodejs;
    PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD = "1";
    # pcsclite's binding.gyp expects winscard.h on the default include path.
    NIX_CFLAGS_COMPILE = "-I${lib.getDev pcsclite}/include/PCSC";
    # Keep vendored crate paths out of panic messages and debug info.
    RUSTFLAGS = "--remap-path-prefix=${cargoVendor}=/cargo-vendor";
  };
  # musl variants of prebuilt addons ship alongside the glibc ones.
  autoPatchelfIgnoreMissingDeps = [ "libc.musl-x86_64.so.1" ];

  preBuild = ''
    for tool in "node:v$(< .nvmrc)" "pnpm:$(jq -r '.packageManager | ltrimstr("pnpm@")' package.json)"; do
      actual=$(''${tool%%:*} --version)
      if [[ $actual != "''${tool#*:}" ]]; then
        echo "''${tool%%:*} is $actual, vxsuite wants ''${tool#*:}" >&2
        exit 1
      fi
    done

    mkdir -p $HOME/.cargo
    cat > $HOME/.cargo/config.toml <<EOF
    [net]
    offline = true
    [source.crates-io]
    replace-with = "vendored"
    [source.vendored]
    directory = "${cargoVendor}"
    EOF

    # npm packages ship prebuilt ELF binaries (turbo, esbuild, tsgo, ...).
    autoPatchelf node_modules

    pnpm rebuild

    patchShebangs --build apps libs script

    revision=$(jq -r '.browsers[] | select(.name == "chromium-headless-shell") | .revision' \
      node_modules/.pnpm/playwright-core@${playwrightVersion}/node_modules/playwright-core/browsers.json)
    if [[ ! -d ${playwright-chromium-headless-shell}/chromium_headless_shell-$revision ]]; then
      echo "playwright-core ${playwrightVersion} wants chromium revision $revision; update pins.json" >&2
      exit 1
    fi
  '';

  buildPhase = ''
    runHook preBuild
    pnpm exec turbo run build:self --filter=./apps/${app}/frontend --filter=./apps/${app}/backend
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    # Like setup-machine.sh: no other-product apps, cargo targets or turbo cache.
    rm -rf apps/hub apps/pollbook
    find . -name node_modules -prune -o -type d \( -name target -o -name .turbo \) -prune -exec rm -rf {} +

    # node-gyp intermediates record compiler and python paths.
    find node_modules/.pnpm -path '*/build/*' \
      \( -name config.gypi -o -name '*.d' -o -name '*.o' -o -name '*.mk' -o -name Makefile \) -delete
    find node_modules/.pnpm -path '*/build/Release/obj.target' -prune -exec rm -rf {} +
    find node_modules/.pnpm -path '*/build/Release/.deps' -prune -exec rm -rf {} +
    # libstdc++ assert strings name gcc's headers.
    find node_modules/.pnpm -name '*.node' -exec remove-references-to -t ${stdenv.cc.cc} {} +

    # Production OpenSSL layout (see modules/fips.nix), as setup-machine.sh does.
    sed -i 's|^\.include /etc/ssl/openssl\.cnf$|.include /etc/ssl/openssl.default.cnf|' \
      libs/auth/config/openssl.vx.cnf
    # The image's dm-verity root hash is systemd's usrhash=, not Debian's verity.hash=.
    substituteInPlace libs/auth/src/intermediate-scripts/compute-system-hash \
      --replace-fail "-F'verity.hash='" "-F'usrhash='"

    mkdir -p $out
    cp -a . $out/vxsuite

    # Crate source paths that --remap-path-prefix doesn't reach.
    grep -rlF --null ${cargoVendor} $out | tee >(tr '\0' '\n' | sed "s|^$out/|cargo-vendor reference: |" >&2) \
      | xargs -0r remove-references-to -t ${cargoVendor}
    runHook postInstall
  '';

  dontStrip = true;

  # Fail the build if the toolchain leaks into the image.
  disallowedReferences = [
    stdenv.cc.cc
    python3
    rust
    cargoVendor
    pnpm
    src
  ];

  passthru = {
    inherit app;
    playwrightBrowsers = playwright-chromium-headless-shell;
  };
}
