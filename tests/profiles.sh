#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh
scratch=$(mktemp -d /private/tmp/keyfold-profiles.XXXXXXXX)
export GNUPGHOME="$scratch/local"
cleanup() {
    for home in "$GNUPGHOME" "$scratch/peer"; do
        if [[ -d "$home" ]]; then
            GNUPGHOME="$home" gpgconf --homedir "$home" --kill gpg-agent >/dev/null 2>&1 || true
        fi
    done
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -p modules
mkdir -m 700 "$GNUPGHOME" "$scratch/peer"

fixture_gpg() {
    GNUPGHOME="$home" gpg --homedir "$home" --no-options --batch --yes --quiet --no-tty \
        --disable-dirmngr --pinentry-mode loopback --passphrase '' "$@"
}
# The local keys have the same user ID. Only the first can sign.
signing=""
for person in local local peer; do
    home="$scratch/$person"
    fingerprint=$(fixture_gpg --status-fd 1 --quick-gen-key "Profile $person <$person@example.invalid>" ed25519 cert 1d |
        awk '$2 == "KEY_CREATED" { print $4 }')
    test -n "$fingerprint"
    fixture_gpg --quick-add-key "$fingerprint" cv25519 encr 1d
    if [[ -z "$signing" || "$person" == peer ]]; then
        fixture_gpg --quick-add-key "$fingerprint" ed25519 sign 1d
    fi
    if [[ -z "$signing" ]]; then
        signing="$fingerprint"
        echo "$signing" > "$scratch/signing.fpr"
        fixture_gpg --armor --export "$fingerprint" > "$scratch/signing.asc"
    fi
done
fixture_gpg --armor --export "$fingerprint" > "$scratch/peer.asc"
fixture_gpg --import "$scratch/signing.asc"
home="$scratch/local"
fixture_gpg --import "$scratch/peer.asc"
home="$scratch/peer"
printf 'Expired test reply' | fixture_gpg --armor --default-sig-expire seconds=1 \
    --recipient-file "$scratch/signing.asc" --sign --encrypt > "$scratch/expired.asc"
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization -DPREVIEW \
    Sources/*.swift tests/ProfileCheck.swift -o "$scratch/ProfileCheck"
"$scratch/ProfileCheck" "$scratch"
