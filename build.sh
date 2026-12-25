#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build modules
runtime="$PWD/runtime"
if [[ ! -x "$runtime/Engine/gpg" ]]; then runtime="$PWD/../Keyfold.app/Contents/Resources"; fi
if [[ ! -x "$runtime/Engine/gpg" || ! -d "$runtime/Licenses" ]]; then
    echo "Build the pinned engine with python3 runtime/assemble.py or supply a trusted sibling Keyfold.app." >&2
    exit 1
fi
# Sign outside synchronized folders. Finder metadata added by cloud providers
# can otherwise invalidate the strict signing preflight on a new app.
staging=$(mktemp -d "${TMPDIR:-/tmp}/KeyfoldBuild.XXXXXXXX")
trap 'rm -rf -- "$staging"' EXIT
app="$staging/Keyfold.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -DPERSONAL -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -O -whole-module-optimization \
    -module-name Keyfold Sources/*.swift -o "$app/Contents/MacOS/Keyfold"
cp Resources/Info.plist "$app/Contents/"
mkdir -p "$staging/Keyfold.iconset"
swiftc -module-cache-path modules -parse-as-library Sources/Art.swift Tools/Icon.swift -o "$staging/render-icon"
"$staging/render-icon" "$staging/Keyfold.iconset"
/usr/bin/iconutil -c icns "$staging/Keyfold.iconset" -o "$app/Contents/Resources/Keyfold.icns"
ditto --norsrc --noextattr "$runtime/Engine" "$app/Contents/Resources/Engine"
ditto --norsrc --noextattr "$runtime/Licenses" "$app/Contents/Resources/Licenses"
swiftc -module-cache-path modules Sources/EngineIntegrity.swift tests/EngineCheck.swift -o "$staging/check"
"$staging/check" "$app/Contents/Resources/Engine"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --options runtime --timestamp=none "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto --norsrc --noextattr "$app" build/Keyfold.app
codesign --verify --verbose=2 build/Keyfold.app
echo "Built build/Keyfold.app"
