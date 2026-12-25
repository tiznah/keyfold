#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh
# Keep each participant's secrets in a distinct throwaway GPG home.
scratch=$(mktemp -d /private/tmp/keyfold-chat.XXXXXXXX)
export GNUPGHOME="$scratch/local"
cleanup() {
    for home in "$GNUPGHOME" "$scratch/first" "$scratch/second"; do
        if [[ -d "$home" ]]; then
            GNUPGHOME="$home" gpgconf --homedir "$home" --kill gpg-agent >/dev/null 2>&1 || true
        fi
    done
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -p modules
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization -DPREVIEW \
    Sources/*.swift tests/ChatCheck.swift -o "$scratch/ChatCheck"

fixture_gpg() {
    GNUPGHOME="$home" gpg --homedir "$home" --no-options --batch --quiet --no-tty \
        --disable-dirmngr --pinentry-mode loopback "$@"
}
for person in local first second; do
    home="$scratch/$person"
    mkdir -m 700 "$home"
    fixture_gpg --passphrase '' --quick-gen-key "Chat $person <$person@example.invalid>" ed25519 cert 1d
    fingerprint=$(fixture_gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print $10; exit}')
    fixture_gpg --passphrase '' --quick-add-key "$fingerprint" cv25519 encr 1d
    fixture_gpg --armor --export "$fingerprint" > "$scratch/$person.asc"
done
"$scratch/ChatCheck" "$scratch"
