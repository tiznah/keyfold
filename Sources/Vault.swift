import Foundation
import CommonCrypto
import CryptoKit
import Darwin

// These are the only objects in the on-disk archive. Conversation's CodingKeys
// explicitly exclude recipient armor. No drafts, data keys, or key envelopes.
struct VaultPayload: Codable {
    struct Entry: Codable {
        let thread: UUID
        let value: SavedMessage
    }
    var threads = [Conversation]()
    var entries = [Entry]()
    var preferred: String?
}

enum ContentPolicy {
    static func containsKey(_ value: String) -> Bool {
        guard value.contains("-----BEGIN") else { return false }
        return value.range(of: #"-----BEGIN [^\r\n-]{0,60}(PRIVATE|PUBLIC|SECRET) KEY"#,
                           options: [.regularExpression, .caseInsensitive]) != nil
    }
    static func check(_ values: String...) throws {
        guard !values.contains(where: containsKey) else {
            throw AppIssue("Keep key blocks out of messages and names. Use New Conversation for a public key.")
        }
    }
}

final class LocalVault {
    private static let magic = Data("Keyfold4".utf8)
    private static let saltSize = 32
    private static let limit = 128 * 1024 * 1024
    private static let accessError = AppIssue("Can’t access a private local history file. Check its location, permissions and available disk space.")
    private static let changed = AppIssue("History changed on disk. Lock and reopen Keyfold before saving again.")
    private let directory: Int32
    private let url: URL
    private var salt: Data
    private var key: SymmetricKey
    private var revision: SHA256.Digest?

    static var location: URL {
        URL.applicationSupportDirectory.appending(path: "Keyfold", directoryHint: .isDirectory)
            .appendingPathComponent("History.kfv")
    }
    static func validateLocal(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey, .isSymbolicLinkKey])
        guard url.isFileURL, values.volumeIsLocal == true, values.isUbiquitousItem != true,
              values.isSymbolicLink != true else { throw accessError }
    }
    // Hold an advisory lock on the directory across atomic file replacement.
    // Close on exec so GnuPG and any long-lived helpers never inherit the lock.
    private static func acquire(_ url: URL, create: Bool) throws -> Int32 {
        let parent = url.deletingLastPathComponent()
        if create {
            try validateLocal(parent.deletingLastPathComponent())
            if mkdir(parent.path, 0o700) != 0 && errno != EEXIST { throw accessError }
        }
        try validateLocal(parent)
        let fd = Darwin.open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            if fd >= 0 { close(fd) }
            throw accessError
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw AppIssue("History is already open. Lock the other Keyfold window and try again.")
        }
        return fd
    }

    private static func read(_ directory: Int32, _ name: String) throws -> Data {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw accessError }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1,
              info.st_size <= limit, info.st_size >= magic.count + saltSize + 28,
              let bytes = try handle.read(upToCount: Int(info.st_size) + 1), bytes.count == info.st_size,
              bytes.starts(with: magic) else { throw accessError }
        return bytes
    }
    private static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        let normalized = password.precomposedStringWithCanonicalMapping
        var buffer = Data(count: 32)
        defer { buffer.resetBytes(in: 0..<32) }
        let result = normalized.withCString { input in
            salt.withUnsafeBytes { bytes in
                buffer.withUnsafeMutableBytes { out in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), input, normalized.utf8.count,
                        bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        out.bindMemory(to: UInt8.self).baseAddress, 32)
                }
            }
        }
        guard result == kCCSuccess else { throw accessError }
        return SymmetricKey(data: buffer)
    }
    private static func newCredentials(_ password: String) throws -> (Data, SymmetricKey) {
        guard password.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12 else {
            throw HistoryPasswordError.invalidPassword
        }
        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        return (salt, try derive(password, salt: salt))
    }

    private init(directory: Int32, url: URL, salt: Data, key: SymmetricKey) {
        self.directory = directory
        self.url = url
        self.salt = salt
        self.key = key
    }
    deinit { close(directory) }

    static func open(url: URL, password: String, create: Bool) throws -> (LocalVault, VaultPayload) {
        let fd = try acquire(url, create: create)
        var owned = false
        defer { if !owned { close(fd) } }
        if create {
            let (salt, key) = try newCredentials(password)
            owned = true
            return (LocalVault(directory: fd, url: url, salt: salt, key: key), VaultPayload())
        }
        let bytes = try read(fd, url.lastPathComponent)
        let salt = Data(bytes.dropFirst(magic.count).prefix(saltSize))
        let key = try derive(password, salt: salt)
        let clear = try decrypt(bytes, salt: salt, key: key)
        let payload = try PropertyListDecoder().decode(VaultPayload.self, from: clear)
        let vault = LocalVault(directory: fd, url: url, salt: salt, key: key)
        owned = true
        vault.revision = SHA256.hash(data: bytes)
        return (vault, payload)
    }
    private static func decrypt(_ bytes: Data, salt: Data, key: SymmetricKey) throws -> Data {
        let header = magic + salt
        do {
            let box = try AES.GCM.SealedBox(combined: bytes.dropFirst(header.count))
            return try AES.GCM.open(box, using: key, authenticating: header)
        } catch { throw HistoryPasswordError.incorrect }
    }
    func rotate(_ payload: VaultPayload, current: String, password: String) throws {
        let bytes = try Self.read(directory, url.lastPathComponent)
        guard SHA256.hash(data: bytes) == revision else { throw Self.changed }
        _ = try Self.decrypt(bytes, salt: salt, key: Self.derive(current, salt: salt))
        let (salt, key) = try Self.newCredentials(password)
        try save(payload, salt: salt, key: key)
        self.salt = salt
        self.key = key
    }
    func save(_ payload: VaultPayload) throws { try save(payload, salt: salt, key: key) }

    private func save(_ payload: VaultPayload, salt: Data, key: SymmetricKey) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let header = Self.magic + salt
        let data = try encoder.encode(payload)
        guard data.count + header.count + 28 <= Self.limit else {
            throw AppIssue("Encrypted history reached 128 MB. Delete older messages to free space.")
        }
        guard let box = try AES.GCM.seal(data, using: key, authenticating: header).combined else {
            throw Self.accessError
        }
        let sealed = header + box
        let name = url.lastPathComponent
        if let revision {
            guard try SHA256.hash(data: Self.read(directory, name)) == revision else { throw Self.changed }
        }
        let tmp = ".keyfold-" + UUID().uuidString
        let fd = openat(directory, tmp, O_EXCL | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_WRONLY, 0o600)
        guard fd >= 0 else { throw Self.accessError }
        defer { unlinkat(directory, tmp, 0) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: sealed)
        try handle.synchronize()
        try handle.close()
        var file = url.deletingLastPathComponent().appendingPathComponent(tmp)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try file.setResourceValues(flags)
        let result = revision == nil
            ? renameatx_np(directory, tmp, directory, name, UInt32(RENAME_EXCL))
            : renameat(directory, tmp, directory, name)
        guard result == 0 else { throw Self.accessError }
        revision = SHA256.hash(data: sealed)
        _ = fsync(directory)
    }
}
