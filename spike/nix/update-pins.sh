#!/usr/bin/env bash
# Adds pins.json entries for whatever versions the locked vxsuite and
# kiosk-browser inputs use. Run after bumping either; online only.
set -euo pipefail
cd "$(dirname "$0")"
jq() { nix run nixpkgs#jq -- "$@"; }

input() { nix eval --raw --impure --expr "(builtins.getFlake (toString ./.)).inputs.$1.outPath"; }
src=$(input vxsuite)
kiosk=$(input kiosk-browser)
pins=pins.json

sri() { nix hash convert --hash-algo sha256 --to sri "$1"; }
set_pin() { # <jq path> <value>
  jq --arg v "$2" "$1 = \$v" "$pins" > "$pins.tmp" && mv "$pins.tmp" "$pins"
}
has_pin() { jq -e "$1 != null" "$pins" > /dev/null; }
# Builds an attribute whose pin is a placeholder and prints the hash Nix reports.
hash_from_mismatch() {
  nix build --no-link ".#$1" 2>&1 | sed -n 's/^ *got: *//p' | head -1
}
placeholder=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=

node=$(tr -d '[:space:]' < "$src/.nvmrc")
if ! has_pin ".nodejs[\"$node\"]"; then
  echo "Node.js $node"
  set_pin ".nodejs[\"$node\"]" "$(sri "$(nix-prefetch-url "https://nodejs.org/dist/v$node/node-v$node.tar.xz" 2>/dev/null)")"
fi

pin_pnpm() { # <version> <attr whose cargoDeps to build>
  if ! has_pin ".pnpm[\"$1\"]"; then
    echo "pnpm $1"
    set_pin ".pnpm[\"$1\"].srcHash" \
      "$(sri "$(nix-prefetch-url --unpack "https://github.com/pnpm/pnpm/archive/refs/tags/v$1.tar.gz" 2>/dev/null)")"
    set_pin ".pnpm[\"$1\"].cargoHash" "$placeholder"
    set_pin ".pnpm[\"$1\"].cargoHash" "$(hash_from_mismatch "$2")"
  fi
}
pin_pnpm_store() { # <repo dir> <attr of its pnpm store>
  local lock
  lock=$(sha256sum "$1/pnpm-lock.yaml" | cut -d' ' -f1)
  if ! has_pin ".pnpmDeps[\"$lock\"]"; then
    echo "pnpm store for $2 (lockfile $lock)"
    set_pin ".pnpmDeps[\"$lock\"]" "$placeholder"
    set_pin ".pnpmDeps[\"$lock\"]" "$(hash_from_mismatch "$2")"
  fi
}
pin_pnpm "$(jq -r .packageManager "$src/package.json" | sed 's/^pnpm@//')" pnpm.cargoDeps
pin_pnpm_store "$src" pnpmDeps
pin_pnpm "$(jq -r .packageManager "$kiosk/package.json" | sed 's/^pnpm@//')" kiosk-browser.pnpm.cargoDeps
pin_pnpm_store "$kiosk" kiosk-browser.pnpmDeps

electron=$(nix eval --raw .#electron.version)
if ! has_pin ".electron[\"$electron\"]"; then
  echo "Electron $electron"
  set_pin ".electron[\"$electron\"]" "$(sri "$(nix-prefetch-url \
    "https://github.com/electron/electron/releases/download/v$electron/electron-v$electron-linux-x64.zip" 2>/dev/null)")"
fi

pw=$(jq -r .dependencies.playwright "$src/libs/printing/package.json")
if ! has_pin ".playwright[\"$pw\"]"; then
  echo "Playwright $pw"
  tmp=$(mktemp -d)
  curl -sSfL "https://registry.npmjs.org/playwright-core/-/playwright-core-$pw.tgz" \
    | tar -xz -C "$tmp" package/browsers.json
  rev=$(jq -r '.browsers[] | select(.name == "chromium-headless-shell") | .revision' "$tmp/package/browsers.json")
  rm -rf "$tmp"
  set_pin ".playwright[\"$pw\"].chromiumRevision" "$rev"
  set_pin ".playwright[\"$pw\"].headlessShellHash" "$(sri "$(nix-prefetch-url --unpack \
    "https://cdn.playwright.dev/dbazure/download/playwright/builds/chromium/$rev/chromium-headless-shell-linux.zip" 2>/dev/null)")"
fi

git diff --stat -- "$pins" || true
