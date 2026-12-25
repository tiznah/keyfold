[![Keyfold — a sample OpenPGP conversation on macOS](docs/preview.png)](https://tiznah.gwei.limo/keyfold/index.html)

**[Get Keyfold for Mac ↗](https://tiznah.gwei.limo/keyfold/index.html)** · [User guide](docs/guide.md) · [Security notes](SECURITY.md) · [Runtime](runtime/README.md)

**Keyfold 4.1** uses your Mac’s GnuPG keyring. The personal build is locally signed and has no Apple notarization.

## Send an encrypted message

1. Choose **Use without saving**, then **New conversation**. Paste the recipient’s public key.
2. Compare the full fingerprint with them over a separate trusted channel.
3. Type `See you at the studio at ten.` and press **Return**. Keyfold copies the encrypted text.
4. Paste it into your usual chat app to send it. Paste an encrypted reply into Keyfold to read it.

Temporary chats disappear when Keyfold locks. Your GnuPG keys stay on your Mac.

## Rebuild locally

Use an Apple silicon Mac running macOS 26, Xcode Command Line Tools, and Python 3.10+.

```sh
python3 runtime/assemble.py
bash build.sh
```

The app builds into `build/Keyfold.app`. If the pinned runtime check fails, [review the build notes](docs/guide.md#rebuild-locally) before proceeding.
