import Foundation

struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func check(_ label: String, _ condition: Bool) throws {
    guard condition else { throw TestFailure(label) }
    print("PASS  \(label)")
}

func reject<T>(_ label: String, _ operation: () throws -> T) throws {
    do { _ = try operation() }
    catch {
        print("PASS  \(label)")
        return
    }
    throw TestFailure(label)
}

func runTests() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let fingerprint = CommandLine.arguments[2]
    let sender = GPG(home: root.appendingPathComponent("sender"))
    let recipient = GPG(home: root.appendingPathComponent("recipient"))
    let contacts = GPG(home: root.appendingPathComponent("contacts"))
    func read(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
    }
    let key = try read("public.asc")
    let text = try read("message.txt")
    let incoming = try read("from-cli.asc")

    try check("The pasted key matches GnuPG's fingerprint",
              try sender.inspect(publicKey: key).fingerprint == fingerprint)
    try check("The key picker lists a public contact",
              try contacts.recipients().map(\.fingerprint) == [fingerprint])
    try check("My keys includes a key pair and excludes public-only contacts",
              try recipient.ownKeys().map(\.fingerprint) == [fingerprint] && contacts.ownKeys().isEmpty)
    let exported = try recipient.export(fingerprint: fingerprint)
    try check("Public export can be pasted back into the app",
              try exported.hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----") &&
                  sender.inspect(publicKey: exported).fingerprint == fingerprint)

    let encrypted = try sender.encrypt(message: text, publicKey: key)
    try check("The app creates an armored PGP message", encrypted.hasPrefix("-----BEGIN PGP MESSAGE-----"))
    try encrypted.write(to: root.appendingPathComponent("from-app.asc"), atomically: false, encoding: .utf8)
    try check("The app decrypts GnuPG's output byte for byte",
              try recipient.decrypt(message: incoming).utf8.elementsEqual(text.utf8))
    try check("GPG identifies the primary key that opened the message",
              try recipient.openMessage(message: incoming).primary == fingerprint)
    try check("The sender's keyring stays empty after encrypting to a pasted key",
              try sender.recipients().isEmpty)
    try reject("A sender without the matching private key cannot decrypt") {
        try sender.decrypt(message: encrypted)
    }
    try reject("Malformed public key armor cannot encrypt") {
        try sender.encrypt(message: text, publicKey: """
        -----BEGIN PGP PUBLIC KEY BLOCK-----

        invalid
        -----END PGP PUBLIC KEY BLOCK-----
        """)
    }
    try reject("A public key is not an encrypted message") {
        try recipient.decrypt(message: key)
    }
    try reject("A truncated message does not return partial plaintext") {
        try recipient.decrypt(message: String(incoming.prefix(incoming.count / 2)))
    }
    // Keep the complete armor and change one character inside the data.
    var lines = incoming.components(separatedBy: "\n")
    guard let row = lines.lastIndex(where: { !$0.hasPrefix("-") && $0.count >= 12 }) else {
        throw TestFailure("Missing armored data in GnuPG fixture")
    }
    let index = lines[row].index(lines[row].endIndex, offsetBy: -10)
    let replacement = lines[row][index] == "A" ? "B" : "A"
    lines[row].replaceSubrange(index...index, with: replacement)
    try reject("Damaged ciphertext with complete armor does not return plaintext") {
        try recipient.decrypt(message: lines.joined(separator: "\n"))
    }

    try reject("A combined paste with two keys is refused") {
        try sender.inspect(publicKey: key + key)
    }
    try reject("A private key block is refused before GPG runs") {
        try sender.inspect(publicKey: "-----BEGIN PGP PRIVATE KEY BLOCK-----\n")
    }
    try reject("Two pasted messages cannot be confused for one") {
        try recipient.decrypt(message: incoming + incoming)
    }
    try reject("Oversized messages are refused") {
        try sender.encrypt(message: String(repeating: "a", count: GPG.messageLimit + 1), publicKey: key)
    }

    // Use non-repetitive content to exercise both directions of the process pipes.
    let large = (0..<6000).map { _ in UUID().uuidString }.joined(separator: "\n")
    let armored = try sender.encrypt(message: large, publicKey: exported)
    try check("A large message survives encryption and decryption",
              try recipient.decrypt(message: armored).utf8.elementsEqual(large.utf8))
}

do { try runTests() }
catch {
    FileHandle.standardError.write(Data("FAIL  \(error)\n".utf8))
    exit(1)
}
