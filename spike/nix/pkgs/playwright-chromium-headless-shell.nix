# The exact headless shell build that vxsuite's Playwright version downloads,
# laid out as a PLAYWRIGHT_BROWSERS_PATH directory.
{
  stdenv,
  fetchzip,
  autoPatchelfHook,
  alsa-lib,
  at-spi2-atk,
  expat,
  glib,
  libxcomposite,
  libxdamage,
  libxfixes,
  libxrandr,
  libgbm,
  libgcc,
  libxkbcommon,
  nspr,
  nss,
  chromiumRevision,
  headlessShellHash,
}:
stdenv.mkDerivation {
  pname = "playwright-chromium-headless-shell";
  version = chromiumRevision;

  src = fetchzip {
    url = "https://cdn.playwright.dev/dbazure/download/playwright/builds/chromium/${chromiumRevision}/chromium-headless-shell-linux.zip";
    hash = headlessShellHash;
  };

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [
    alsa-lib
    at-spi2-atk
    expat
    glib
    libxcomposite
    libxdamage
    libxfixes
    libxrandr
    libgbm
    libgcc
    libxkbcommon
    nspr
    nss
  ];

  installPhase = ''
    dir=$out/chromium_headless_shell-${chromiumRevision}
    mkdir -p $dir/chrome-linux
    cp -R . $dir/chrome-linux
    touch $dir/INSTALLATION_COMPLETE $dir/DEPENDENCIES_VALIDATED
  '';
}
