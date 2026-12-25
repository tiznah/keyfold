import Foundation

private func check(_ label: String, _ condition: Bool) throws {
    guard condition else { throw AppIssue(label) }
    print("PASS  \(label)")
}

private func reject(_ label: String, _ operation: () throws -> KeyInfo) throws {
    do { _ = try operation() }
    catch is AppIssue {
        print("PASS  \(label)")
        return
    }
    throw AppIssue(label)
}

@main
struct KeyCreationCheck {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func run() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let local = GPG(home: root.appendingPathComponent("local"))
        let peer = GPG(home: root.appendingPathComponent("peer"))
        let file = { (name: String) in root.appendingPathComponent(name) }
        let manager = FileManager.default
        let prompt = file("asked")
        let message = "  Hello, Zoë! ☕\n東京 — Привет\n"

        if CommandLine.arguments[2] == "create" {
            func generate(_ name: String, _ email: String) throws -> KeyInfo {
                try local.createKey(name: name, email: email, expiration: .oneYear, algorithm: .curve25519)
            }
            let name = "Zoë Test", email = "zoe@example.invalid"
            try reject("A blank name is refused") { try generate("   ", email) }
            try reject("An invalid email is refused") { try generate(name, "missing-at-sign") }
            try reject("A multiline user ID is refused") { try generate("Zoë\nTest", email) }
            try reject("An embedded email cannot add a second identity") { try generate("Zoë <other@example.invalid>", email) }
            try check("Invalid fields never prompt or create keys", try !manager.fileExists(atPath: prompt.path) && local.identities().isEmpty)

            let cancel = file("cancel")
            try Data().write(to: cancel)
            try reject("Cancelling the GPG prompt stops creation") { try generate(name, email) }
            try check("Cancelled creation reached pinentry and left no identity",
                      try manager.fileExists(atPath: prompt.path) && local.identities().isEmpty)
            try manager.removeItem(at: cancel)
            try manager.removeItem(at: prompt)

            let curve = try generate(name, email)
            try check("Curve25519 generation asks GPG for protection and preserves the Unicode user ID",
                      manager.fileExists(atPath: prompt.path) && curve.label == "\(name) <\(email)>" && curve.usable)
            try reject("A duplicate user ID does not silently generate a second key") { try generate(name, email) }
            try check("The original identity is unchanged after duplicate creation",
                      try local.identities().map(\.fingerprint) == [curve.fingerprint])

            try manager.removeItem(at: prompt)
            let rsa = try local.createKey(name: "Test Alias", email: "", expiration: .never, algorithm: .rsa3072)
            try check("RSA generation prompts and permits an alias without an email",
                      manager.fileExists(atPath: prompt.path) && rsa.label == "Test Alias" && rsa.usable)
            try check("Both new keys are available for encryption",
                      try Set(local.ownKeys().map(\.fingerprint)) == [curve.fingerprint, rsa.fingerprint])

            for (tag, key) in [("curve", curve), ("rsa", rsa)] {
                let armor = try local.export(fingerprint: key.fingerprint)
                try check("A peer can import the public half of the \(tag) key",
                          try armor.hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----") &&
                          !armor.contains("PRIVATE KEY") && peer.inspect(publicKey: armor).fingerprint == key.fingerprint)
                let ciphertext = try peer.encrypt(message: message, publicKey: armor, expectedFingerprint: key.fingerprint)
                try ciphertext.write(to: file(tag + ".asc"), atomically: false, encoding: .utf8)
                try key.fingerprint.write(to: file(tag + ".fpr"), atomically: false, encoding: .utf8)
            }
        } else {
            // Each private key is opened in a fresh process with a cold agent.
            let tag = CommandLine.arguments[2]
            try manager.removeItem(at: prompt)
            let armor = try String(contentsOf: file(tag + ".asc"), encoding: .utf8)
            let fingerprint = try String(contentsOf: file(tag + ".fpr"), encoding: .utf8)
            let reply = try local.openMessage(message: armor)
            try check("The \(tag) key requires pinentry after restarting the test agent",
                      manager.fileExists(atPath: prompt.path))
            try check("The \(tag) key decrypts the peer’s exact UTF-8 bytes under its own fingerprint",
                      reply.primary == fingerprint && reply.text.utf8.elementsEqual(message.utf8))
        }
    }
}
