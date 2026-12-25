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

// Inspect the disposable SQLite fixture independently of HistoryStore's unlock
// flow. Map each sealed payload to its associated data, excluding salt metadata.
private func records(_ file: URL, execute sql: String? = nil) throws -> [String: Data] {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
        throw Failure("Cannot open fixture")
    }
    if let sql {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Failure("Fixture update failed") }
    }
    let query = """
        SELECT 'check',record FROM metadata WHERE id=1
        UNION ALL SELECT 'profile',record FROM metadata WHERE id=2
        UNION ALL SELECT 'thread/'||id,record FROM threads
        UNION ALL SELECT 'message/'||thread||'/'||id,record FROM messages
        """
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { throw Failure("Fixture query failed") }
    var result = [String: Data]()
    while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return result }
        guard rc == SQLITE_ROW, let name = sqlite3_column_text(stmt, 0),
              let bytes = sqlite3_column_blob(stmt, 1) else { throw Failure("Invalid fixture record") }
        result[String(cString: name)] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))
    }
}

private func keychainAlone(_ records: [String: Data], key: SymmetricKey, shouldOpen: Bool) throws {
    for (context, bytes) in records {
        let box = try AES.GCM.SealedBox(combined: bytes)
        let opened = try? AES.GCM.open(box, using: key, authenticating: Data(("Keyfold/v1/" + context).utf8))
        try require((opened != nil) == shouldOpen, "Unexpected access using only the original key at \(context)")
    }
}

@main
struct HistoryPasswordTests {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("FAIL  \(error)\n".utf8))
            exit(1)
        }
    }

    static func run() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let file = directory.appendingPathComponent("history.sqlite")
        let key = SymmetricKey(size: .bits256)
        let first = "  Thé " + UUID().uuidString + " 🗝️  "
        let second = UUID().uuidString
        let owner = String(repeating: "AB23450678", count: 4)
        let contact = Conversation(fingerprint: String(repeating: "FEDCBA0912", count: 4),
                                   label: "FixtureContact", isOwn: false, publicKey: "FixturePublicKey", profile: owner)
        let checked = Date(timeIntervalSince1970: 1_700_000_000)
        var messages = (0..<70).map {
            SavedMessage(outgoing: $0.isMultiple(of: 2), text: "Confidential fixture \($0)", armor: "Armored fixture \($0)")
        }
        messages[0].signature = .valid(contact.fingerprint)
        messages[0].signedBy = contact.fingerprint

        func checkContent(_ store: HistoryStore) throws {
            let threads = try store.conversations()
            let saved = threads.first { $0.id == contact.id }
            try require(threads.count == 2 && saved?.owner == owner && saved?.isVerified == true &&
                        saved?.verification?.date == checked && saved?.count == messages.count &&
                        (saved?.publicKey == nil || saved?.publicKey == contact.publicKey), "Lost conversation identity or verification")
            try require(try store.preferredProfile() == owner, "Lost preferred profile")
            let restored = try store.messages(in: contact.id)
            try require(restored.map(\.id) == messages.map(\.id) && restored.map(\.armor) == messages.map(\.armor) &&
                        restored.map(\.text) == messages.map(\.text), "Changed message contents or order")
            try require(restored[0].signature == messages[0].signature && restored[0].signedBy == messages[0].signedBy &&
                        restored[1].signature == nil && restored[1].signedBy == nil, "Lost signature metadata")
        }

        let original = try HistoryStore(file: file, key: key)
        try require(!original.passwordProtected, "Default database needs a password")
        try original.synchronize([KeyInfo(fingerprint: owner, label: "ProfileFixture", usable: true)])
        try original.prefer(owner)
        try original.save(contact)
        try original.setVerification(for: contact, date: checked)
        for message in messages { try original.append(message, to: contact.id) }
        let oldConnection = try HistoryStore(file: file, key: key)
        let before = try records(file)
        try require(before.count == messages.count + 4, "Incomplete raw fixture")
        try keychainAlone(before, key: key, shouldOpen: true)
        try reject("Weak new password", .invalidPassword) {
            try original.changePassword(from: nil, to: "    short        ")
        }
        try require(try before == records(file), "Invalid password wrote records")
        print("PASS  Existing Keychain-only history opens and rejects short new passwords without writes")

        try original.changePassword(from: nil, to: first)
        try require(original.passwordProtected, "New protection is not active")
        try checkContent(original)
        let protected = try records(file)
        try require(protected.keys == before.keys && protected.allSatisfy { before[$0.key] != $0.value },
                    "Did not replace all payloads while keeping IDs")
        try keychainAlone(protected, key: key, shouldOpen: false)
        let markers = [first, second, owner, contact.fingerprint, contact.label, contact.publicKey!,
                       messages[0].text, messages[0].armor]
        let needles = [key.withUnsafeBytes { Data($0) }] + markers.flatMap {
            [Data($0.utf8), $0.data(using: .utf16LittleEndian)!]
        }
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            let raw = try Data(contentsOf: url)
            try require(!needles.contains { raw.range(of: $0) != nil }, "Found readable history or credential material")
            try require(!before.values.contains { raw.range(of: $0) != nil }, "Found a previous ciphertext after rekey")
        }
        print("PASS  All records including profile metadata require both credentials and use the same random IDs")

        try reject("Missing password", .required) { _ = try HistoryStore(file: file, key: key) }
        try reject("Incorrect password", .incorrect) { _ = try HistoryStore(file: file, key: key, password: second) }
        try reject("Wrong key") { _ = try HistoryStore(file: file, key: SymmetricKey(size: .bits256), password: first) }
        try reject("Missing current password", .required) { try original.changePassword(from: nil, to: nil) }
        try reject("Wrong current password", .incorrect) { try original.changePassword(from: second, to: nil) }
        try require(try protected == records(file), "Failed access modified data")
        let reopened = try HistoryStore(file: file, key: key, password: first.decomposedStringWithCanonicalMapping)
        try checkContent(reopened)
        print("PASS  Reopening authenticates before use and preserves Unicode, signatures and checked fingerprints")

        try reject("Old connection profile write") { try oldConnection.prefer(nil) }
        try reject("Old connection delete") { try oldConnection.erase(contact) }
        let fresh = SavedMessage(outgoing: true, text: "Fresh fixture", armor: "Fresh fixture armor")
        try reject("Old connection append") { try oldConnection.append(fresh, to: contact.id) }
        try reject("Old connection rekey") { try oldConnection.changePassword(from: nil, to: second) }
        try reject("Old connection read") { _ = try oldConnection.conversations() }
        try checkContent(reopened)
        print("PASS  Previously open connections cannot read, modify, delete or rekey protected history")

        // Force an error after updating the encrypted profile, threads and messages.
        _ = try records(file, execute: """
            CREATE TRIGGER fail_rekey BEFORE UPDATE ON metadata WHEN OLD.id = 1
            BEGIN SELECT RAISE(ABORT,'simulated write failure'); END;
            """)
        try reject("Interrupted rotation") { try reopened.changePassword(from: first, to: second) }
        try require(try protected == records(file, execute: "DROP TRIGGER fail_rekey"), "Failed rekey was partially committed")
        try checkContent(reopened)
        try checkContent(HistoryStore(file: file, key: key, password: first))
        print("PASS  An interrupted change rolls back all rows and keeps the old session and password usable")

        try reopened.changePassword(from: first, to: second)
        try reopened.append(fresh, to: contact.id)
        messages.append(fresh)
        try reject("Superseded password", .incorrect) { _ = try HistoryStore(file: file, key: key, password: first) }
        try reject("Superseded open session") { try original.erase(contact, clearOnly: true) }
        let rotated = try HistoryStore(file: file, key: key, password: second)
        try checkContent(rotated)
        try keychainAlone(records(file), key: key, shouldOpen: false)
        let stripped = directory.appendingPathComponent("stripped.sqlite")
        try FileManager.default.copyItem(at: file, to: stripped)
        _ = try records(stripped, execute: "DELETE FROM metadata WHERE id=3")
        try reject("Stripped password metadata") { _ = try HistoryStore(file: stripped, key: key) }
        print("PASS  Rotation rejects the old password and removing salt metadata cannot downgrade access")

        try rotated.changePassword(from: second, to: nil)
        try require(!rotated.passwordProtected, "Password remained enabled")
        try reject("Pre-rotation session after disabling") { try reopened.erase(contact) }
        try reject("Original session after disabling") { try oldConnection.prefer(nil) }
        try checkContent(HistoryStore(file: file, key: key))
        try keychainAlone(records(file), key: key, shouldOpen: true)
        print("PASS  Disabling explicitly returns every record to Keychain-only protection without reviving stale sessions")
    }
}
