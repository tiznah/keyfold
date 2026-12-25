import CryptoKit
import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func check(_ label: String, _ condition: Bool) throws {
    guard condition else { throw TestFailure(label) }
    print("PASS  \(label)")
}

// Check the main database and sidecars both before and after a clean close.
private func checkStorage(in directory: URL, markers: [String], key: SymmetricKey) throws {
    let rawKey = key.withUnsafeBytes { Data($0) }
    let needles = [rawKey, Data(rawKey.base64EncodedString().utf8)] +
        markers.flatMap { [Data($0.utf8), $0.data(using: .utf16LittleEndian)!] }
    let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    var bytesRead = 0
    for file in files where !file.hasDirectoryPath {
        let bytes = try Data(contentsOf: file)
        bytesRead += bytes.count
        if needles.contains(where: { bytes.range(of: $0) != nil }) {
            throw TestFailure("Readable history data found in \(file.lastPathComponent)")
        }
    }
    guard bytesRead > 0 else { throw TestFailure("No database files to check") }
}

@main
struct HistoryTests {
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
        let alice = Conversation(fingerprint: String(repeating: "ABCDEF0123", count: 4),
                                 label: "AliceTest 🪴 <alice@example.invalid>", isOwn: false,
                                 publicKey: "-----BEGIN PGP PUBLIC KEY BLOCK-----\n\nFixtureKeyBody\n-----END PGP PUBLIC KEY BLOCK-----")
        let other = Conversation(fingerprint: String(repeating: "9876543210", count: 4),
                                 label: "OtherIdentity", isOwn: true, publicKey: nil)
        let first = SavedMessage(outgoing: true, text: "  OutboundText\t東京 💬\nCafe\u{301}\n", armor: "OutgoingArmor")
        let separate = SavedMessage(outgoing: false, text: "OtherThreadText", armor: "OtherThreadArmor")
        let reply = SavedMessage(outgoing: false, text: "ReplyText مرحباً\n\n", armor: "ReplyArmor")
        let markers = [alice.fingerprint, other.fingerprint, "AliceTest", other.label, "FixtureKeyBody",
                       "OutboundText", "ReplyText", separate.text, first.armor, separate.armor, reply.armor, "NewAlias"]
        do {
            let db = try HistoryStore(file: file, key: key)
            try check("A new history starts empty", try db.conversations().isEmpty)
            try db.save(alice)
            try db.save(other)
            try db.append(first, to: alice.id)
            try db.append(separate, to: other.id)
            try db.append(reply, to: alice.id)
            try withExtendedLifetime(db) { try checkStorage(in: directory, markers: markers, key: key) }
        }
        try checkStorage(in: directory, markers: markers, key: key)
        print("PASS  No readable test identities, keys, text or armor in database files or sidecars")
        do {
            let wrong = try HistoryStore(file: file, key: SymmetricKey(size: .bits256))
            _ = try wrong.conversations()
            throw TestFailure("Wrong key was accepted")
        } catch let error as TestFailure { throw error }
        catch { print("PASS  The wrong key is refused") }

        do {
            let db = try HistoryStore(file: file, key: key)
            let list = try db.conversations()
            guard var saved = list.first(where: { $0.id == alice.id }),
                  let second = list.first(where: { $0.id == other.id }) else {
                throw TestFailure("Missing conversation on reopen")
            }
            try check("Reopening restores fingerprints and counts without recipient keys",
                      list.count == 2 && saved.label == alice.label && saved.publicKey == nil &&
                      saved.fingerprint == alice.fingerprint && saved.count == 2 &&
                      second.publicKey == nil && second.count == 1)
            let rows = try db.messages(in: alice.id)
            try check("Interleaved messages stay in their own conversation, oldest first",
                      rows.map(\.id) == [first.id, reply.id] && rows.map(\.outgoing) == [true, false])
            try check("Unicode, whitespace and original armor round-trip",
                      rows[0].text.utf8.elementsEqual(first.text.utf8) && rows[1].text.utf8.elementsEqual(reply.text.utf8) &&
                      rows.map(\.armor) == [first.armor, reply.armor])
            saved.label = "NewAlias 🌲"
            try db.save(saved)
        }
        try checkStorage(in: directory, markers: markers, key: key)
        do {
            let db = try HistoryStore(file: file, key: key)
            let list = try db.conversations()
            let renamed = list.first { $0.id == alice.id }
            try check("Renaming persists without duplicating the conversation or losing messages",
                      try list.count == 2 && renamed?.label == "NewAlias 🌲" && renamed?.publicKey == nil &&
                      db.messages(in: alice.id).map(\.id) == [first.id, reply.id])
            guard let renamed else { throw AppIssue("Missing contact") }
            try db.erase(renamed)
        }
        let reopened = try HistoryStore(file: file, key: key)
        try check("Deleting one conversation preserves the other across reopen",
                  try reopened.conversations().map(\.id) == [other.id] &&
                  reopened.messages(in: other.id).map(\.id) == [separate.id])
        // Simulate v1.3 records whose sealed JSON carries no profile field.
        let legacy = try HistoryStore(file: nil, key: key)
        try legacy.save(alice)
        try legacy.append(first, to: alice.id)
        let a = KeyInfo(fingerprint: other.fingerprint, label: "First key", usable: true)
        let b = KeyInfo(fingerprint: String(repeating: "7676543210", count: 4), label: "Second key", usable: true)
        try legacy.synchronize([a,b])
        try check("Ambiguous older contacts stay unassigned", try legacy.conversations().first(where: { $0.id == alice.id })?.owner == nil)
        try legacy.assignUnlinked(alice.id, to: b.fingerprint)
        try legacy.synchronize([a,b])
        try check("Explicit profile assignment keeps the original conversation and messages",
                  try legacy.conversations().first(where: { $0.id == alice.id })?.owner == b.fingerprint &&
                  legacy.messages(in: alice.id).map(\.id) == [first.id])
        let single = try HistoryStore(file: nil, key: key)
        try single.save(alice)
        try single.synchronize([a])
        try single.synchronize([a,b])
        try check("Single-key migration remains stable when a second key is added",
                  try single.conversations().first(where: { $0.id == alice.id })?.owner == a.fingerprint)
        // Restoring the original identifier must not resurrect deleted messages.
        try reopened.save(alice)
        try check("Deleting a conversation also removes its messages", try reopened.messages(in: alice.id).isEmpty)
    }
}
