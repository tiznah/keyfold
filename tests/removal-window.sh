#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/keyfold-menu.XXXXXXXX)
export GNUPGHOME="$scratch"
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p modules
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization \
    -DPREVIEW Sources/*.swift tests/RemovalWindowCheck.swift -o "$scratch/check"
"$scratch/check" "$scratch" "$@"
