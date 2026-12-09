#!/usr/bin/env bash
# Offline phase: import the signed USB cache into <store-root> and build.
# Run with no network, e.g. `unshare --map-auto --map-root-user -n ./offline-build.sh ...`.
# Imports everything up front: Nix disables all substituters, even file://, when it sees no network.
# usage: offline-build.sh <usb-cache-dir> <store-root> <pubkey-file> <installable>...
set -eu
usb=$1 store=$2 key=$(cat "$3"); shift 3
nix copy --all --from "file://$usb" --to "$store" --trusted-public-keys "$key"
nix build --store "$store" --option build-users-group '' --option substitute false --no-link --print-out-paths "$@"
