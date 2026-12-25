#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh
engine="${KEYFOLD_TEST_ENGINE:-$PWD/runtime/Engine}"
test -x "$engine/gpg"
export KEYFOLD_TEST_ENGINE="$engine"
unset KEYFOLD_TEST_PINENTRY
scratch=$(mktemp -d /private/tmp/keyfold-offline.XXXXXXXX)
export GNUPGHOME="$scratch/local"
cleanup() {
    for home in "$GNUPGHOME" "$scratch/sender"; do
        [[ -d "$home" ]] || continue
        GNUPGHOME="$home" "$engine/gpg-connect-agent" --homedir "$home" --no-autostart --no-history KILLAGENT /bye >/dev/null 2>&1 || true
        GNUPGHOME="$home" "$engine/gpg-connect-agent" --homedir "$home" --no-autostart --no-history --keyboxd KILLKEYBOXD /bye >/dev/null 2>&1 || true
    done
    for attempt in {1..75}; do
        if ! find "$scratch" -type s | grep -q .; then break; fi
        sleep 0.1
    done
    if find "$scratch" -type s | grep -q .; then echo "FAIL  GnuPG test sockets still open" >&2; exit 1; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -m 700 "$GNUPGHOME" "$scratch/sender"
mkdir -p modules
clang -Wall -Wextra tests/offline-probe.c -o "$scratch/probe"
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -O \
    Sources/OfflinePolicy.swift Sources/GPG.swift tests/OfflineCheck.swift -o "$scratch/check"
codesign --force --sign - --options runtime --timestamp=none "$scratch/check"
"$scratch/check" "$scratch" "$engine"
