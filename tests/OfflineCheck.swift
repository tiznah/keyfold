import AppKit
import Darwin

@main
enum OfflineCheck {
    @MainActor static func main() throws {
        guard OfflinePolicy.install() else { fail("Offline policy did not install") }
        setbuf(stdout, nil)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let engine = URL(fileURLWithPath: CommandLine.arguments[2])
        let home = root.appendingPathComponent("local").path
        guard ProcessInfo.processInfo.environment["GNUPGHOME"] == home else { fail("Wrong test home") }
        try run(root.appendingPathComponent("probe"), [])
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.contentView = NSTextField(labelWithString: "Temporary offline window")
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        guard window.isVisible else { fail("AppKit window failed") }
        window.orderOut(nil)
        print("PASS  Offline policy permits a local AppKit window")
        let options = ["--homedir", home, "--no-options", "--quiet", "--no-tty", "--batch",
                       "--disable-dirmngr", "--no-auto-key-retrieve", "--no-auto-key-locate",
                       "--no-auto-key-upload", "--agent-program", engine.appendingPathComponent("agent-launcher").path,
                       "--keyboxd-program", engine.appendingPathComponent("keyboxd").path]
        try run(engine.appendingPathComponent("gpg"), options + [
            "--pinentry-mode", "loopback", "--passphrase", "", "--quick-gen-key",
            "Offline fixture <offline@example.invalid>", "ed25519", "sign", "1d"
        ])
        let receiver = GPG(home: URL(fileURLWithPath: home, isDirectory: true))
        guard let fp = try receiver.identities().first?.fingerprint else { fail("Missing test key") }
        try run(engine.appendingPathComponent("gpg"), options + [
            "--pinentry-mode", "loopback", "--passphrase", "", "--quick-add-key", fp, "cv25519", "encr", "1d"
        ])
        let publicKey = try receiver.export(fingerprint: fp)
        print("PASS  Bundled GnuPG creates and reads a disposable local identity through the agent")

        // The sender has an empty keyring, so the public key has to reach GPG
        // through the app's anonymous Unix socket.
        let sender = GPG(home: root.appendingPathComponent("sender", isDirectory: true))
        let body = "Local-only fixture 🌿\n"
        let ciphertext = try sender.encrypt(message: body, publicKey: publicKey, expectedFingerprint: fp)
        let opened = try receiver.openMessage(message: ciphertext)
        guard opened.text == body, opened.primary == fp, try sender.recipients().isEmpty else {
            fail("Incorrect message, recipient or changed sender keyring")
        }
        print("PASS  GPG.swift encrypts through an anonymous Unix socket and decrypts with the local agent")

        let signed = try receiver.encrypt(message: body, publicKey: publicKey,
                                          expectedFingerprint: fp, signingFingerprint: fp)
        let checked = try receiver.readMessage(message: signed, contactKey: publicKey, expectedSigner: fp)
        guard checked.text == body, checked.primary == fp, checked.signature == .valid(fp) else {
            fail("Signed message failed verification")
        }
        print("PASS  GPG.swift signs and verifies an offline message")
    }

    static func fail(_ message: String) -> Never {
        print("FAIL  " + message)
        exit(1)
    }

    static func run(_ url: URL, _ arguments: [String]) throws {
        let child = Process()
        child.executableURL = url
        child.arguments = arguments
        child.standardInput = FileHandle.nullDevice
        try child.run()
        child.waitUntilExit()
        guard child.terminationStatus == 0 else { fail(url.lastPathComponent + " failed") }
    }
}
