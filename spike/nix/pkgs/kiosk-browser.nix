# Same steps as kiosk-browser's script/build-deb.sh (tsc, then electron-packager
# from a cached Electron zip), then swaps in nixpkgs' ELF-patched copy of that
# same Electron build.
{
  lib,
  stdenv,
  src,
  version,
  pnpm,
  mkPnpmDeps,
  nodejs,
  pnpmConfigHook,
  electron,
  electronVersion,
  makeWrapper,
  wrapGAppsHook3,
  glib,
  gtk3,
  patchelf,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "kiosk-browser";
  inherit version src;

  pnpmDeps = mkPnpmDeps {
    name = "kiosk-browser";
    inherit src pnpm;
  };

  nativeBuildInputs = [
    nodejs
    pnpm
    pnpmConfigHook
    makeWrapper
    wrapGAppsHook3
    patchelf
  ];
  buildInputs = [
    glib
    gtk3
  ];

  env.ELECTRON_SKIP_BINARY_DOWNLOAD = "1";

  prePnpmInstall = ''
    export pnpm_config_store_dir="$STORE_PATH"
  '';

  buildPhase = ''
    runHook preBuild

    mkdir zips
    ln -s ${electron.src} zips/electron-v${electronVersion}-linux-x64.zip

    pnpm exec tsc -p tsconfig.build.json
    pnpm exec electron-packager . kiosk-browser \
      --platform=linux \
      --arch=x64 \
      --electron-version=${electronVersion} \
      --electron-zip-dir="$PWD/zips" \
      --out=dist/packager \
      --ignore='^/(?!(build|node_modules|package\.json)(/|$))' \
      --ignore='^/node_modules/\.(pnpm|modules\.yaml|pnpm-workspace-state)' \
      --quiet

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    dir=$out/lib/kiosk-browser
    mkdir -p $out/lib
    cp -r ${electron.dist} $dir
    chmod -R u+w $dir
    rm $dir/resources/default_app.asar
    cp dist/packager/kiosk-browser-linux-x64/resources/app.asar $dir/resources/
    mv $dir/electron $dir/kiosk-browser
    for f in $dir/kiosk-browser $dir/chrome_crashpad_handler; do
      # Electron uses GTK 3, and audio goes through PulseAudio.
      patchelf --set-rpath "$(patchelf --print-rpath $f | sed "s|${electron.dist}|$dir|g" \
        | tr : '\n' | grep -vE -- '-(gtk4|pipewire)-' | paste -sd:)" $f
    done

    runHook postInstall
  '';

  dontWrapGApps = true;
  preFixup = ''
    makeWrapper $out/lib/kiosk-browser/kiosk-browser $out/bin/kiosk-browser "''${gappsWrapperArgs[@]}"
  '';

  dontStrip = true;
  # Shrinking the RUNPATH would drop everything Electron dlopens (libGL, pulse, ...).
  dontPatchELF = true;
  disallowedReferences = [
    electron
    nodejs
    pnpm
  ];

  passthru = { inherit pnpm; };

  meta.mainProgram = "kiosk-browser";
})
