import Foundation
import CommonCrypto
import CryptoKit
import Security
import SQLite3

struct FingerprintCheck: Codable, Sendable {
    let fingerprint: String
    let owner: String?
    let date: Date
}

struct Conversation: Codable, Identifiable, Sendable {
    var id = UUID()
    let fingerprint: String
    var label: String
    var isOwn: Bool
    var publicKey: String? = nil
    enum CodingKeys: String, CodingKey {
        case id, fingerprint, label, isOwn, profile, verification, inboxHidden, count, updated
    }
    // Missing in v1.1–1.3 archives. An inbox belongs to its own primary key.
    var profile: String? = nil
    var owner: String? { isOwn ? fingerprint : profile }
    // Absent in older archives. A check belongs to this contact and profile.
    var verification: FingerprintCheck? = nil
    var isVerified: Bool {
        guard !isOwn, !fingerprint.isEmpty, let verification else { return false }
        return verification.fingerprint == fingerprint && verification.owner == owner
    }
    // The profile and its inbox share a record. Deleting the inbox keeps
    // the profile available and survives GPG key refreshes. Older rows omit this.
    var inboxHidden: Bool? = nil
    var isHiddenInbox: Bool { isOwn && inboxHidden == true && count == 0 }
    var count = 0
    var updated = Date()
    var shortID: String { String(fingerprint.suffix(8)) }
}

struct SavedMessage: Codable, Identifiable, Sendable, Equatable {
    var id = UUID()
    let outgoing: Bool
    let text: String
    let armor: String
    var date = Date()
    var signature: MessageSignature? = nil
    var signedBy: String? = nil
}

enum HistoryPasswordError: LocalizedError {
    case required, incorrect, invalidPassword

    var errorDescription: String? {
        switch self {
        case .required: return "Enter the history password to unlock your conversations."
        case .incorrect: return "Wrong password or damaged history. Check the password and try again."
        case .invalidPassword: return "Use at least 12 characters, excluding leading and trailing spaces."
        }
    }
}

// Read-only, user-initiated migration from versions through 3.0.
// New sessions never create, update or delete a Keychain item.
enum LegacyHistory {
    static func file(nextTo vault: URL) -> URL {
        vault.deletingLastPathComponent().appendingPathComponent("Conversations.sqlite")
    }
    #if !PREVIEW
    static func read(nextTo vault: URL, password: String?) throws -> VaultPayload {
        let file = file(nextTo: vault)
        try LocalVault.validateLocal(file.deletingLastPathComponent())
        try LocalVault.validateLocal(file)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.keyfold.messages.history.v1",
            kSecAttrAccount as String: "Keyfold conversation history",
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
            kSecAttrSynchronizable as String: false
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, data.count == 32 else {
            throw AppIssue("Import needs the original Keyfold history item in the login Keychain.")
        }
        return try HistoryStore(file: file, key: SymmetricKey(data: data), password: password,
                                legacyReadOnly: true).snapshot()
    }
    #endif
}

// Access one connection serially. Only random IDs, record sizes, relationships
// and row order are visible to SQLite. Secret data is sealed before binding.
final class HistoryStore {
    private let db: OpaquePointer
    private let rootKey: SymmetricKey
    private var key: SymmetricKey
    private var checkRecord: Data?
    private var passwordRecord: Data?
    private var vault: LocalVault?
    private var transientRecipients: [UUID: String] = [:]
    var passwordProtected: Bool { vault != nil || passwordRecord != nil }
    private let failure = AppIssue("Couldn’t access the history database. Check disk space and permissions.")
    private let damaged = AppIssue("Couldn’t authenticate this history. Check the original Keychain item and database.")

    init(file: URL?, key: SymmetricKey, password: String? = nil, legacyReadOnly: Bool = false) throws {
        var handle: OpaquePointer?
        #if PERSONAL
        guard file == nil || legacyReadOnly else { throw AppIssue("Legacy history is read-only.") }
        #endif
        let flags = (legacyReadOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
            | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(file?.path ?? ":memory:", &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw AppIssue("Couldn’t open the Keyfold history database.")
        }
        db = handle
        rootKey = key
        self.key = key
        sqlite3_busy_timeout(db, 1500)
        try execute("PRAGMA temp_store=MEMORY")
        try execute("PRAGMA trusted_schema=OFF")
        if legacyReadOnly {
            try execute("PRAGMA query_only=ON")
            try execute("BEGIN")
            guard let check = try metadata(1) else { throw damaged }
            passwordRecord = try metadata(3)
            self.key = try authenticate(check, password: password)
            checkRecord = check
            return
        }
        #if !PERSONAL
        if let file { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        #endif
        try execute("PRAGMA foreign_keys=ON")
        try execute("PRAGMA secure_delete=ON")
        try execute("PRAGMA synchronous=FULL")
        try transaction {
            try execute("CREATE TABLE IF NOT EXISTS metadata (id INTEGER PRIMARY KEY, record BLOB NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS threads (id TEXT PRIMARY KEY, record BLOB NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS messages (seq INTEGER PRIMARY KEY AUTOINCREMENT, id TEXT UNIQUE NOT NULL, thread TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE, record BLOB NOT NULL)")
            try execute("CREATE INDEX IF NOT EXISTS by_thread ON messages(thread,seq)")
            if let check = try metadata(1) {
                passwordRecord = try metadata(3)
                self.key = try authenticate(check, password: password)
                checkRecord = check
            } else {
                guard try rows("SELECT id,record FROM metadata LIMIT 1").isEmpty,
                      try rows("SELECT id,record FROM threads LIMIT 1").isEmpty,
                      try rows("SELECT id,record FROM messages LIMIT 1").isEmpty else { throw damaged }
                let check = try encode("Keyfold v1", "check")
                try execute("INSERT INTO metadata VALUES(1,?)", [], check)
                checkRecord = check
            }
        }
    }
    deinit { sqlite3_close_v2(db) }

    private func encode<T: Encodable>(_ value: T, _ context: String, using target: SymmetricKey? = nil) throws -> Data {
        try seal(JSONEncoder().encode(value), context, using: target ?? key)
    }
    static func session(at url: URL, password: String, create: Bool,
                        importing: VaultPayload? = nil) throws -> HistoryStore {
        let (vault, saved) = try LocalVault.open(url: url, password: password, create: create)
        let store = try HistoryStore(file: nil, key: SymmetricKey(size: .bits256))
        let payload = create ? (importing ?? VaultPayload()) : saved
        try store.transaction {
            if let preferred = payload.preferred {
                try ContentPolicy.check(preferred)
                try store.execute("INSERT INTO metadata VALUES(2,?)", [], store.encode(preferred, "profile"))
            }
            var seen = Set<UUID>()
            for item in payload.threads {
                guard seen.insert(item.id).inserted else { throw store.damaged }
                try store.write(item)
            }
            var counts: [UUID: Int] = [:]
            for entry in payload.entries {
                let message = entry.value
                try ContentPolicy.check(message.text, message.armor, message.signedBy ?? "")
                let mid = message.id.uuidString, tid = entry.thread.uuidString
                let sealed = try store.encode(message, "message/" + tid + "/" + mid)
                try store.execute("INSERT INTO messages(id,thread,record) VALUES(?,?,?)", [mid,tid], sealed)
                counts[entry.thread, default: 0] += 1
            }
            guard payload.threads.allSatisfy({ $0.count == counts[$0.id, default: 0] }) else { throw store.damaged }
        }
        if create { try vault.save(store.snapshot()) }
        store.vault = vault
        return store
    }

    func snapshot() throws -> VaultPayload {
        var result = VaultPayload()
        result.preferred = try preferredProfile()
        for var item in try conversations() {
            item.publicKey = nil
            result.threads.append(item)
            let page = try messages(in: item.id)
            guard item.count == page.count else { throw damaged }
            for value in page { result.entries.append(.init(thread: item.id, value: value)) }
        }
        guard sqlite3_int64(result.entries.count) == (try countMessages()) else { throw damaged }
        return result
    }
    private func countMessages() throws -> sqlite3_int64 {
        var count: sqlite3_int64 = -1
        try statement("SELECT count(*) FROM messages", [], nil) { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw damaged }
            count = sqlite3_column_int64(stmt, 0)
        }
        return count
    }

    func rotatePassword(from current: String, to next: String) throws {
        guard let vault else { throw AppIssue("This session doesn’t save history.") }
        try vault.rotate(snapshot(), current: current, password: next)
    }
    private func seal(_ data: Data, _ context: String, using key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(data, using: key, authenticating: Data(("Keyfold/v1/" + context).utf8))
        guard let bytes = box.combined else { throw failure }
        return bytes
    }
    private func open(_ bytes: Data, _ context: String, using key: SymmetricKey) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: bytes)
            return try AES.GCM.open(box, using: key, authenticating: Data(("Keyfold/v1/" + context).utf8))
        } catch { throw damaged }
    }
    private func decode<T: Decodable>(_ bytes: Data, _ context: String, using source: SymmetricKey? = nil) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: open(bytes, context, using: source ?? key))
        } catch { throw damaged }
    }

    // Metadata 3 contains only a random salt, authenticated by the original
    // Keychain key. The derived key and password are never stored.
    private func deriveKey(_ password: String, salt: Data) throws -> SymmetricKey {
        guard salt.count == 32 else { throw damaged }
        let normalized = password.precomposedStringWithCanonicalMapping
        var derived = Data(count: 32)
        defer { derived.resetBytes(in: 0..<32) }
        let status = normalized.withCString { bytes in
            salt.withUnsafeBytes { saltBytes in
                derived.withUnsafeMutableBytes { output in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), bytes, normalized.utf8.count,
                                         saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                                         output.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw AppIssue("Couldn’t derive the history encryption key.") }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: rootKey, salt: derived,
                                      info: Data("Keyfold/history/password/v1".utf8), outputByteCount: 32)
    }

    private func authenticate(_ check: Data, password: String?) throws -> SymmetricKey {
        var candidate = rootKey
        if let passwordRecord {
            let salt: Data = try decode(passwordRecord, "password/v1", using: rootKey)
            guard let password else { throw HistoryPasswordError.required }
            candidate = try deriveKey(password, salt: salt)
        }
        do {
            let marker: String = try decode(check, "check", using: candidate)
            guard marker == "Keyfold v1" else { throw damaged }
        } catch {
            if passwordProtected { throw HistoryPasswordError.incorrect }
            throw damaged
        }
        return candidate
    }

    private func metadata(_ id: Int) throws -> Data? {
        try rows("SELECT id,record FROM metadata WHERE id=?", [String(id)]).first?.1
    }

    // The AES-GCM check gets a fresh nonce on every rekey, even when going
    // back to Keychain-only storage. Check it under the SQLite write lock.
    private func ensureCurrent() throws {
        guard let checkRecord else { return } // Opening the database.
        guard try metadata(1) == checkRecord, try metadata(3) == passwordRecord else {
            throw AppIssue("History protection changed. Lock Keyfold and reopen your conversations.")
        }
    }

    #if !PERSONAL
    // Legacy archive fixture generation for migration tests only.
    func changePassword(from current: String?, to newPassword: String?) throws {
        if let newPassword, newPassword.trimmingCharacters(in: .whitespacesAndNewlines).count < 12 {
            throw HistoryPasswordError.invalidPassword
        }
        var nextKey = rootKey
        var nextPasswordRecord: Data?
        var nextCheck: Data?
        try transaction {
            guard let checkRecord else { throw damaged }
            _ = try authenticate(checkRecord, password: current)
            if let newPassword {
                let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                nextKey = try deriveKey(newPassword, salt: salt)
                nextPasswordRecord = try encode(salt, "password/v1", using: rootKey)
            }
            guard try rows("SELECT id,record FROM metadata WHERE id NOT IN (1,2,3) LIMIT 1").isEmpty else {
                throw AppIssue("Update Keyfold before changing history protection for this database.")
            }
            try reencryptRecords(using: nextKey)
            if let nextPasswordRecord {
                try execute("INSERT OR REPLACE INTO metadata VALUES(3,?)", [], nextPasswordRecord)
            } else {
                try execute("DELETE FROM metadata WHERE id=3")
            }
            nextCheck = try encode("Keyfold v1", "check", using: nextKey)
            try execute("UPDATE metadata SET record=? WHERE id=1", [], nextCheck)
        }
        // Only swap session state after COMMIT. A failed migration leaves
        // the old credentials and the existing connection usable.
        key = nextKey
        passwordRecord = nextPasswordRecord
        checkRecord = nextCheck
    }

    private func reencryptRecords(using nextKey: SymmetricKey) throws {
        // Reseal authenticated bytes directly so optional and unknown fields
        // survive. Page through messages without writing plaintext to SQLite.
        func reseal(_ bytes: Data, _ context: String) throws -> Data {
            try seal(open(bytes, context, using: key), context, using: nextKey)
        }
        if let profile = try metadata(2) {
            try execute("UPDATE metadata SET record=? WHERE id=2", [], reseal(profile, "profile"))
        }
        for (id, bytes) in try rows("SELECT id,record FROM threads") {
            try execute("UPDATE threads SET record=?2 WHERE id=?1", [id], reseal(bytes, "thread/" + id))
        }
        var cursor: String?
        while true {
            let query = "SELECT thread||'/'||id,record FROM messages"
            let batch = try rows(query + (cursor == nil ? "" : " WHERE id>?") + " ORDER BY id LIMIT 32",
                                 cursor.map { [$0] } ?? [])
            guard !batch.isEmpty else { break }
            for (path, bytes) in batch {
                let ids = path.split(separator: "/", omittingEmptySubsequences: false)
                guard ids.count == 2, UUID(uuidString: String(ids[0])) != nil,
                      UUID(uuidString: String(ids[1])) != nil else { throw damaged }
                let id = String(ids[1])
                try execute("UPDATE messages SET record=?2 WHERE id=?1", [id], reseal(bytes, "message/" + path))
                guard sqlite3_changes(db) == 1 else { throw damaged }
                cursor = id
            }
        }
    }

    #endif

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            try ensureCurrent()
            let before = sqlite3_total_changes64(db)
            let result = try body()
            if let vault, sqlite3_total_changes64(db) != before {
                try vault.save(snapshot())
            }
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
    private func statement(_ sql: String, _ ids: [String], _ data: Data?, _ body: (OpaquePointer) throws -> Void) throws {
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let stmt = pointer else { throw failure }
        defer { sqlite3_finalize(stmt) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, id) in ids.enumerated() {
            guard sqlite3_bind_text(stmt, Int32(i + 1), id, -1, copy) == SQLITE_OK else { throw failure }
        }
        if let data {
            let status = data.withUnsafeBytes {
                sqlite3_bind_blob(stmt, Int32(ids.count + 1), $0.baseAddress, Int32(data.count), copy)
            }
            guard status == SQLITE_OK else { throw failure }
        }
        try body(stmt)
    }
    private func execute(_ sql: String, _ ids: [String] = [], _ data: Data? = nil) throws {
        try statement(sql, ids, data) { stmt in
            var rc = sqlite3_step(stmt)
            while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
            guard rc == SQLITE_DONE else { throw failure }
        }
    }
    private func rows(_ sql: String, _ ids: [String] = []) throws -> [(String, Data)] {
        var result = [(String, Data)]()
        try statement(sql, ids, nil) { stmt in
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { return }
                guard rc == SQLITE_ROW, let name = sqlite3_column_text(stmt, 0),
                      let bytes = sqlite3_column_blob(stmt, 1) else { throw failure }
                result.append((String(cString: name), Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 1)))))
            }
        }
        return result
    }
    private func thread(_ row: (String, Data)) throws -> Conversation {
        var value: Conversation = try decode(row.1, "thread/" + row.0)
        guard value.id.uuidString == row.0 else { throw damaged }
        value.publicKey = transientRecipients[value.id]
        return value
    }
    private func lookup(_ id: UUID) throws -> Conversation {
        guard let row = try rows("SELECT id,record FROM threads WHERE id=?", [id.uuidString]).first else {
            throw AppIssue("This conversation no longer exists. Refresh the conversation list.")
        }
        return try thread(row)
    }
    func conversations() throws -> [Conversation] {
        try ensureCurrent()
        return try rows("SELECT id,record FROM threads").map(thread).sorted { $0.updated > $1.updated }
    }
    func preferredProfile() throws -> String? {
        try ensureCurrent()
        guard let item = try metadata(2) else { return nil }
        return try decode(item, "profile")
    }
    func prefer(_ fingerprint: String?) throws {
        try ContentPolicy.check(fingerprint ?? "")
        try transaction {
            try execute("INSERT OR REPLACE INTO metadata VALUES(2,?)", [], encode(fingerprint ?? "", "profile"))
        }
    }

    // Resolve legacy threads only when there is a single possible inbox.
    // Existing assignments always win, including for keys no longer installed.
    func synchronize(_ keys: [KeyInfo]) throws {
        try transaction {
            var items = try conversations()
            for key in keys where !items.contains(where: { $0.isOwn && $0.fingerprint == key.fingerprint }) {
                if let index = items.firstIndex(where: { $0.owner == nil && $0.fingerprint == key.fingerprint }) {
                    items[index].isOwn = true
                    try write(items[index])
                } else {
                    let inbox = Conversation(fingerprint: key.fingerprint, label: key.label, isOwn: true, publicKey: nil)
                    try write(inbox)
                    items.append(inbox)
                }
            }
            let inboxes = items.filter(\.isOwn)
            if inboxes.count == 1, let fp = inboxes.first?.fingerprint {
                let existing = Set(items.filter { $0.owner == fp }.map(\.fingerprint))
                for var item in items where item.owner == nil && !existing.contains(item.fingerprint) {
                    item.profile = fp
                    try write(item)
                }
            }
        }
    }

    func assignUnlinked(_ id: UUID, to fingerprint: String) throws {
        try transaction {
            var item = try lookup(id)
            let items = try conversations()
            guard item.owner == nil, items.contains(where: { $0.isOwn && $0.fingerprint == fingerprint }) else {
                throw AppIssue("Refresh the profiles and try again.")
            }
            guard !items.contains(where: { $0.owner == fingerprint && $0.fingerprint == item.fingerprint }) else {
                throw AppIssue("This profile already has a chat for that key. Choose another profile or keep this history in Unassigned.")
            }
            item.profile = fingerprint
            try write(item)
        }
    }
    private func write(_ item: Conversation) throws {
        try ContentPolicy.check(item.label, item.fingerprint, item.profile ?? "", item.verification?.owner ?? "",
                                item.verification?.fingerprint ?? "")
        let id = item.id.uuidString
        let sealed = try encode(item, "thread/" + id)
        try execute("INSERT INTO threads(id,record) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET record=excluded.record", [id], sealed)
    }
    func save(_ item: Conversation) throws {
        try transaction {
            var copy = item
            if let row = try rows("SELECT id,record FROM threads WHERE id=?", [item.id.uuidString]).first {
                let current = try thread(row)
                guard current.fingerprint == item.fingerprint, current.owner == item.owner, current.isOwn == item.isOwn else { throw damaged }
                copy.verification = current.verification
                copy.count = current.count
                copy.updated = current.updated
            } else {
                guard try !conversations().contains(where: { $0.fingerprint == item.fingerprint && $0.owner == item.owner }) else {
                    throw AppIssue("This key already has a conversation. Refresh to open it.")
                }
                copy.count = 0
            }
            try write(copy)
        }
        transientRecipients[item.id] = item.publicKey
    }
    func setVerification(for contact: Conversation, date: Date?) throws {
        try transaction {
            var current = try lookup(contact.id)
            guard !current.isOwn, !current.fingerprint.isEmpty, current.fingerprint == contact.fingerprint,
                  current.owner == contact.owner else { throw AppIssue("The contact or profile changed. Check the key again.") }
            current.verification = date.map { FingerprintCheck(fingerprint: current.fingerprint, owner: current.owner, date: $0) }
            try write(current)
        }
    }

    func append(_ message: SavedMessage, to id: UUID) throws {
        try ContentPolicy.check(message.text, message.armor, message.signedBy ?? "")
        try transaction {
            var item = try lookup(id)
            let mid = message.id.uuidString, tid = id.uuidString
            let sealed = try encode(message, "message/" + tid + "/" + mid)
            try execute("INSERT INTO messages(id,thread,record) VALUES(?,?,?)", [mid,tid], sealed)
            item.inboxHidden = nil
            item.count += 1
            item.updated = message.date
            try write(item)
        }
    }
    func messages(in id: UUID, limit: Int? = nil, offset: Int = 0) throws -> [SavedMessage] {
        try ensureCurrent()
        let tid = id.uuidString
        let sql = "SELECT id,record FROM messages WHERE thread=? ORDER BY seq DESC LIMIT ? OFFSET ?"
        return try rows(sql, [tid, String(limit ?? -1), String(offset)]).reversed().map { row in
            let item: SavedMessage = try decode(row.1, "message/" + tid + "/" + row.0)
            guard item.id.uuidString == row.0 else { throw damaged }
            return item
        }
    }
    // Compare under the write lock. Another window may have renamed,
    // reassigned or received a message since the confirmation opened.
    private func confirmedThread(_ expected: Conversation) throws -> Conversation {
        let item = try lookup(expected.id)
        guard item.owner == expected.owner, item.isOwn == expected.isOwn,
              item.fingerprint == expected.fingerprint, item.label == expected.label,
              item.count == expected.count, item.updated == expected.updated, !item.isHiddenInbox else {
            throw AppIssue("This conversation changed. Refresh the list and review it again.")
        }
        return item
    }

    @discardableResult
    func eraseMessage(_ message: SavedMessage, from expected: Conversation) throws -> Conversation {
        try transaction {
            var item = try confirmedThread(expected)
            let tid = item.id.uuidString, mid = message.id.uuidString
            guard item.count > 0,
                  let row = try rows("SELECT id,record FROM messages WHERE id=? AND thread=?", [mid, tid]).first,
                  try decode(row.1, "message/" + tid + "/" + mid) == message else {
                throw AppIssue("This message changed or moved. Reopen the conversation and try again.")
            }
            try execute("DELETE FROM messages WHERE id=? AND thread=?", [mid, tid])
            guard sqlite3_changes(db) == 1 else { throw failure }
            item.count -= 1
            if item.count > 0 {
                guard let last = try messages(in: item.id, limit: 1).last else { throw damaged }
                item.updated = last.date
            }
            try write(item)
            return item
        }
    }

    func erase(_ expected: Conversation, clearOnly: Bool = false) throws {
        try transaction {
            var item = try confirmedThread(expected)
            guard !clearOnly || item.isOwn else {
                throw AppIssue("This conversation changed. Refresh the list and review it again.")
            }
            if item.isOwn {
                try execute("DELETE FROM messages WHERE thread=?", [item.id.uuidString])
                item.count = 0
                if !clearOnly {
                    item.inboxHidden = true
                    item.publicKey = nil
                }
                try write(item)
            } else {
                // Foreign keys cascade to the messages for only this thread.
                try execute("DELETE FROM threads WHERE id=?", [item.id.uuidString])
            }
        }
        if !clearOnly { transientRecipients[expected.id] = nil }
    }

    func move(_ message: SavedMessage, from id: UUID, to destination: UUID) throws {
        try ContentPolicy.check(message.text, message.armor, message.signedBy ?? "")
        guard id != destination else { return }
        try transaction {
            var source = try lookup(id), target = try lookup(destination)
            guard source.owner == target.owner else { throw AppIssue("Messages can only move within the same profile.") }
            let mid = message.id.uuidString, tid = destination.uuidString
            let sealed = try encode(message, "message/" + tid + "/" + mid)
            try execute("UPDATE messages SET thread=?1,record=?4 WHERE id=?2 AND thread=?3",
                        [tid, mid, id.uuidString], sealed)
            guard sqlite3_changes(db) == 1 else { throw failure }
            source.count -= 1
            target.inboxHidden = nil
            target.count += 1
            target.updated = max(target.updated, message.date)
            try write(source)
            try write(target)
        }
    }
}
