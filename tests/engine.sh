if [[ -z "${KEYFOLD_TEST_ENGINE:-}" && -x "$PWD/runtime/Engine/gpg" ]]; then
    export KEYFOLD_TEST_ENGINE="$PWD/runtime/Engine"
elif [[ -z "${KEYFOLD_TEST_ENGINE:-}" && -x "$PWD/../Keyfold.app/Contents/Resources/Engine/gpg" ]]; then
    export KEYFOLD_TEST_ENGINE="$PWD/../Keyfold.app/Contents/Resources/Engine"
fi
# Sourced after changing into the source directory. Wrap only disposable homes.
if [[ -n "${KEYFOLD_TEST_ENGINE:-}" ]]; then
    test -x "$KEYFOLD_TEST_ENGINE/gpg"
    gpg() {
        local agent=agent-launcher
        if [[ "${KEYFOLD_TEST_PINENTRY:-}" == fixture ]]; then agent=gpg-agent; fi
        "$KEYFOLD_TEST_ENGINE/gpg" --agent-program "$KEYFOLD_TEST_ENGINE/$agent" \
           --keyboxd-program "$KEYFOLD_TEST_ENGINE/keyboxd" --no-auto-key-upload "$@"
    }
    gpgconf() {
        [[ "$1" == --homedir && "$2" == "$scratch"* && "$3" == --kill && "$4" == gpg-agent ]] || return 1
        "$KEYFOLD_TEST_ENGINE/gpg-connect-agent" --homedir "$2" --no-autostart KILLAGENT /bye >/dev/null 2>&1 || true
        for try in {1..50}; do
            [[ -S "$2/S.gpg-agent" ]] || break
            sleep 0.04
        done
    }
fi
