#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/keyfold-pixels.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p modules
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules Sources/PixelPortrait.swift tests/AvatarCheck.swift -o "$scratch/test"
"$scratch/test" "$scratch/face.png" > "$scratch/first"
"$scratch/test" "$scratch/face.png" > "$scratch/second"
cmp "$scratch/first" "$scratch/second"
cat "$scratch/first"
echo "PASS  Identical portrait in two independent processes"
