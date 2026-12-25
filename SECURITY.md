# Keyfold 4.1 security notes and 4.0 audit

**21 December 2026 · Build 14 · Apple silicon · macOS 26.6.2**

## Fingerprint verification in 4.1

**Verify later** closes the initial prompt. Sending to the selected key remains possible with an amber **Unverified key** warning. The blue check appears only after a full fingerprint comparison for that profile. Without that comparison, the encrypted message could go to someone impersonating your contact. Confirm the fingerprint over a separate trusted channel before sharing sensitive information.

The checks for the selected fingerprint, receiving profile, locally known revocations and incoming message signatures remain in place. The verification record covers the 4.1 regression tests. The original build 13 review follows for context. The archive format and GPG engine are unchanged.

## Assessment

**Use without saving** is the closest available mode to using GPG directly for one message at a time. Keyfold adds a graphical editor, system clipboard, GPG subprocesses and an optional conversation archive. Those introduce additional exposure. This review cannot certify equivalence to a hardened terminal, guarantee zero traces on the Mac, or establish safety against a compromised device.

The review covered the Keyfold Swift and launcher sources, GUI data flows, GPG arguments and environment, embedded binary inventory, dynamic library paths, signing, archive and migration formats, release packaging and local regression tests. Tests used disposable GPG homes, synthetic chats, temporary archives and test pasteboards. No personal keyring, Keychain item or conversation was opened or modified for testing. Authentication tests substituted controlled authorization results.

This was an implementation review and hardening pass by the app’s developer. It was not an independent penetration test, formal verification, source audit of third-party dependencies or forensic inspection of your Mac. The findings assume a trusted OS, local account, keyring, GPG configuration, input devices and genuine app executable.

## Findings and fixes

Priority reflects the requested privacy properties. A high priority here can mean a conflict with the storage requirement even when the stored material was already encrypted.

| Priority | Finding in the earlier build | 4.0 behavior and evidence |
| --- | --- | --- |
| High | History saved recipient public-key blocks and an app encryption key was retained in the login Keychain. | The 4.0 format excludes key fields. Pasted keys live in the current session. An independent test opened the encrypted payload and searched for test keys and passwords. The release has a single local legacy Keychain reader and no directly imported Keychain writers. |
| High | GPG recipient and verification paths used temporary public-key files. | Encrypted message input uses a pipe. A pasted recipient uses an anonymous local socket. A verified signed reply needs a locally available GPG public key. The sender’s public keyring stayed unchanged in round-trip tests. |
| High | Network prevention depended on GPG flags and application behavior. | Startup now requires a process-level policy blocking Internet sockets and several network brokers. Tests confirmed local socket encryption still works and IPv4, IPv6, TCP, UDP, resolver and selected broker access are denied. |
| High | An unavailable signature could be presented alongside readable text. A pasted copy could be out of date. | Unverifiable, bad or expired signatures withhold plaintext. A mismatched signer is refused in the selected contact’s chat. Locally known revocations take precedence over pasted material. Unsigned messages remain supported and carry no sender authentication. |
| High | Native text transfer could bypass the timed clipboard. | Explicit copies use [Apple’s current-host option](https://developer.apple.com/documentation/appkit/nspasteboard/contentsoptions/currenthostonly), concealed and transient markers, and change-count checks before clearing. Native Copy, Cut, selection export, drag and Services paths in protected editors are disabled. Tests covered expiry, replacement and lock. |
| Medium | A pending GPG operation could retain the unlocked history. Session recovery kept key-bearing drafts. | Completion checks the session again before accessing history. Lock releases the store, clears editors, drafts and active UI state, and supersedes stale results. Tests observed the store being released during a key refresh. |
| Medium | SQLite relationships, row counts and identifiers were visible beside encrypted records. Preferences were persisted separately. | A single authenticated archive protects the index and messages together. SQLite now operates in memory for active sessions. App preferences are session-only in 4.0. Lock and profile checks still apply to messages. |
| Medium | Arbitrary file selections, portrait export, browser links and external application launches extended the data boundary. | Removed these actions. The release has no open or save panels. Message previews start hidden, window restoration is disabled, and startup requires a zero core-dump limit. |
| Medium | Runtime selection and inherited settings made the GPG environment less predictable. | Production pins the app-local runtime, validates its resources at startup, uses an explicit minimal process environment, and checks local keyring locations and permissions. A changed Pinentry resource failed validation. |

## Key ownership and storage

**PGP keys** remain GnuPG’s responsibility. Keyfold lists public identity information, can request public exports, and never requests a private-key export. Selecting **Create key** explicitly tells GPG to persist a new key pair in the user’s GPG home. GPG may create keyring files, indexes, sockets, trust records, revocation certificates and other state even during a temporary Keyfold session. Public keyring data is generally readable by the account. The protection of private material depends on GPG, hardware and passphrase choices. A requirement for zero key files anywhere on the Mac rules out ordinary local software key generation.

**GPG passphrases** go to Pinentry. The supplied launcher requests `--no-allow-external-cache` for a newly started agent. This is advice to Pinentry. An already-running agent and its configuration are separate, and GPG can keep an in-memory passphrase cache. Leave **Save in Keychain** off and use a strong, nonempty passphrase. Keyfold does not alter the user’s GPG agent configuration or flush the shared cache on lock. See [GnuPG’s agent options](https://gnupg.org/documentation/manuals/gnupg/Agent-Options.html).

**Temporary mode** creates no Keyfold history file. It uses a random per-session key for encrypted in-memory SQLite records. Drafts, current keys, editor contents and displayed messages also exist in process memory. Lock discards the session. Swift, AppKit and GPG can retain copies in memory for longer, including in pending work. Memory erasure is not guaranteed.

**Saved history** uses `~/Library/Application Support/Keyfold/History.kfv`. The binary payload contains conversation IDs and labels, fingerprints and checks, selected profile, timestamps, signatures, readable message bodies and original message armor. It excludes recipient keys and drafts. Common PGP and PEM key block markers are refused in message and name fields. No filter can recognize every arbitrary secret or encoded key sent as ordinary text.

- CommonCrypto derives a 256-bit key from the normalized password and a fresh random 32-byte salt using PBKDF2-HMAC-SHA256 with 600,000 iterations. The work factor follows [OWASP’s PBKDF2 guidance](https://cheatsheetseries.owasp.org/cheatsheets/Password_Storage_Cheat_Sheet.html). Passwords must have at least 12 characters after trimming outer whitespace for the minimum-length check. Prefer a much longer, unique passphrase.
- [CryptoKit AES-GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm) authenticates the version and salt along with the ciphertext. Each save uses a fresh nonce. The readable file header is the eight-byte version label and salt. Nonce, ciphertext and authentication tag follow. File existence, name, size and filesystem times remain visible. There is no stored password, key, wrapped key or separate recovery credential.
- The directory is private to the account. Archive files are created with mode 0600. A directory lock limits concurrent writers. No-follow opens, ownership and link checks, a revision comparison and an exclusive first save protect against accidental redirection and stale writes. Atomic replacement uses an encrypted sibling file. Write errors stop persistence. Password rotation authenticates the old archive and uses a new salt and key.
- The app sets [the macOS backup-exclusion flag](https://developer.apple.com/documentation/foundation/urlresourcevalues/isexcludedfrombackup). The marker survived file replacement in tests. Whether every backup or sync provider honors it is outside the app’s control. The whole file is rewritten on changes. Larger histories use more time and memory. The maximum archive size is 128 MiB.

**Earlier versions** may already have stored public keys in `Conversations.sqlite`, the history key in Keychain and preferences in macOS defaults. Only explicit import reads the legacy history key. Tests used synthetic password-protected and Keychain-only legacy records with real legacy field layouts. Import left both original databases unchanged, preserved verification and dropped recipient key fields. Existing copies, old Keychain entries and backups remain. See the guide before deciding whether to retire them.

## Local execution and package verification

The release invokes bundled GPG by absolute path using argument arrays. Message bodies and pasted keys travel through local descriptors. GPG options disable automatic key location, retrieval, import, upload, additional default recipients, embedded output filenames and [Dirmngr](https://gnupg.org/documentation/manuals/gnupg/GPG-Configuration-Options.html). Plaintext is returned only after GPG reports a successful integrity check and the app accepts the message and signature status. Profile filtering checks the actual receiving primary fingerprint. The app does not send a message to its recipient.

The process installs a fixed macOS Seatbelt profile before creating its window or starting GPG. Failure stops launch. This uses deprecated `sandbox_init` with a custom profile. It is a targeted network restriction, not full App Sandbox filesystem isolation. New OS releases may reject it. Local Unix sockets and OS services remain available. Existing GPG agents, external applications, every possible XPC intermediary and OS-managed traffic cannot be confined by this check. A genuinely air-gapped environment requires controls on the entire device.

The embedded engine includes GnuPG 2.5.24, libgcrypt 1.12.5, libgpg-error 1.62, libksba 1.9.2, libassuan 3.0.2, npth 1.8, libusb 1.0.30, gettext 1.0, readline 8.3.6 and pinentry-mac 1.3.1.1. The first five matched the [GnuPG project’s release listing](https://www.gnupg.org/download/index.html) at review time. Package versions alone do not establish that every dependency is free from defects. License files and original bottle hashes are in the app’s Resources/Licenses folder.

The 16 embedded Mach-O files passed code-signature and linked-library path checks. The app verifies SHA-256 pins for the 25 relocated runtime files on launch. The release is ad hoc signed with hardened runtime, without notarization or a publisher certificate. An attacker able to replace the app executable could replace its checks too. Obtain updates through a trusted local channel. The app and supplied rebuild script perform no package downloads.

## What remains exposed

1. **An unlocked account or compromised Mac.** Clipboard managers, screenshots, accessibility clients, keyboard software, malware, OS diagnostics and backups may see data. Host-only and transient clipboard options cannot compel every local app to discard a copy. Force-quitting may prevent timed clearing. Keep the Mac updated, lock it when unattended and enable [FileVault](https://support.apple.com/guide/mac-help/protect-data-on-your-mac-with-filevault-mh11785/mac).
2. **Archive copies.** Anyone holding the file can attempt password guesses independently of Touch ID. Device authentication gates this UI. The archive password alone protects a copied file. A valid older copy could be restored while Keyfold is closed. Local deletion cannot erase other copies or prove physical erasure on an SSD.
3. **Sender authentication.** Check full fingerprints independently. A verified contact badge records that manual check. Unsigned messages can come from anyone. Saved signature status reflects receipt time. Offline operation cannot discover revocations that have never reached your local keyring. Signing starts off after quit.
4. **System and test limits.** Actual user credentials, hardware tokens, personal Keychain prompts, third-party agents, external backups, a hostile OS, physical memory recovery and every possible network broker were outside scope. The signed app reached its locked launch state in an isolated smoke test. The checks ran on one OS build. No guarantee of perfect isolation follows from passing tests.

## Reproduce the review

The source bundle includes release, offline, signature, vault, Keychain API, editor, lock, creation, profile, chat, deletion, preview, portrait and interoperability checks under **Source/tests**. The guide shows the core commands. Application tests operate on synthetic data. Some exercise native windows. The migration reader is tested with a disposable in-memory root key instead of accessing a login Keychain. Release checks validate the signed app separately. See **Verification.md** for the recorded test coverage.
