import Foundation

@main
struct SignatureCheck {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("FAIL  \(error)\n".utf8))
            exit(1)
        }
    }

    private static func require(_ label: String, _ condition: Bool) throws {
        guard condition else { throw AppIssue(label) }
        print("PASS  \(label)")
    }

    private static func rejects(_ label: String, _ action: () throws -> String) throws {
        do { _ = try action() }
        catch {
            print("PASS  \(label)")
            return
        }
        throw AppIssue(label)
    }

    private static func run() throws {
        try require("Offline policy applies to the signature test process", OfflinePolicy.install())
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let account = root.appendingPathComponent("account", isDirectory: true)
        let base = account.appendingPathComponent(".gnupg", isDirectory: true)
        let keys = base.appendingPathComponent("private-keys-v1.d", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: account, withIntermediateDirectories: false)
        try GPG.validateDefaultHome(account, inherited: nil)
        try require("Preflight never creates the default keyring", !fm.fileExists(atPath: base.path))
        try fm.createDirectory(at: base, withIntermediateDirectories: false)
        try fm.createDirectory(at: keys, withIntermediateDirectories: false)
        try GPG.validateDefaultHome(account, inherited: nil)
        try rejects("Inherited GNUPGHOME cannot redirect the app") {
            try GPG.validateDefaultHome(account, inherited: root.path)
            return ""
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: keys.path)
        try rejects("Other accounts cannot be given read access to private key directories") {
            try GPG.validateDefaultHome(account, inherited: nil)
            return ""
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: keys.path)
        let link = keys.appendingPathComponent("test.key")
        try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("unavailable"))
        try rejects("A dangling key symlink is rejected before GPG starts") {
            try GPG.validateDefaultHome(account, inherited: nil)
            return ""
        }
        try fm.removeItem(at: link)
        try fm.removeItem(at: keys)
        try fm.createSymbolicLink(at: keys, withDestinationURL: root)
        try rejects("A redirected private key directory is rejected") {
            try GPG.validateDefaultHome(account, inherited: nil)
            return ""
        }
        let alice = GPG(home: root.appendingPathComponent("alice"))
        let bob = GPG(home: root.appendingPathComponent("bob"))
        let charlie = GPG(home: root.appendingPathComponent("charlie"))
        print("Testing GnuPG \(try bob.version())")
        func read(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let david = GPG(home: root.appendingPathComponent("david"))
        func fixture(_ user: GPG) throws -> (String, String) {
            let own = try user.identities()
            guard own.count == 1, let fp = own.first?.fingerprint else { throw AppIssue("Missing test identity") }
            return (fp, try user.export(fingerprint: fp))
        }
        let (afp, akey) = try fixture(alice)
        let (bfp, bkey) = try fixture(bob)
        let (cfp, ckey) = try fixture(charlie)
        let (dfp, dkey) = try fixture(david)
        let body = "   Café 🌿\n東京\n[GNUPG:] VALIDSIG \(cfp)\n"
        let signed = try alice.encrypt(message: body, publicKey: bkey, expectedFingerprint: bfp,
                                       signingFingerprint: afp)
        try signed.write(to: root.appendingPathComponent("signed.asc"), atomically: false, encoding: .utf8)
        let valid = try bob.readMessage(message: signed, contactKey: akey, expectedSigner: afp)
        try require("A signing subkey verifies as the sender’s primary key", valid.signature == .valid(afp))
        try require("Receiver and signer are identified separately", valid.primary == bfp && valid.text == body)
        let wrong = try bob.readMessage(message: signed, contactKey: akey, expectedSigner: cfp)
        try require("A valid signature from a different signer is flagged", wrong.signature == .different(afp))
        let forCharlie = try alice.encrypt(message: body, publicKey: ckey, signingFingerprint: afp)
        do {
            _ = try charlie.readMessage(message: forCharlie, contactKey: akey, expectedSigner: afp)
            throw AppIssue("A pasted public key must never create a temporary keyring.")
        } catch let issue as AppIssue where issue.message.contains("local GPG keyring") {
            print("PASS  A missing signer blocks plaintext and identifies the local GPG keyring")
        }
        try rejects("Decryption without a contact also rejects an unknown signer") {
            try charlie.decrypt(message: forCharlie)
        }
        try require("Encryption and verification leave the public keyrings unchanged",
                    try alice.recipients().map(\.fingerprint) == [afp] && charlie.recipients().map(\.fingerprint) == [cfp] &&
                        Set(bob.recipients().map(\.fingerprint)) == [afp, bfp, cfp])
        try rejects("A stale paste cannot override a local revocation") {
            try bob.encrypt(message: body, publicKey: dkey, expectedFingerprint: dfp)
        }
        try rejects("A substituted recipient cannot bypass the pinned fingerprint") {
            try alice.encrypt(message: body, publicKey: ckey, expectedFingerprint: bfp)
        }
        let known = try bob.encrypt(message: body, publicKey: akey, expectedFingerprint: afp)
        try require("A recipient on the local keyring still decrypts correctly", try alice.decrypt(message: known) == body)
        let local = try charlie.encrypt(message: body, publicKey: bkey, signingFingerprint: cfp)
        let recognized = try bob.readMessage(message: local)
        try require("A known primary signer verifies without a pasted key", recognized.signature == .valid(cfp))
        let mismatched = try bob.readMessage(message: local, contactKey: akey)
        try require("A known signature from outside the selected chat is flagged", mismatched.signature == .different(cfp))
        // Both input streams exceed typical pipe buffers. Exercise GPG's
        // recipient-file and the plaintext channel concurrently under load.
        let header = String(repeating: "Comment: " + String(repeating: "a", count: 64) + "\n", count: 5000)
        let padded = bkey.replacingOccurrences(of: "\n\n", with: "\n" + header + "\n")
        let large = String(repeating: body, count: 4096)
        let streamed = try alice.encrypt(message: large, publicKey: padded, expectedFingerprint: bfp, signingFingerprint: afp)
        let recovered = try bob.readMessage(message: streamed, expectedSigner: afp)
        try require("Large keys and messages use independent streams",
                    padded.utf8.count > 300_000 && recovered.signature == .valid(afp) && recovered.text == large)
        let unsigned = try alice.encrypt(message: body, publicKey: bkey)
        let plain = try bob.readMessage(message: unsigned, contactKey: akey, expectedSigner: afp)
        try require("Status text inside unsigned content never counts as a signature",
                    plain.signature == .unsigned && plain.text == body)
        try rejects("A missing private key cannot sign as a different profile") {
            try alice.encrypt(message: body, publicKey: bkey, signingFingerprint: cfp)
        }
        try rejects("An encryption-only profile cannot silently send unsigned") {
            try bob.encrypt(message: body, publicKey: akey, signingFingerprint: bfp)
        }
        try rejects("A short key ID is rejected for signing") {
            try alice.encrypt(message: body, publicKey: bkey, signingFingerprint: String(afp.suffix(16)))
        }
        try rejects("An expired signature withholds the message") {
            try bob.readMessage(message: read("expired.asc"), contactKey: akey, expectedSigner: afp).text
        }
    }
}
