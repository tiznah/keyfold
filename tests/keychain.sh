#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/keyfoldkey.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p modules
flags=(-target "$(uname -m)-apple-macosx14.0" -module-cache-path modules)
# Inspect the release storage module without loading it or touching Keychain.
swiftc "${flags[@]}" -DPERSONAL -emit-library Sources/GPG.swift Sources/History.swift Sources/Vault.swift \
    -o "$scratch/Storage.dylib"
/usr/bin/nm -u "$scratch/Storage.dylib" > "$scratch/symbols"
swiftc "${flags[@]}" -parse-as-library tests/KeychainCheck.swift -o "$scratch/check"
"$scratch/check" "$scratch/symbols" Sources/*.swift runtime/agent-launcher.c
