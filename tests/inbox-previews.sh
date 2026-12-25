#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/keyfold-inbox.XXXXXXXX)
export GNUPGHOME="$scratch/home"
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p modules "$GNUPGHOME"
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization \
    -DPREVIEW Sources/*.swift tests/InboxPreviewCheck.swift -o "$scratch/check"
"$scratch/check" "$GNUPGHOME"
