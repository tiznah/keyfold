#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh

# Short paths keep the gpg-agent sockets within the macOS path limit.
scratch=$(mktemp -d /private/tmp/pgptest.XXXXXXXX)
export GNUPGHOME="$scratch/sender"
recipient="$scratch/recipient"
contacts="$scratch/contacts"
cleanup() {
    for home in "$GNUPGHOME" "$recipient" "$contacts"; do
        if [[ -d "$home" ]]; then
            GNUPGHOME="$home" gpgconf --homedir "$home" --kill gpg-agent >/dev/null 2>&1 || true
        fi
    done
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -m 700 "$GNUPGHOME" "$recipient" "$contacts"

recipient_gpg() {
    GNUPGHOME="$recipient" gpg --homedir "$recipient" --no-options --batch \
        --quiet --no-tty --disable-dirmngr --pinentry-mode loopback "$@"
}
recipient_gpg --passphrase '' --quick-gen-key 'Test Recipient <test@example.invalid>' ed25519 cert 1d
fingerprint=$(recipient_gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print $10; exit}')
recipient_gpg --passphrase '' --quick-add-key "$fingerprint" cv25519 encr 1d
recipient_gpg --armor --export "$fingerprint" > "$scratch/public.asc"
GNUPGHOME="$contacts" gpg --homedir "$contacts" --no-options --batch --quiet --disable-dirmngr \
    --import "$scratch/public.asc"
printf '  Café 🌲\n東京\tПривет\n\n' > "$scratch/message.txt"
recipient_gpg --armor --encrypt --recipient "$fingerprint" < "$scratch/message.txt" > "$scratch/from-cli.asc"

mkdir -p modules
swiftc -module-cache-path modules Sources/GPG.swift tests/main.swift -o "$scratch/tests"
"$scratch/tests" "$scratch" "$fingerprint"

recipient_gpg --decrypt < "$scratch/from-app.asc" > "$scratch/decrypted.txt"
cmp "$scratch/message.txt" "$scratch/decrypted.txt"
echo "PASS  GnuPG decrypts the app's output byte for byte"

if [[ "${1:-}" == --actions ]]; then
    swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization -DPREVIEW Sources/*.swift tests/WorkflowCheck.swift -o "$scratch/WorkflowCheck"
    "$scratch/WorkflowCheck" "$scratch"
elif [[ "${1:-}" == --window ]]; then
    swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization -DPREVIEW Sources/*.swift tests/WindowCheck.swift -o "$scratch/WindowCheck"
    shift
    "$scratch/WindowCheck" "$scratch" "$@"
fi
