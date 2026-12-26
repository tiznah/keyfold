[![Keyfold · A sample OpenPGP conversation on macOS](docs/preview.png)](https://github.com/tiznah/keyfold/releases/tag/mac-v4.1)

**[Download Keyfold for Mac ↓](https://github.com/tiznah/keyfold/releases/download/mac-v4.1/Keyfold-4.1-macOS.zip)** · [User guide](docs/guide.md) · [Security](SECURITY.md) · [Runtime](runtime/README.md)

Apple silicon · macOS 26+ · [Preview 4.1 and checksum](https://github.com/tiznah/keyfold/releases/tag/mac-v4.1)

Unzip and drag **Keyfold** into Applications. This build is signed locally and has no Apple notarization. macOS may block it.

Encrypt, sign and verify messages with your Mac’s GnuPG keyring.

## Send a private message

1. Open **Keyfold** and unlock it. Choose **Use without saving** and start a **New conversation**.
2. Paste the recipient’s public key. Compare the full fingerprint with them over a separate trusted channel.
3. Type `See you at the studio at ten.` and press **Return**. Paste the encrypted text into your usual chat app to send it.

Temporary chats disappear when Keyfold locks. Your GnuPG keys stay on this Mac.

## Rebuild locally

Use a local checkout, Xcode Command Line Tools and Python 3.10+. See the [pinned engine instructions](docs/guide.md#rebuild-locally).

```sh
python3 runtime/assemble.py
bash build.sh
```
