#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/keyfoldvault.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p modules
# PREVIEW removes the system Keychain reader. Only synthetic archives are used.
swiftc -DPREVIEW -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules \
    Sources/GPG.swift Sources/History.swift Sources/Vault.swift tests/VaultCheck.swift -o "$scratch/tests"
"$scratch/tests" "$scratch"
