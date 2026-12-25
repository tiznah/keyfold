#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh
scratch=$(mktemp -d /private/tmp/keyfold-privacy.XXXXXXXX)
export GNUPGHOME="$scratch"
cleanup() {
    gpgconf --homedir "$scratch" --kill gpg-agent >/dev/null 2>&1 || true
    rm -rf -- "$scratch"
}
trap cleanup EXIT
mkdir -p modules
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization \
    -DPREVIEW Sources/*.swift tests/PrivacyCheck.swift -o "$scratch/check"
"$scratch/check" "$scratch" "$@"
