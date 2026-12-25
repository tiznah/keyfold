#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
app="$1"
scratch=$(mktemp -d /private/tmp/keyfold-release.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
mkdir -p modules
ditto --norsrc --noextattr "$app" "$scratch/Keyfold.app"
app="$scratch/Keyfold.app"
bin="$app/Contents/MacOS/Keyfold"
engine="$app/Contents/Resources/Engine"
codesign --verify --strict --deep "$app"
codesign -dv --verbose=4 "$app" 2>&1 | grep -F '(adhoc,runtime)'
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = 4.1
python3 tests/dependencies.py "$engine"
nm -u "$bin" > "$scratch/symbols"
grep -qx _SecItemCopyMatching "$scratch/symbols"
grep -qx _setrlimit "$scratch/symbols"
if grep -E '^_(connect|socket|bind|listen|sendto|getaddrinfo|SecItemAdd|SecItemDelete|SecItemUpdate)$|URLSession|NSOpenPanel|NSSavePanel|NSUserDefaults' "$scratch/symbols"; then
    echo 'FAIL  Review unexpected external or persistence API in app executable'
    exit 1
fi
echo "PASS  Release imports contain the migration reader and no listed writers, network clients or file panels"
swiftc -module-cache-path modules Sources/EngineIntegrity.swift tests/EngineCheck.swift -o "$scratch/check"
"$scratch/check" "$engine"
# Change only an inert resource in this throwaway copy.
printf '\n' >> "$engine/pinentry-mac.app/Contents/Resources/en.lproj/Localizable.strings"
if "$scratch/check" "$engine" > /dev/null; then
    echo 'FAIL  Runtime check accepted changed resources'
    exit 1
fi
echo "PASS  Changed Pinentry resource rejected by the startup validator"
