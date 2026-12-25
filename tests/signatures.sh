#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh
scratch=$(mktemp -d /private/tmp/keyfold-sig.XXXXXXXX)
export GNUPGHOME="$scratch"
engine="${KEYFOLD_TEST_ENGINE:-}"

cleanup() {
    for home in "$scratch"/alice "$scratch"/bob "$scratch"/charlie "$scratch"/david; do
        if [ -d "$home" ]; then
            if [ -n "$engine" ]; then
                GNUPGHOME="$home" "$engine/gpg-connect-agent" --homedir "$home" --no-autostart \
                    KILLAGENT /bye >/dev/null 2>&1 || true
                GNUPGHOME="$home" "$engine/gpg-connect-agent" --homedir "$home" --no-autostart \
                    --keyboxd KILLKEYBOXD /bye >/dev/null 2>&1 || true
            else
                GNUPGHOME="$home" gpgconf --homedir "$home" --kill gpg-agent >/dev/null 2>&1 || true
            fi
        fi
    done
    for attempt in {1..75}; do
        if ! find "$scratch" -type s | grep -q .; then break; fi
        sleep 0.1
    done
    if find "$scratch" -type s | grep -q .; then echo "FAIL GnuPG test sockets still open" >&2; exit 1; fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

participant() {
    local dir="$scratch/$1"
    shift
    local command=(gpg)
    if [ -n "$engine" ]; then
        command=("$engine/gpg" --agent-program "$engine/agent-launcher" --keyboxd-program "$engine/keyboxd" --no-auto-key-upload)
    fi
    GNUPGHOME="$dir" "${command[@]}" --homedir "$dir" --no-options --batch --quiet --disable-dirmngr --no-tty --pinentry-mode loopback --passphrase '' "$@"
}
for user in alice bob charlie david; do
    mkdir -m 700 "$scratch/$user"
    if [ -n "$engine" ] && [ "$user" = bob ]; then echo 'use-keyboxd' > "$scratch/$user/common.conf"; fi
    usage=cert
    if [ "$user" = charlie ]; then usage=sign; fi
    participant "$user" --quick-generate-key "Test $user <$user@example.invalid>" ed25519 "$usage" 1d
    fp=$(participant "$user" --with-colons --list-keys | awk -F: '$1 == "fpr" {print $10; exit}')
    participant "$user" --quick-add-key "$fp" cv25519 encr 1d
    if [ "$user" = alice ]; then
        participant "$user" --quick-add-key "$fp" ed25519 sign 1d
    fi
    if [ "$user" = alice ]; then afp=$fp; fi
    if [ "$user" = david ]; then dfp=$fp; fi
done
# Only the CLI prepares the disposable external keyring. No exported public
# key or plaintext fixture needs a temporary file.
for user in alice charlie david; do
    participant "$user" --export | participant bob --import
done
sed 's/^:-----BEGIN/-----BEGIN/' "$scratch/david/openpgp-revocs.d/$dfp.rev" | participant bob --import

printf 'Expired test signature' | participant alice --armor --default-sig-expire seconds=1 \
    --recipient-file <(participant bob --armor --export bob@example.invalid) --sign --encrypt > "$scratch/expired.asc"
deadline=$((SECONDS + 2))
mkdir -p modules
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules \
    Sources/GPG.swift Sources/OfflinePolicy.swift tests/SignatureCheck.swift -o "$scratch/tests"
while ((SECONDS < deadline)); do sleep 0.1; done
"$scratch/tests" "$scratch"

cfp=$(participant charlie --with-colons --list-keys | awk -F: '$1 == "fpr" {print $10; exit}')
participant bob --status-fd 3 --decrypt 3> "$scratch/status" < "$scratch/signed.asc" |
    cmp - <(printf '   Café 🌿\n東京\n[GNUPG:] VALIDSIG %s\n' "$cfp")
grep -q "^\[GNUPG:\] VALIDSIG .* $afp$" "$scratch/status"
echo "PASS  GnuPG independently verifies the app’s signing subkey and exact message"
