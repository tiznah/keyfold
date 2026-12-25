import CommonCrypto
import CryptoKit
import Foundation
import SQLite3

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
private func require(_ condition: Bool, _ description: String) throws {
    guard condition else { throw Failure(description) }
}
private func reject(_ description: String, _ expected: HistoryPasswordError? = nil, _ operation: () throws -> Void) throws {
    do { try operation() }
    catch {
        if let expected, error as? HistoryPasswordError != expected {
            throw Failure("\(description) returned \(error) instead of \(expected)")
        }
        return
    }
    throw Failure("\(description) unexpectedly succeeded")
}

// Inspect the exact archive with our disposable password. A normal decoded
// Conversation would silently discard any unexpected publicKey field.
private func inspect(_ file: URL, password: String, markers: [String], recipient: String) throws {
    let fm = FileManager.default
    let folder = file.deletingLastPathComponent()
    try require(try fm.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent], "Unexpected vault sidecar")
    for (url, mode) in [(folder, 0o700), (file, 0o600)] {
        let info = try fm.attributesOfItem(atPath: url.path)
        try require(info[.posixPermissions] as? Int == mode, "Incorrect vault permissions")
    }
    // On /private/tmp the resource-value getter can report false even with the
    // exclusion attribute set. Check the actual post-rename backup marker.
    var marker = [UInt8](repeating: 0, count: 4096)
    let length = getxattr(file.path, "com.apple.metadata:com_apple_backup_excludeItem", &marker, 4096, 0, 0)
    try require(length > 0, "Missing backup exclusion attribute")
    let value = try PropertyListSerialization.propertyList(from: Data(marker.prefix(length)), options: [], format: nil)
    try require(value as? String == "com.apple.backupd", "Missing exclusion marker for macOS backup")
    let bytes = try Data(contentsOf: file)
    try require(bytes.starts(with: Data("Keyfold4".utf8)) && bytes.count > 68, "Expected Keyfold 4 archive")
    let header = Data(bytes.prefix(40))
    let salt = Data(header.suffix(32))
    let phrase = password.precomposedStringWithCanonicalMapping
    var material = [UInt8](repeating: 0, count: 32)
    let code = phrase.withCString { input in
        salt.withUnsafeBytes { raw in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), input, phrase.utf8.count,
                raw.bindMemory(to: UInt8.self).baseAddress, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                600_000, &material, 32)
        }
    }
    try require(code == kCCSuccess, "Could not derive test credential")
    let plaintext = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes.dropFirst(header.count)),
                                     using: SymmetricKey(data: material), authenticating: header)
    let needles = (markers + [password, "SQLite format 3", "bplist00", recipient]).flatMap {
        [Data($0.utf8), $0.data(using: .utf16LittleEndian)!, $0.data(using: .utf16BigEndian)!]
    }
    try require(!needles.contains { bytes.range(of: $0) != nil } && bytes.range(of: Data(material)) == nil,
                "Clear history or key material in archive")
    let payload = try PropertyListSerialization.propertyList(from: plaintext, options: [], format: nil)
    guard let dict = payload as? [String: Any], let threads = dict["threads"] as? [[String: Any]],
          !threads.isEmpty else { throw Failure("Missing raw conversation records") }
    try require(threads.allSatisfy { $0["publicKey"] == nil } && plaintext.range(of: Data(recipient.utf8)) == nil &&
                plaintext.range(of: Data(material)) == nil && plaintext.range(of: Data(password.utf8)) == nil,
                "Key or credential in decrypted archive")
}

@main
struct VaultCheck {
    static let fm = FileManager.default
    static let owner = String(repeating: "993A01BC79", count: 4)
    static let keyBody = "SyntheticKeyMarker-" + UUID().uuidString
    static let armor = "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n" + keyBody + "\n-----END PGP PUBLIC KEY BLOCK-----"
    static let contact = Conversation(fingerprint: String(repeating: "ABCDEF1234", count: 4),
                                      label: "SyntheticContact", isOwn: false, publicKey: armor, profile: owner)
    static let message = SavedMessage(outgoing: false, text: "Confidential fixture\n東京", armor: "CipherTextMarker",
                                      date: Date(timeIntervalSince1970: 1_700_000_000), signature: .valid(contact.fingerprint))
    static let password = "Été " + UUID().uuidString
    static let next = UUID().uuidString
    static func main() {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            try checkVault(root)
            try checkLinks(root)
            try checkLegacy(root, protected: false)
            try checkLegacy(root, protected: true)
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error)\n".utf8))
            exit(1)
        }
    }

    static func checkVault(_ root: URL) throws {
        let file = root.appendingPathComponent("protected/History.kfv")
        func unlock(_ phrase: String, create: Bool = false) throws -> HistoryStore {
            try HistoryStore.session(at: file, password: phrase, create: create)
        }
        let markers = [owner, contact.label, contact.fingerprint, contact.id.uuidString, message.id.uuidString,
                       message.armor, "Confidential fixture"]
        try reject("Short password", .invalidPassword) { _ = try unlock("   short       ", create: true) }
        try reject("Missing archive") { _ = try unlock(password) }
        try require(!fm.fileExists(atPath: file.path), "Failed unlock created an archive")
        do {
            let session = try unlock(password, create: true)
            try session.save(contact)
            try session.setVerification(for: contact, date: message.date)
            try session.prefer(owner)
            try session.append(message, to: contact.id)
            try require(try session.conversations().first?.publicKey == armor, "Recipient missing in active session")
            try require(try session.snapshot().threads.first?.publicKey == nil, "Recipient leaked to snapshot")
            try inspect(file, password: password, markers: markers, recipient: keyBody)
            print("PASS  Private archive excludes keys, credentials, readable content, identifiers and sidecars")
            let original = try Data(contentsOf: file)
            try reject("Concurrent unlock") { _ = try unlock(password) }
            for block in [armor, "-----BEGIN PGP PRIVATE KEY BLOCK-----", "-----BEGIN OPENSSH PRIVATE KEY-----"] {
                try reject("Key in plaintext") {
                    try session.append(SavedMessage(outgoing: true, text: "prefix\n" + block, armor: message.armor), to: contact.id)
                }
                try reject("Key in ciphertext") {
                    try session.append(SavedMessage(outgoing: false, text: message.text, armor: block), to: contact.id)
                }
                var named = contact
                named.label = block
                try reject("Key as contact name") { try session.save(named) }
            }
            try require(try session.messages(in: contact.id) == [message] && Data(contentsOf: file) == original,
                        "Blocked write changed history")
            print("PASS  Concurrent unlock and key blocks in names, sent text and received armor refused")
        }
        let original = try Data(contentsOf: file)
        try reject("Wrong password", .incorrect) { _ = try unlock(next) }
        try reject("Create over existing archive") { _ = try unlock(next, create: true) }
        try require(try Data(contentsOf: file) == original, "Failure overwrote an existing archive")
        do {
            let session = try unlock(password.decomposedStringWithCanonicalMapping)
            guard let saved = try session.conversations().first else { throw Failure("Contact missing after unlock") }
            try require(try saved.publicKey == nil && saved.isVerified && saved.owner == owner && saved.id == contact.id &&
                        session.preferredProfile() == owner && session.messages(in: contact.id) == [message],
                        "Contact, profile or messages failed round trip")
            try reject("Incorrect current password", .incorrect) { try session.rotatePassword(from: next, to: next) }
            try reject("Remove protection", .invalidPassword) { try session.rotatePassword(from: password, to: "") }
            try require(try Data(contentsOf: file) == original, "Rejected password change modified vault")
            try session.rotatePassword(from: password, to: next)
            try inspect(file, password: next, markers: markers + [password], recipient: keyBody)
        }
        try reject("Retired password", .incorrect) { _ = try unlock(password) }
        let rotated = try Data(contentsOf: file)
        try require(rotated.prefix(40) != original.prefix(40), "Password rotation reused salt")
        print("PASS  Lock releases the vault, identity and messages survive, only the new password opens it")
        var changed = rotated
        changed[changed.count - 1] ^= 1
        do {
            let session = try unlock(next)
            try changed.write(to: file)
            try reject("Stale writer") { try session.prefer(nil) }
            try require(try Data(contentsOf: file) == changed && session.preferredProfile() == owner, "Stale update persisted")
        }
        try reject("Modified authentication tag", .incorrect) { _ = try unlock(next) }
        try require(try Data(contentsOf: file) == changed, "Failed authentication wrote the archive")
        try rotated.write(to: file)
        print("PASS  Modified disk state rejects stale writes, rolls back memory and fails authentication")
        do {
            let session = try unlock(next)
            guard let saved = try session.conversations().first else { throw Failure("Contact missing after rotation") }
            _ = try session.eraseMessage(message, from: saved)
        }
        do {
            let session = try unlock(next)
            guard let saved = try session.conversations().first else { throw Failure("Contact lost after message deletion") }
            try require(try saved.count == 0 && session.messages(in: saved.id).isEmpty, "Deleted message restored")
            try session.erase(saved)
        }
        try require(try unlock(next).conversations().isEmpty, "Deleted conversation restored")
        print("PASS  Message and conversation deletions survive reopening")
    }

    static func checkLinks(_ root: URL) throws {
        let folder = root.appendingPathComponent("protected", isDirectory: true)
        let file = folder.appendingPathComponent("History.kfv")
        let link = folder.appendingPathComponent("linked.kfv")
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        let hardlink = folder.appendingPathComponent("other.kfv")
        let original = try Data(contentsOf: file)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        for item in [link, alias.appendingPathComponent("History.kfv")] {
            try reject("Symbolic link") { _ = try HistoryStore.session(at: item, password: next, create: false) }
        }
        try fm.linkItem(at: file, to: hardlink)
        try reject("Hard link") { _ = try HistoryStore.session(at: file, password: next, create: false) }
        try require(try Data(contentsOf: file) == original, "Link check changed target")
        print("PASS  Directory and file symlinks and multiply linked archives refused")
    }

    static func checkLegacy(_ root: URL, protected: Bool) throws {
        let folder = root.appendingPathComponent(protected ? "legacy-password" : "legacy-local", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("History.kfv")
        let old = LegacyHistory.file(nextTo: file)
        let key = SymmetricKey(size: .bits256)
        do {
            let legacy = try HistoryStore(file: old, key: key)
            try legacy.save(contact)
            try legacy.setVerification(for: contact, date: message.date)
            try legacy.append(message, to: contact.id)
            try legacy.prefer(owner)
            guard let row = try legacy.conversations().first else { throw Failure("Missing legacy fixture") }
            try insertLegacyArmor(row, file: old, key: key)
            if protected { try legacy.changePassword(from: nil, to: password) }
        }
        let original = try Data(contentsOf: old)
        if protected {
            try reject("Missing old credential", .required) { _ = try HistoryStore(file: old, key: key, legacyReadOnly: true) }
            try reject("Wrong old credential", .incorrect) {
                _ = try HistoryStore(file: old, key: key, password: next, legacyReadOnly: true)
            }
        }
        do {
            let reader = try HistoryStore(file: old, key: key, password: protected ? password : nil, legacyReadOnly: true)
            try reject("Write via migration reader") { try reader.prefer(nil) }
            let snapshot = try reader.snapshot()
            try require(snapshot.threads.first?.publicKey == nil, "Migration retained key armor")
            _ = try HistoryStore.session(at: file, password: next, create: true, importing: snapshot)
        }
        let archived = try HistoryStore.session(at: file, password: next, create: false)
        let who = try archived.conversations().first
        try require(try who?.publicKey == nil && who?.isVerified == true && archived.preferredProfile() == owner &&
                    archived.messages(in: contact.id) == [message], "Imported archive mismatch")
        try require(try Data(contentsOf: old) == original, "Migration changed legacy archive")
        try require(try Data(contentsOf: file).range(of: key.withUnsafeBytes { Data($0) }) == nil, "Legacy key in new vault")
        print("PASS  Read-only migration preserves the original \(protected ? "password-protected" : "local-key") fixture and drops recipient armor")
    }

    // Reproduce a v3 record in the synthetic fixture. The current model cannot
    // encode publicKey, so add the old field explicitly before sealing the row.
    static func insertLegacyArmor(_ row: Conversation, file: URL, key: SymmetricKey) throws {
        let bytes = try JSONEncoder().encode(row)
        guard var object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { throw Failure("Legacy row") }
        object["publicKey"] = armor
        let data = try JSONSerialization.data(withJSONObject: object)
        let aad = Data(("Keyfold/v1/thread/" + row.id.uuidString).utf8)
        guard let blob = try AES.GCM.seal(data, using: key, authenticating: aad).combined else { throw Failure("Fixture seal") }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw Failure("Legacy open") }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "UPDATE threads SET record=?", -1, &statement, nil) == SQLITE_OK else {
            throw Failure("Fixture statement")
        }
        try blob.withUnsafeBytes { raw in
            guard sqlite3_bind_blob(statement, 1, raw.baseAddress, Int32(blob.count), nil) == SQLITE_OK,
                  sqlite3_step(statement) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw Failure("Legacy insert") }
        }
    }
}
