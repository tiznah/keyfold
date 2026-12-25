#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
source tests/engine.sh
export KEYFOLD_TEST_PINENTRY=fixture
scratch=$(mktemp -d /private/tmp/keyfold-gen.XXXXXXXX)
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
mkdir -m 700 "$GNUPGHOME" "$scratch/peer"
mkdir -p modules

# Only the throwaway agent uses this pinentry. The public fixture string
# never crosses the Keyfold API and is unsuitable for anything but testing.
cat > "$scratch/prompt" <<'SH'
#!/bin/bash
root=$(dirname "$0")
echo OK
while read -r command rest; do
    case "$command" in
        GETPIN)
            touch "$root/asked"
            if [[ -f "$root/cancel" ]]; then
                echo 'ERR 83886179 Operation cancelled <Pinentry>'
            else
                echo 'D public-test-fixture'
                echo OK
            fi;;
        BYE) echo OK; exit 0;;
        *) echo OK;;
    esac
done
SH
chmod 700 "$scratch/prompt"
printf 'pinentry-program %s/prompt\n' "$scratch" > "$GNUPGHOME/gpg-agent.conf"
swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules \
    Sources/GPG.swift tests/KeyCreationCheck.swift -o "$scratch/check"
"$scratch/check" "$scratch" create

# Check the actual key material GnuPG lists, independently of the app's parser.
for tag in curve rsa; do
    gpg --homedir "$GNUPGHOME" --no-options --batch --quiet --no-tty --disable-dirmngr \
        --with-colons --list-secret-keys "$(cat "$scratch/$tag.fpr")" > "$scratch/listing"
    awk -F: -v tag="$tag" '
        $1 == "sec" || $1 == "ssb" {
            summary = summary "\n  " $1 " bits=" $3 " algorithm=" $4 " curve=" $17 " usage=" $12 " lifetime=" ($7 ? $7-$6 : 0)
            primary = ($1 == "sec")
            if (primary) { main++; if ($12 !~ /s/ || $12 !~ /c/) bad++ }
            else { subkeys++; if ($12 !~ /e/) bad++ }
            if (tag == "curve") {
                if ($17 != (primary ? "ed25519" : "cv25519")) bad++
                if ($7 - $6 < 364*86400 || $7 - $6 > 366*86400) bad++
            } else if ($4 != 1 || $3 != 3072 || $7+0 != 0) bad++
        }
        END {
            if (bad || main != 1 || subkeys != 1) {
                print "FAIL  Unexpected algorithm, usage or lifetime for " tag summary
                exit 1
            }
            print "PASS  GnuPG confirms " tag " primary key, encryption subkey and expiration"
        }
    ' "$scratch/listing"
    # GPG can reuse the last passphrase across keys. Start cold every time.
    gpgconf --homedir "$GNUPGHOME" --kill gpg-agent
    "$scratch/check" "$scratch" "$tag"
done

if [[ "${1:-}" == --window ]]; then
    shift
    swiftc -target "$(uname -m)-apple-macosx14.0" -module-cache-path modules -whole-module-optimization -DPREVIEW \
        Sources/*.swift tests/GenerationWindowCheck.swift -o "$scratch/window"
    "$scratch/window" "$scratch" "$@"
fi
