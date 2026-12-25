#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export KEYFOLD_TEST_ENGINE="$PWD/build/Keyfold.app/Contents/Resources/Engine"
test -x "$KEYFOLD_TEST_ENGINE/gpg"
mkdir -p build/final
check() {
    local name="$1"
    shift
    echo "Testing $name"
    if bash "tests/$name.sh" "$@" >"build/final/$name.log" 2>&1; then
        echo "Passed $name ($(grep -c '^PASS' "build/final/$name.log") checks)"
    else
        tail -12 "build/final/$name.log"
        return 1
    fi
}
for group in "$@"; do
    case "$group" in
      run) check "$group" --window ;;
      privacy) check "$group" "$PWD/build" ;;
      key-creation) check "$group" --window "$PWD/build" ;;
      *) check "$group" ;;
    esac
done
