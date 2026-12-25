#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/keyfoldpassword.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p modules "$scratch/database"
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules \
    Sources/GPG.swift Sources/History.swift Sources/Vault.swift tests/HistoryPasswordTests.swift -o "$scratch/tests"
"$scratch/tests" "$scratch/database"
