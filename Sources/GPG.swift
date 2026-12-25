import Foundation
import Darwin

struct AppIssue: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// A valid message signature proves possession of the signing key. Whether
// a person owns that key is a separate, manual fingerprint check.
enum MessageSignature: Codable, Sendable, Equatable {
    case unsigned, unavailable, valid(String), different(String), invalid
}

enum KeyExpiration: String, CaseIterable, Sendable {
    case oneYear = "1y", twoYears = "2y", fiveYears = "5y", never = "never"
    var title: String {
        switch self {
        case .oneYear: return "1 year"
        case .twoYears: return "2 years"
        case .fiveYears: return "5 years"
        case .never: return "Never"
        }
    }
}

enum KeyAlgorithm: String, CaseIterable, Sendable {
    case curve25519 = "Curve25519"
    case rsa3072 = "RSA 3072"
    var gpgSpec: [String] {
        switch self {
        case .curve25519: return ["Key-Type: eddsa", "Key-Curve: Ed25519", "Key-Usage: sign",
                                  "Subkey-Type: ecdh", "Subkey-Curve: Curve25519", "Subkey-Usage: encrypt"]
        case .rsa3072: return ["Key-Type: RSA", "Key-Length: 3072", "Key-Usage: sign",
                               "Subkey-Type: RSA", "Subkey-Length: 3072", "Subkey-Usage: encrypt"]
        }
    }
}

struct KeyInfo: Identifiable, Sendable {
    let fingerprint: String
    var label: String
    let usable: Bool
    var id: String { fingerprint }
    var grouped: String {
        stride(from: 0, to: fingerprint.count, by: 4).map {
            String(fingerprint.dropFirst($0).prefix(4))
        }.joined(separator: " ")
    }
}

// Message data travels only over pipes. Log diagnostics never share the status channel.
private final class Reader: @unchecked Sendable {
    private let done = DispatchGroup()
    private var bytes = Data()
    private var failure: Error?

    init(_ file: FileHandle, limit: Int) {
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { try? file.close(); done.leave() }
            do {
                while let chunk = try file.read(upToCount: 65536), !chunk.isEmpty {
                    guard bytes.count + chunk.count <= limit else {
                        throw AppIssue("GPG returned too much data. Try a smaller message or public key.")
                    }
                    bytes.append(chunk)
                }
            } catch { failure = error }
        }
    }
    func value() throws -> Data {
        done.wait()
        if let failure { throw failure }
        return bytes
    }
}

// GnuPG expects a path for --recipient-file. The two directions of an
// anonymous local socket carry independent streams. GPG reads the public key
// via /dev/fd/2 and writes status events back on fd 2. No named socket, file,
// environment variable or command argument ever contains the key itself.
private final class RecipientChannel: @unchecked Sendable {
    let parent: FileHandle
    let child: FileHandle
    private let writer: FileHandle
    private let done = DispatchGroup()
    private var sent = false

    init() throws {
        let failure = AppIssue("Couldn’t open a private channel for the recipient’s public key.")
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw failure }
        parent = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        let copy = dup(pair[0])
        guard copy >= 0 else { throw failure }
        writer = FileHandle(fileDescriptor: copy, closeOnDealloc: true)
        guard fcntl(copy, F_SETNOSIGPIPE, 1) == 0 else { throw failure }
    }

    func send(_ key: String) throws {
        try child.close()
        done.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer {
                // Signal EOF on the key stream while keeping the status reader open.
                _ = shutdown(writer.fileDescriptor, SHUT_WR)
                try? writer.close()
                done.leave()
            }
            do { try writer.write(contentsOf: Data(key.utf8)); sent = true }
            catch { sent = false }
        }
    }

    func succeeded() -> Bool {
        done.wait()
        return sent
    }
}

private struct Reply {
    let success: Bool
    let bytes: Data
    let events: [[String]]
    func has(_ name: String) -> Bool { events.contains { $0.first == name } }
    func count(_ name: String) -> Int { events.filter { $0.first == name }.count }
    var text: String { String(decoding: bytes, as: UTF8.self) }
}

struct GPG: Sendable {
    static let messageLimit = 1_048_576
    static let armorLimit = 2_097_152
    static let privateWarning = "Keep private keys in GPG Keychain. Only paste public keys or messages here."
    private let home: URL?
    private let executable: URL?
    private let bundled: URL?

    init(home: URL? = nil) {
        // Distributed builds exclusively use the accompanying, pinned engine
        // and the account's default GnuPG home.
        #if PERSONAL
        self.home = nil
        let root = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Engine", isDirectory: true)
        bundled = root
        executable = root.appendingPathComponent("gpg")
        #else
        self.home = home
        if let path = ProcessInfo.processInfo.environment["KEYFOLD_TEST_ENGINE"] {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            bundled = root
            executable = root.appendingPathComponent("gpg")
            return
        }
        bundled = nil
        let paths = ["/opt/homebrew/bin/gpg", "/usr/local/bin/gpg", "/usr/local/MacGPG2/bin/gpg2", "/opt/local/bin/gpg"]
        self.executable = paths.first(where: FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
        #endif
    }

    // Check before every invocation. Another process running under the same
    // user ID could still change these files after the checks.
    static func validateDefaultHome(_ account: URL, inherited: String?) throws {
        if let inherited, !inherited.isEmpty {
            throw AppIssue("Keyfold only uses ~/.gnupg. Unset GNUPGHOME before opening the app.")
        }
        let failure = AppIssue("Use a local ~/.gnupg owned by your account. Keep private keys and revocations owner-only. Check for symbolic links, network drives and iCloud storage.")
        func check(_ url: URL, directory: Bool, required: Bool = false, privateOnly: Bool = false) throws -> Bool {
            var info = stat()
            guard lstat(url.path, &info) == 0 else {
                if !required && errno == ENOENT { return false }
                throw failure
            }
            guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG), info.st_uid == geteuid(),
                  info.st_mode & (privateOnly ? 0o077 : 0o022) == 0,
                  let flags = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey]),
                  flags.volumeIsLocal == true, flags.isUbiquitousItem != true else { throw failure }
            return true
        }
        _ = try check(account, directory: true, required: true)
        let base = account.appendingPathComponent(".gnupg", isDirectory: true)
        guard try check(base, directory: true) else { return } // First launch. GPG creates its own home.
        for name in ["private-keys-v1.d", "openpgp-revocs.d", "public-keys.d"] {
            let dir = base.appendingPathComponent(name, isDirectory: true)
            let sensitive = name != "public-keys.d"
            guard try check(dir, directory: true, privateOnly: sensitive) else { continue }
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { throw failure }
            for entry in entries where entry.hasSuffix(".key") || entry.hasSuffix(".rev") || entry.hasPrefix("pubring.db") {
                _ = try check(dir.appendingPathComponent(entry), directory: false, privateOnly: sensitive)
            }
        }
        for name in ["pubring.kbx", "pubring.gpg", "secring.gpg", "trustdb.gpg", "common.conf",
                     "gpg-agent.conf", "keyboxd.conf"] {
            _ = try check(base.appendingPathComponent(name), directory: false, privateOnly: name == "secring.gpg")
        }
    }

    // Do not pass proxy settings, arbitrary program paths, agent overrides,
    // loader variables or unrelated secrets through to GnuPG and its helpers.
    private func childEnvironment() throws -> [String: String] {
        var env = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "en_US.UTF-8"]
        if let home {
            // Disposable homes are available to test executables only.
            env["HOME"] = home.path
            env["GNUPGHOME"] = home.path
        } else {
            var account = passwd(), record: UnsafeMutablePointer<passwd>?
            var buffer = [CChar](repeating: 0, count: 16384)
            let path: String? = buffer.withUnsafeMutableBufferPointer {
                guard getpwuid_r(geteuid(), &account, $0.baseAddress, $0.count, &record) == 0,
                      record != nil, let dir = account.pw_dir else { return nil }
                return String(validatingCString: dir)
            }
            guard let path, path.hasPrefix("/") else { throw AppIssue("Can’t locate your macOS home directory.") }
            try Self.validateDefaultHome(URL(fileURLWithPath: path, isDirectory: true),
                                         inherited: ProcessInfo.processInfo.environment["GNUPGHOME"])
            env["HOME"] = path
        }
        return env
    }

    private func run(_ args: [String], _ input: String = "",
                     timeout: TimeInterval = 30, limit: Int = 8_388_608, recipient: String? = nil) throws -> Reply {
        try run(args, inputBytes: Data(input.utf8), timeout: timeout, limit: limit, recipient: recipient)
    }

    private func run(_ args: [String], inputBytes: Data,
                     timeout: TimeInterval = 30, limit: Int = 8_388_608, recipient: String? = nil) throws -> Reply {
        guard let executable else { throw AppIssue("Install GPG Suite, then reopen Keyfold.") }
        let child = Process()
        child.executableURL = executable
        var options = ["--no-options", "--batch", "--no-tty", "--no-verbose", "--quiet",
                       "--disable-dirmngr", "--no-auto-key-locate", "--no-auto-key-retrieve",
                       "--no-auto-key-import", "--no-auto-check-trustdb", "--no-encrypt-to",
                       "--no-default-recipient", "--no-use-embedded-filename",
                       "--logger-file", "/dev/null", "--status-fd", "2"]
        if let bundled {
            var launcher = "agent-launcher"
            #if !PERSONAL
            if ProcessInfo.processInfo.environment["KEYFOLD_TEST_PINENTRY"] == "fixture" { launcher = "gpg-agent" }
            #endif
            options += ["--no-auto-key-upload", "--no-symkey-cache", "--agent-program", bundled.appendingPathComponent(launcher).path,
                        "--keyboxd-program", bundled.appendingPathComponent("keyboxd").path]
        }
        if let home { options += ["--homedir", home.path] }
        child.environment = try childEnvironment()
        let channel = try recipient.map { _ in try RecipientChannel() }
        if channel != nil { options += ["--recipient-file", "/dev/fd/2"] }
        child.arguments = options + args
        let stdin = Pipe(), stdout = Pipe(), status = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        if let channel { child.standardError = channel.child }
        else { child.standardError = status }
        let writer = stdin.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw AppIssue("Couldn’t initialize the private input channel for GPG.")
        }
        do { try child.run() }
        catch { throw AppIssue("Couldn’t start GnuPG. Restore a complete copy of Keyfold.") }
        let output = Reader(stdout.fileHandleForReading, limit: limit)
        let log = Reader(channel?.parent ?? status.fileHandleForReading, limit: 1_048_576)
        let timer = DispatchWorkItem { [weak child] in
            if let child, child.isRunning { child.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        defer { timer.cancel() }
        if let recipient { try channel?.send(recipient) }
        var writeFailed = false
        if !inputBytes.isEmpty {
            do { try writer.write(contentsOf: inputBytes) }
            catch { writeFailed = true }
        }
        try? writer.close()
        child.waitUntilExit()
        if channel?.succeeded() == false { writeFailed = true }
        let data = try output.value()
        let events = String(decoding: try log.value(), as: UTF8.self).split(separator: "\n")
            .filter { $0.hasPrefix("[GNUPG:] ") }
            .map { $0.dropFirst(9).split(separator: " ").map(String.init) }
        guard child.terminationReason == .exit else {
            throw AppIssue("GPG stopped before it finished. Try again and check for a passphrase prompt.")
        }
        return Reply(success: child.terminationStatus == 0 && !writeFailed, bytes: data, events: events)
    }

    func version() throws -> String {
        let result = try run(["--version"])
        guard result.success, let first = result.text.split(separator: "\n").first,
              let version = first.split(separator: " ").last else {
            throw AppIssue("GnuPG is unavailable. Check your GPG Suite installation.")
        }
        return String(version)
    }

    private static func armor(_ value: String, kind: String) throws -> String {
        guard value.utf8.count <= armorLimit else { throw AppIssue("This PGP block exceeds the 2 MB limit.") }
        if value.contains("-----BEGIN PGP PRIVATE KEY BLOCK") { throw AppIssue(privateWarning) }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let start = "-----BEGIN PGP \(kind)-----\n"
        let end = "\n-----END PGP \(kind)-----"
        guard text.hasPrefix(start), text.hasSuffix(end),
              !text.dropFirst(start.count).contains("-----BEGIN PGP "),
              !text.dropLast(end.count).contains("-----END PGP "),
              !text.utf8.contains(0) else {
            throw AppIssue(kind == "MESSAGE"
                ? "Paste one complete PGP message, including the BEGIN and END lines."
                : "Paste one complete PGP public key, including the BEGIN and END lines.")
        }
        return text + "\n"
    }

    private static func validFingerprint(_ text: String) -> Bool {
        [40, 64].contains(text.utf8.count) && text.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
    }

    // Colon listings escape delimiters and non-printable bytes. Ignore formatting
    // controls so a user ID can't change the on-screen order of other fields.
    private static func userID(_ encoded: String) -> String {
        let value = Array(encoded.prefix(512).utf8)
        var decoded = [UInt8](), i = 0
        while i < value.count {
            if value[i] == 92, i + 3 < value.count, value[i + 1] == 120,
               let byte = UInt8(String(decoding: value[(i+2)...(i+3)], as: UTF8.self), radix: 16) {
                decoded.append(byte)
                i += 4
            } else {
                decoded.append(value[i])
                i += 1
            }
        }
        return String(decoding: decoded, as: UTF8.self)
            .components(separatedBy: .controlCharacters.union(.newlines)).joined()
            .trimmingCharacters(in: .whitespaces)
    }

    private static func parse(_ listing: String, secret: Bool = false) throws -> [KeyInfo] {
        var result: [KeyInfo] = [], pending = false, usable = false, needsLabel = false
        for line in listing.split(separator: "\n") {
            let fields = line.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard fields.count > 9 else { continue }
            switch fields[0] {
            case "sec", "pub":
                if fields[0] == "sec" && !secret { throw AppIssue(privateWarning) }
                guard !pending, fields.count > 11 else { throw AppIssue("GPG couldn’t read this key.") }
                pending = true
                usable = !["r", "e", "d", "i"].contains(fields[1]) &&
                    fields[11].contains("E") && !fields[11].contains("D")
            case "fpr" where pending:
                let fp = fields[9].uppercased()
                guard validFingerprint(fp) else { throw AppIssue("Unsupported key fingerprint.") }
                result.append(KeyInfo(fingerprint: fp, label: "Key " + fp.suffix(16), usable: usable))
                needsLabel = true
                pending = false
            case "uid" where !pending && needsLabel && !["r","i","e"].contains(fields[1]):
                let label = userID(fields[9])
                if !label.isEmpty, !result.isEmpty {
                    result[result.count - 1].label = label
                    needsLabel = false
                }
            case "ssb" where !secret: throw AppIssue(privateWarning)
            default: break
            }
        }
        if pending { throw AppIssue("Missing key fingerprint.") }
        return result
    }

    static func publicIdentity(name: String, email: String) throws -> String {
        let display = name.trimmingCharacters(in: .whitespaces)
        let address = email.trimmingCharacters(in: .whitespaces)
        let separators = CharacterSet(charactersIn: "<>()").union(.newlines).union(.controlCharacters)
        guard !display.isEmpty, display.utf8.count <= 128, !display.hasPrefix("-"),
              !display.contains("@"), display.rangeOfCharacter(from: separators) == nil,
              display.unicodeScalars.contains(where: { !$0.properties.isWhitespace }),
              !display.contains("-----BEGIN PGP") else {
            throw AppIssue("Enter a name or alias without an email address, brackets or a leading dash.")
        }
        if address.isEmpty { return display }
        let parts = address.components(separatedBy: "@")
        guard address.utf8.count <= 254, parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              address.rangeOfCharacter(from: separators.union(.whitespacesAndNewlines)) == nil,
              !address.contains(".."), !parts[0].hasPrefix("."), !parts[0].hasSuffix("."),
              parts[1].split(separator: ".").count >= 2,
              parts[1].components(separatedBy: ".").allSatisfy({ part in
                  !part.isEmpty && !part.hasPrefix("-") && !part.hasSuffix("-") &&
                  part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
              }) else { throw AppIssue("Enter a valid email address or leave it blank.") }
        return display + " <" + address + ">"
    }

    // Pinentry talks directly to the user's GPG agent. No passphrase ever
    // enters the form, command arguments, environment or input pipe.
    func createKey(name: String, email: String, expiration: KeyExpiration, algorithm: KeyAlgorithm) throws -> KeyInfo {
        let userID = try Self.publicIdentity(name: name, email: email)
        if try identities().contains(where: { $0.label == userID }) {
            throw AppIssue("You already have a key with that identity. Choose it in My keys or use a different name or alias.")
        }
        // GPG 2.2 applies Expire-Date to both keys in parameter mode.
        // publicIdentity rejects control characters and multiline values.
        var parameters = algorithm.gpgSpec
        parameters.append("Name-Real: " + name.trimmingCharacters(in: .whitespaces))
        let address = email.trimmingCharacters(in: .whitespaces)
        if !address.isEmpty { parameters.append("Name-Email: " + address) }
        parameters.append("Expire-Date: " + (expiration == .never ? "0" : expiration.rawValue))
        parameters.append("%commit")
        let result = try run(["--pinentry-mode", "ask", "--generate-key"],
                             parameters.joined(separator: "\n") + "\n", timeout: 600)
        if let created = result.events.first(where: { $0.first == "KEY_CREATED" && $0.count >= 3 }) {
            let fp = created[2].uppercased()
            guard Self.validFingerprint(fp) else {
                throw AppIssue("GPG created a key. Refresh My keys to see its fingerprint before trying again.")
            }
            guard let identity = try identities().first(where: { $0.fingerprint == fp }), identity.usable else {
                throw AppIssue("GPG created a key ending in \(fp.suffix(8)), but its encryption key is unavailable. Check it in GPG Keychain.")
            }
            return identity
        }
        if result.has("CANCELED_BY_USER") || result.events.contains(where: {
            ($0.first == "ERROR" || $0.first == "FAILURE") && $0.count > 2 &&
                [99, 198].contains((Int($0[2]) ?? 0) & 0xffff)
        }) { throw AppIssue("Key creation was canceled. You can edit the details and try again.") }
        throw AppIssue("GPG couldn’t create this key. Check for an existing identity and make sure the GPG passphrase prompt is available.")
    }

    func recipients() throws -> [KeyInfo] { try list(secret: false) }
    func ownKeys() throws -> [KeyInfo] { try list(secret: true) }

    // Keep an inbox for each private-key identity, even after an encryption key expires.
    func identities() throws -> [KeyInfo] { try list(secret: true, all: true) }

    private func list(secret: Bool, all: Bool = false) throws -> [KeyInfo] {
        let reply = try run(["--with-colons", "--fingerprint", secret ? "--list-secret-keys" : "--list-keys"])
        guard reply.success else { throw AppIssue("Couldn’t open your GPG keyring. Check GPG Keychain and try again.") }
        return try Self.parse(reply.text, secret: secret).filter { all || $0.usable }
            .sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    func export(fingerprint: String) throws -> String {
        guard Self.validFingerprint(fingerprint) else { throw AppIssue("Choose a full key fingerprint.") }
        let reply = try run(["--armor", "--export-options", "export-minimal", "--export", fingerprint])
        guard reply.success, !reply.bytes.isEmpty else { throw AppIssue("This public key could not be exported.") }
        let key = try Self.armor(reply.text, kind: "PUBLIC KEY BLOCK")
        guard try inspect(publicKey: key).fingerprint == fingerprint else { throw AppIssue("The selected key changed. Choose it again.") }
        return key
    }

    // --show-keys parses standard input without importing. Disable keyring
    // access for that operation on the packaged GPG, even with keyboxd.
    private var noKeyring: [String] { bundled == nil ? [] : ["--no-keyring"] }

    private func withRecipient<T>(_ publicKey: String, requireEncryption: Bool = true,
                                  use: (KeyInfo, String) throws -> T) throws -> T {
        let text = try Self.armor(publicKey, kind: "PUBLIC KEY BLOCK")
        let reply = try run(noKeyring + ["--no-autostart", "--with-colons", "--fingerprint", "--show-keys"], text)
        guard reply.success else { throw AppIssue("GPG couldn’t read this public key. Check that you copied the whole block.") }
        let keys = try Self.parse(reply.text)
        guard keys.count == 1, let key = keys.first else { throw AppIssue("Provide exactly one recipient’s public key.") }
        guard !requireEncryption || key.usable else {
            throw AppIssue("This key can’t encrypt. Ask for a current, unrevoked encryption key.")
        }
        return try use(key, text)
    }

    func inspect(publicKey: String) throws -> KeyInfo {
        try withRecipient(publicKey) { key, _ in key }
    }

    // --local-user takes the primary fingerprint without "!" so GnuPG can
    // select a signing subkey. Check SIG_CREATED against that exact key family.
    private func signingKeys(for primary: String) throws -> Set<String> {
        guard Self.validFingerprint(primary) else { throw AppIssue("Choose a full signing fingerprint.") }
        let result = try run(["--with-colons", "--fingerprint", "--fingerprint", "--list-secret-keys", primary])
        guard result.success, try Self.parse(result.text, secret: true).map(\.fingerprint) == [primary] else {
            throw AppIssue("The selected private key is unavailable. Check My keys before signing.")
        }
        return Set(result.text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count > 9, fields[0] == "fpr" else { return nil }
            let fp = fields[9].uppercased()
            return Self.validFingerprint(fp) ? fp : nil
        })
    }

    func encrypt(message: String, publicKey: String, expectedFingerprint: String? = nil,
                 signingFingerprint: String? = nil) throws -> String {
        guard !message.isEmpty else { throw AppIssue("Write a message first.") }
        guard message.utf8.count <= Self.messageLimit else { throw AppIssue("Messages can be up to 1 MB.") }
        guard !message.contains("-----BEGIN PGP PRIVATE KEY BLOCK") else { throw AppIssue(Self.privateWarning) }
        return try withRecipient(publicKey) { info, key in
            if let expectedFingerprint, info.fingerprint != expectedFingerprint {
                throw AppIssue("The public key doesn’t match this conversation. Confirm the fingerprint before trying again.")
            }
            // Prefer GPG's current key when available. A stale paste must
            // never override a locally known revocation or disabled subkey.
            var material = key
            if let local = try list(secret: false, all: true).first(where: { $0.fingerprint == info.fingerprint }) {
                guard local.usable else {
                    throw AppIssue("GPG lists this key as unavailable for encryption. Check its expiration and revocation status.")
                }
                material = try export(fingerprint: local.fingerprint)
            }
            var args = ["--armor", "--no-emit-version", "--no-comments", "--output", "-"]
            let allowed = try signingFingerprint.map { try signingKeys(for: $0) }
            if let signingFingerprint {
                args += ["--local-user", signingFingerprint, "--sign"]
            } else {
                args += noKeyring + ["--no-autostart"]
            }
            let reply = try run(args + ["--encrypt"], message,
                                timeout: allowed == nil ? 30 : 180, recipient: material)
            if let allowed {
                guard reply.success, reply.count("SIG_CREATED") == 1,
                      let event = reply.events.first(where: { $0.first == "SIG_CREATED" }),
                      event.count >= 7, event[1] == "S", allowed.contains(event[6].uppercased()) else {
                    throw AppIssue("GPG couldn’t sign with this profile. Check the signing key and passphrase, then try again.")
                }
            }
            guard reply.success, reply.has("END_ENCRYPTION") else {
                throw AppIssue("GPG couldn’t encrypt to this key. Check its fingerprint and expiration.")
            }
            return try Self.armor(reply.text, kind: "MESSAGE")
        }
    }

    func decrypt(message: String) throws -> String {
        try openMessage(message: message).text
    }

    // DECRYPTION_KEY reports the receiving subkey and its primary key, never the sender.
    func openMessage(message: String) throws -> (text: String, primary: String?) {
        let result = try readMessage(message: message)
        return (result.text, result.primary)
    }

    func readMessage(message: String, contactKey: String? = nil, expectedSigner: String? = nil)
        throws -> (text: String, primary: String?, signature: MessageSignature) {
        let input = try Self.armor(message, kind: "MESSAGE")
        if let expectedSigner, !Self.validFingerprint(expectedSigner) {
            throw AppIssue("Choose a full signer fingerprint.")
        }

        // Authenticate the encrypted envelope first. --unwrap retains any
        // embedded signature and never puts the plaintext packet on disk.
        let envelope = try run(["--unwrap", "--max-output", String(Self.armorLimit), "--output", "-", "--decrypt"],
                               input, timeout: 180, limit: Self.armorLimit)
        let primary = try authenticatedEnvelope(envelope)
        let args = ["--no-autostart", "--no-armor", "--pinentry-mode", "error",
                    "--max-output", String(Self.messageLimit), "--output", "-", "--decrypt"]
        let packet = try run(args, inputBytes: envelope.bytes, limit: Self.messageLimit)
        guard packet.count("PLAINTEXT") == 1, !packet.has("BEGIN_DECRYPTION"),
              !packet.has("DECRYPTION_INFO"), !packet.has("DECRYPTION_FAILED"), !packet.has("NODATA") else {
            throw AppIssue("This message doesn’t contain one readable piece of text.")
        }
        // Signature verification needs a seekable GPG keyring. Never build a
        // temporary one, import a pasted key or retry with verification off.
        if packet.has("NO_PUBKEY") {
            throw AppIssue("The signer’s public key is missing. Verify its full fingerprint, add it to your local GPG keyring in GPG Keychain, then paste the message again.")
        }
        var expected = expectedSigner
        if expected == nil, let contactKey, packet.has("VALIDSIG") {
            expected = try withRecipient(contactKey, requireEncryption: false) { key, _ in key.fingerprint }
        }
        let signature = Self.signature(packet, expected: expected)
        guard packet.success, signature != .invalid, signature != .unavailable else {
            throw AppIssue("GPG couldn’t verify this signature. Check the sender’s key and ask for a new signed message.")
        }
        return (try plaintext(packet), primary, signature)
    }

    private static func signature(_ packet: Reply, expected: String?) -> MessageSignature {
        if ["BADSIG", "EXPSIG", "EXPKEYSIG", "REVKEYSIG", "KEYREVOKED", "SIGEXPIRED"].contains(where: packet.has) {
            return .invalid
        }
        if packet.has("ERRSIG") || packet.has("NO_PUBKEY") { return .unavailable }
        if !packet.has("NEWSIG"), !packet.has("GOODSIG"), !packet.has("VALIDSIG") { return .unsigned }
        // User IDs, key IDs and unverified issuer fields do not prove identity.
        // VALIDSIG gives the primary fingerprint even for signing subkeys.
        guard packet.success, packet.count("NEWSIG") == 1, packet.count("GOODSIG") == 1,
              packet.count("VALIDSIG") == 1, let event = packet.events.first(where: { $0.first == "VALIDSIG" }),
              event.count >= 11, ["00", "01"].contains(event[9]) else { return .unavailable }
        let signer = event[10].uppercased()
        guard Self.validFingerprint(signer) else { return .unavailable }
        if let expected, expected != signer { return .different(signer) }
        return .valid(signer)
    }

    private func authenticatedEnvelope(_ reply: Reply) throws -> String? {
        let authenticated = reply.has("GOODMDC") || reply.events.contains {
            $0.first == "DECRYPTION_INFO" && $0.count >= 4 && (Int($0[3]) ?? 0) > 0
        }
        guard reply.success, authenticated, reply.count("DECRYPTION_OKAY") == 1, reply.count("END_DECRYPTION") == 1,
              reply.count("PLAINTEXT") == 0, !reply.has("BADMDC"), !reply.has("DECRYPTION_FAILED") else {
            if reply.has("BADMDC") { throw AppIssue("The integrity check failed. Ask the sender for a new copy.") }
            if reply.has("NO_SECKEY") && !reply.has("DECRYPTION_KEY") {
                // A legacy MacGPG agent can report a missing Curve25519
                // secret even when the correct key is present. It may be
                // shared with other apps, so never force it to restart.
                if reply.events.contains(where: { $0.starts(with: ["WARNING", "server_version_mismatch"]) }),
                   reply.events.contains(where: { $0.starts(with: ["ERROR", "pkdecrypt_failed"]) }) {
                    throw AppIssue("An older GPG agent may be blocking decryption. Open Settings to check the shared agent, then retry.")
                }
                throw AppIssue("No matching private key. Import yours in GPG Keychain or ask the sender to use your public key.")
            }
            if reply.has("NODATA") { throw AppIssue("GPG couldn’t read the encrypted message. Check the whole block.") }
            if reply.has("PINENTRY_LAUNCHED") || reply.has("BAD_PASSPHRASE") {
                throw AppIssue("GPG couldn’t unlock the key or decrypt the message. Check the passphrase and try again.")
            }
            throw AppIssue("Decryption failed. Check that the message is complete and under 1 MB after decryption.")
        }
        let event = reply.events.first { $0.first == "DECRYPTION_KEY" && $0.count >= 3 }
        let primary = event?[2].uppercased()
        return primary.flatMap { Self.validFingerprint($0) ? $0 : nil }
    }

    private func plaintext(_ reply: Reply) throws -> String {
        guard let text = String(data: reply.bytes, encoding: .utf8), !text.utf8.contains(0) else {
            throw AppIssue("The decrypted content is a file or non-UTF-8 text. Use GPG Services to open it.")
        }
        return text
    }
}

// Only the explicit, confirmed compatibility action may stop a legacy agent.
// Never infer a pending restart from a version mismatch or failed decryption.
extension GPG {
    private enum AgentRequest: String { case version = "GETINFO version", stop = "KILLAGENT" }

    private func agentRequest(_ request: AgentRequest) -> String? {
        guard let bundled else { return nil }
        let child = Process()
        child.executableURL = bundled.appendingPathComponent("gpg-connect-agent")
        var args = ["--no-autostart", "--no-history", "--quiet"]
        if let home { args += ["--homedir", home.path] }
        guard let environment = try? childEnvironment() else { return nil }
        child.environment = environment
        child.arguments = args + [request.rawValue, "/bye"]
        let output = Pipe()
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.standardOutput = output
        do { try child.run() } catch { return nil }
        let data = Reader(output.fileHandleForReading, limit: 4096)
        let deadline = DispatchWorkItem { [weak child] in if let child, child.isRunning { child.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: deadline)
        child.waitUntilExit()
        deadline.cancel()
        guard child.terminationStatus == 0, let bytes = try? data.value() else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    func activeAgentVersion() -> String? {
        guard let reply = agentRequest(.version),
              let line = reply.split(separator: "\n").first(where: { $0.hasPrefix("D ") }) else { return nil }
        let version = String(line.dropFirst(2))
        guard version.utf8.count <= 24, version.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }) else { return nil }
        return version
    }

    func restartLegacyAgent(confirmedVersion: String) throws -> String {
        guard confirmedVersion.hasPrefix("2.2."), activeAgentVersion() == confirmedVersion else {
            throw AppIssue("The active GPG agent changed. Refresh your keys and check Settings again.")
        }
        _ = agentRequest(.stop)
        for _ in 0..<30 {
            if activeAgentVersion() != confirmedVersion { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        _ = try identities()
        guard let next = activeAgentVersion(), next == (try version()) else {
            throw AppIssue("Another program may be starting an older agent. Finish your work, sign out of macOS, sign back in and unlock Keyfold first.")
        }
        return next
    }
}
