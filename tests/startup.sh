#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/keyfold-startup.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p modules
ditto --norsrc --noextattr "$1" "$scratch/Keyfold.app"
codesign --verify --strict --deep "$scratch/Keyfold.app"
swiftc -parse-as-library -module-cache-path modules tests/StartupCheck.swift -o "$scratch/check"
"$scratch/check" "$scratch/Keyfold.app/Contents/MacOS/Keyfold" "$scratch"
test ! -e "$scratch/test-home"
