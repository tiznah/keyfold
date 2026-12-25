#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh
scratch=$(mktemp -d /private/tmp/keyfold-legacy.XXXXXXXX)
export GNUPGHOME="$scratch"
export KEYFOLD_TEST_ENGINE="${KEYFOLD_TEST_ENGINE:-$PWD/runtime/Engine}"
cleanup() {
    "$KEYFOLD_TEST_ENGINE/gpg-connect-agent" --homedir "$scratch" --no-autostart KILLAGENT /bye >/dev/null 2>&1 || true
    rm -rf -- "$scratch"
}
trap cleanup EXIT
mkdir -p modules
swiftc -module-cache-path modules Sources/GPG.swift tests/LegacyAgentCheck.swift -o "$scratch/test"
old_gpg() {
    /usr/local/bin/gpg --homedir "$scratch" --no-options --no-tty --batch --quiet --disable-dirmngr --pinentry-mode loopback --passphrase '' "$@"
}
old_gpg --quick-gen-key 'Local fixture <test@example.invalid>' ed25519 cert 1d
fp=$(old_gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print $10; exit}')
old_gpg --quick-add-key "$fp" cv25519 encr 1d
printf 'Disposable test' | old_gpg --armor --recipient "$fp" --encrypt > "$scratch/message.asc"
"$scratch/test" "$scratch"
