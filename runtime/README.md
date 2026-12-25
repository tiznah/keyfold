# Keyfold 4.1 local GnuPG engine

Use the top-level [build guide](../README.md#rebuild-locally) for this source distribution. The optional local runtime goes in this directory, outside version control. Assembly fetches the pinned Homebrew bottles. Subsequent builds use the locally assembled engine or the trusted sibling app.

The original Homebrew arm64_tahoe bottle versions, source links and archive SHA-256 values are in bottles.json. The original assembly relocated non-system library load paths and ad hoc signed the resulting files. Sources/EngineIntegrity.swift separately lists the final runtime file hashes. These hashes are bound to this engine version. Changing runtime components requires reviewing the new package provenance, executable signatures, dependencies and digest list before rebuilding and retesting.

GnuPG receives an absolute agent-launcher path and an absolute keyboxd path. The launcher's source is agent-launcher.c. It resolves bundled gpg-agent, pinentry-mac and scdaemon relative to its own location and requests that Pinentry avoid external passphrase caching. GnuPG can reuse an existing agent. A shared agent may remain alive beyond the process that requested it. The launcher never edits personal GPG settings.

The supplied smoke.py can test a relocated copy. From the repository root, run the following with local command line tools installed.

```sh
python3 runtime/smoke.py build/Keyfold.app/Contents/Resources/Engine
bash tests/release.sh "$PWD/build/Keyfold.app"
```

The first test uses throwaway homes for both keybox modes with a synthetic Pinentry protocol fixture. It does not test physical smartcards or a personal Pinentry prompt. The second test checks signed files, paths and hashes in a disposable copy.
