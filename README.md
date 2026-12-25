# Keyfold 4.1 for macOS

Keyfold encrypts and decrypts OpenPGP text on an Apple silicon Mac running macOS 26. It uses the bundled GnuPG 2.5.24 with the account’s local GPG keyring. You deliver the encrypted text through your chosen channel. Keyfold has no chat server, account, analytics, network updater or background clipboard watcher.

This source distribution omits compiled helpers, personal data and all signing credentials. See [Rebuild locally](#rebuild-locally) before first launch. The security notes describe the original development build, not an independent audit of your local copy.

## First launch

1. Finish any drafts and quit earlier versions of Keyfold. Keep the complete 4.1 app in a trusted, local, unsynced folder. This personal build is signed locally. It has no Developer ID or Apple notarization.
2. Open Keyfold.app and choose **Unlock Keyfold**. The lock screen should say **Keyfold 4.1 · Local only**. Approve [macOS device owner authentication](https://developer.apple.com/documentation/localauthentication/lapolicy/deviceownerauthentication).
3. For the smallest storage footprint, select **Use without saving**. The sidebar says **Temporary**. Keyfold keeps chats, pasted public keys, profile choices and fingerprint checks in memory for this session. **Locking, sleeping, inactivity or quitting discards those chats.**
4. To keep history, choose a unique, long password of at least 12 characters and confirm it. **Create encrypted history** saves a local archive. A later unlock requires the password. Temporary mode still works independently and never merges into the saved archive.
5. Select your profile at the bottom of Messages. Each local private key has its own inbox. The profile picker filters conversations. All saved profiles share one history password.

**There is no archive password reset.** Neither Touch ID nor your PGP secret key can recover missing archive credentials. Use **Settings → Change password** while unlocked to rotate the password. Earlier copies keep their previous protection.

Keyfold 4.1 opens existing 4.0 archives with the same password and preserves fingerprint checks. No migration is needed from 4.0.

## Moving from Keyfold 3.0 or earlier

If the old archive exists and there is no 4.x archive yet, setup offers **Import older conversations**. Finish pending work in the old version first. Enter your old history password only if you had set one. Choose a new password and click **Import and encrypt**. macOS may request access to the existing Keyfold history item in your login Keychain.

The importer reads the old database and drops the saved recipient public keys. It preserves messages, fingerprints and checks. If an older message itself contains recognizable key armor, import stops. You can still use a temporary session. Creating an empty saved archive instead skips migration. Import is offered only during initial setup.

After importing, lock and reopen the new archive. Verify the conversations you need across profiles. Your old file, old Keychain item, older app preferences and possible backups remain where they were. Retiring the originals is a separate, irreversible decision. If you choose to retire them after verification, first make sure your new encrypted history is recoverable. Quit all versions, identify only the older `Conversations.sqlite` and any sidecars in the folder below, and identify only the **Keyfold encrypted history** item with account **Keyfold conversation history** and service `local.keyfold.messages.history.v1` in Keychain Access. Removing that item can make every copy of the older database unreadable. Leave GPG keys and the new `History.kfv` alone.

## Keys and profiles

- Keyfold uses the account’s local `~/.gnupg`. It refuses inherited `GNUPGHOME` overrides and unsafe key paths. If you use a custom GPG home, this build is unsuitable for that setup. It does not change your permissions.
- To generate a key, use **My keys → Create key**. Enter a name or alias and, optionally, an email. Pick the algorithm and expiration. GPG saves the new key pair and associated material in its own keyring, **even in temporary mode**. The identity is visible on your public key. Set a strong nonempty passphrase in the GPG prompt and leave **Save in Keychain** off. Back up your key and revocation certificate separately using your trusted GPG tools.
- Keyfold never imports or exports your private key. It can copy your public key. Never paste secret keys, PGP passphrases or history passwords into a conversation.
- The existing GPG agent or Pinentry may cache credentials. Locking Keyfold leaves that agent alone. In a shared setup, a legacy 2.2 agent can interfere with Curve25519. **Settings → Older GPG agent → Review** offers an explicit restart only for that case. It affects other GPG clients, so finish other work first.

## Send and read messages

1. Choose **New conversation** or press **⌘N**. Paste a single ASCII-armored public key. You can also choose a recipient from the local GPG keyring.
2. Compare the full fingerprint with your contact over a trusted, independent channel, or choose **Verify later** to start chatting immediately. The amber **Unverified key** warning means you haven’t confirmed who owns the key. Click it whenever you’re ready to compare. Confirm every group manually or enter the full matching fingerprint. Only then will you see a blue check for this contact and profile. Hover over the check for details.
3. Type a message and press **Return** to encrypt and copy. **Shift-Return** inserts a new line. Send the armored ciphertext yourself. A copy confirmation means the clipboard was updated. Neither means the message was delivered.
4. Paste one complete encrypted message into the active chat with **⌘V**. Keyfold decrypts and files it in the matching profile. An unsigned message has **no authenticated sender**. Signed replies require the signer’s public key in your **local GPG keyring**. Confirm the key independently before adding it with your trusted GPG tools. Keyfold rejects invalid, missing, expired and mismatched signatures on signed chat messages.
5. To sign outgoing messages, turn on the signature icon or **Settings → Sign outgoing messages**. Signing identifies your profile key. This preference applies across profiles and resets to off when the app quits. A signing failure stops sending. **Signature verified** indicates a valid signature matching the checked contact. Saved results reflect the checks performed when the message was received.

Pasted recipient keys disappear on lock or quit. Keyfold can read the key again if GPG already has it. Otherwise paste it again via **New conversation**. The same fingerprint reopens the existing chat. Keep local keys and revocations current. There are no online lookups.

Right-click a chat or a message, or use its **…** menu, to delete it after confirmation. Deleting an inbox keeps its GPG profile. Deleting a local message does not recall it from another channel, backups or another device.

## Local privacy

- **⌘L** locks immediately. The default idle timeout is five minutes. Screen lock, sleep and a user session change also lock the app. **All unsent drafts are discarded** in both modes. Finish work before locking. An operation already sent to GPG can finish independently. Check **My keys** before repeating key creation.
- **⌘,** opens settings. Appearance, auto-lock, signing and preview preferences reset at quit. Message previews start hidden. Use the Messages **…** menu to enable them.
- Explicit copy actions use a local-only, concealed, transient clipboard entry. Keyfold attempts to clear its unchanged copy after 60 seconds, on lock or when quitting normally. Other local software may read or retain it. Use a trusted keyboard and disable clipboard history and cross-device copying for sensitive work. Keyfold never clears an unrelated newer clipboard item.
- **⌘1**, **⌘2** and **⌘3** open Encrypt, Decrypt and Messages. **⌘⇧K** clears inputs and drafts. Use the explicit copy controls. Native text export, file pickers and external links are disabled.
- History lives at `~/Library/Application Support/Keyfold/History.kfv`. Its content is encrypted as a whole, including contacts, full fingerprints, verification, messages and selected profile. The app requests exclusion from normal system backups. Keep any intentional backups offline and encrypted. Close Keyfold before copying the archive. The size limit is 128 MiB. A second instance cannot open the same saved history concurrently.

See [Security notes](SECURITY.md) for the development checks and limitations.

## Rebuild locally

Use an Apple silicon Mac running macOS 26, Xcode Command Line Tools, Python 3.10 or newer and a local unsynced checkout. The build script can reuse a trusted Keyfold 4.1 app in the parent directory. To prepare the runtime from source inputs instead, first run the assembly step in a fresh checkout.

```sh
python3 runtime/assemble.py
```

Assembly downloads the dependency archives in `runtime/bottles.json`, checks the archive digests, gathers the required license files, relocates the libraries and signs local helpers. See [runtime notes](runtime/README.md). The following build creates the icon, checks the pinned runtime and applies a local ad hoc signature.

```sh
bash build.sh
export KEYFOLD_TEST_ENGINE="$PWD/build/Keyfold.app/Contents/Resources/Engine"
bash tests/release.sh "$PWD/build/Keyfold.app"
bash tests/vault.sh
bash tests/keychain.sh
bash tests/offline.sh
bash tests/signatures.sh
```

The output is `build/Keyfold.app`. The helper hashes in `Sources/EngineIntegrity.swift` reflect the original toolchain. Rebuilding with another compiler or signature can change the bytes and cause the build to stop. Do not bypass that check. Verify the source, local signatures and dependencies before considering a deliberate runtime update.

AppKit needs an unlocked graphical session. Offline policy checks require a process permitted to install a sandbox. Review the tests in isolation before running them. Use a separate development account without personal keys or messages.
