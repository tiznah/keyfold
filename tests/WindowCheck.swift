import SwiftUI
import CryptoKit
import AppKit

// Interact with a private app window, throwaway GPG home and private pasteboard.
@main
struct WindowCheck {
    @MainActor static func main() throws {
        setbuf(stdout, nil)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let dbFile = root.appendingPathComponent("History.sqlite")
        let testKey = SymmetricKey(size: .bits256)
        let store = try HistoryStore(file: dbFile, key: testKey)
        let model = Workspace(engine: GPG(home: root.appendingPathComponent("recipient")), clipboard: board, history: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 754), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: MainView().environmentObject(model))
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func settle(_ time: Double = 0.22) {
            RunLoop.main.run(until: Date().addingTimeInterval(time))
        }
        func click(_ x: CGFloat, _ y: CGFloat, in owner: NSWindow? = nil) throws {
            let window = owner ?? window
            let pos = NSPoint(x: x, y: window.contentView!.bounds.height - y)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: pos, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            let down = event(.leftMouseDown), up = event(.leftMouseUp)
            NSApp.postEvent(up, atStart: true)
            window.sendEvent(down)
            if let next = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                window.sendEvent(next)
            }
            settle()
        }
        func firstEditor(_ node: NSView, _ name: String) -> NSTextView? {
            if let field = node as? NSTextView, field.accessibilityLabel() == name { return field }
            for child in node.subviews {
                if let match = firstEditor(child, name) { return match }
            }
            return nil
        }
        func assertPass(_ passed: Bool, _ text: String) {
            guard passed else {
                print("FAIL  \(text) — \(model.notice ?? model.keyProblem ?? "No error displayed")")
                exit(1)
            }
            print("PASS  \(text)")
        }
        func waitUntil(_ done: () -> Bool) {
            let stop = Date().addingTimeInterval(6)
            while !done() && Date() < stop { settle(0.05) }
            settle(0.1)
        }

        let key = try String(contentsOf: root.appendingPathComponent("public.asc"), encoding: .utf8)
        let message = "Hello, Robin!\n☕ at six?\n"
        board.setString(key, forType: .string)
        settle(0.45)
        waitUntil { !model.scanning }
        assertPass(model.conversations.count == 1 && model.conversations.first?.isOwn == true, "A private key automatically creates an inbox")
        let original = model.conversations[0]
        try click(797, 122)
        waitUntil { !model.checkingKey }
        assertPass(model.recipient != nil, "Paste reads and validates a public key")
        let editor = firstEditor(host, "Write your message here…")
        editor?.insertText(message, replacementRange: NSRange(location: 0, length: 0))
        settle()
        assertPass(model.draft == message && model.ready, "The native text editor updates the message")
        try click(632, 710)
        waitUntil { !model.busy }
        assertPass(model.result?.hasPrefix("-----BEGIN PGP MESSAGE-----") == true, "Encrypt button returns an armored message")
        try click(1217, 124)
        assertPass(board.string(forType: .string) == model.result, "Copy puts the result onto the test pasteboard")
        try click(38, 227)
        assertPass(!model.encrypting, "Decrypt opens from the navigation rail")
        try click(800, 166)
        assertPass(model.ready, "Paste fills the ciphertext editor")
        try click(632, 710)
        waitUntil { !model.busy }
        assertPass(model.result == message, "Decrypt button restores the original text")
        try click(1217, 124)
        assertPass(board.string(forType: .string) == message, "Copy works with decrypted text")
        try click(1210, 54)
        assertPass(!model.locked && model.empty && model.encrypted == nil && model.decrypted == nil && board.string(forType: .string) == nil,
                   "Clear inputs clears both tabs and the last in-app copy")
        try click(178, 182)
        assertPass(model.browsing && model.currentThread?.id == original.id && model.messages.count == 2 &&
                   model.messages.map(\.outgoing) == [true, false] && model.messages.allSatisfy { $0.text == message },
                   "The sidebar reopens both saved messages after clearing inputs")
        let reopened = try HistoryStore(file: dbFile, key: testKey)
        assertPass(try reopened.messages(in: original.id).map(\.text) == [message, message], "An independent database connection reads the saved thread")
        model.refreshKeys()
        waitUntil { !model.scanning }
        assertPass(model.conversations.count == 1, "Repeated key scans and duplicate key pastes reuse the same thread")
        let reply = model.messages[1]
        let second = Conversation(fingerprint: String(repeating:"ABCDEF0123", count:4), label:"Another contact", isOwn:false, publicKey:nil)
        try store.save(second)
        model.refreshKeys()
        waitUntil { !model.scanning }
        model.move(reply, to: second.id)
        assertPass(model.currentThread?.id == second.id && model.messages.map(\.id) == [reply.id] &&
                   model.conversations.first(where: { $0.id == original.id })?.count == 1, "Moving a reply updates both conversations")
        model.viewHistory(original.id)
        model.requestRemoval(original, clearOnly: true)
        guard let request = model.pendingRemoval else { throw AppIssue("Missing clear-history prompt") }
        model.confirmRemoval(request)
        assertPass(model.currentThread?.id == original.id && model.messages.isEmpty && model.currentThread?.count == 0,
                   "Clearing an inbox keeps the private key conversation")
        model.newConversation()
        settle()
        let before = NSApp.windows
        try click(190, 718)
        settle(0.35)
        guard let picker = NSApp.windows.first(where: { !before.contains($0) && $0.isVisible && $0.frame.width > 300 }) else {
            throw AppIssue("Profile picker did not open")
        }
        picker.alphaValue = 0
        let location = NSPoint(x: 72, y: 40)
        func menuEvent(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: picker.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        NSApp.postEvent(menuEvent(.leftMouseUp), atStart: true)
        picker.sendEvent(menuEvent(.leftMouseDown))
        if let next = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            picker.sendEvent(next)
        }
        settle()
        assertPass(model.panel == .identity, "My keys opens from the profile picker")
        model.panel = nil
        settle(0.4)
        // Start with only a public contact, then add a second identity externally.
        let contactHome = root.appendingPathComponent("contacts")
        let secondFile = root.appendingPathComponent("other.sqlite")
        let secondStore = try HistoryStore(file: secondFile, key: testKey)
        let local = Workspace(engine: GPG(home: contactHome), clipboard: board, history: secondStore)
        waitUntil { !local.scanning }
        let recipientHost = NSHostingView(rootView: MainView().environmentObject(local))
        recipientHost.sizingOptions = []
        window.contentView = recipientHost
        settle()
        local.keyText = key
        waitUntil { !local.checkingKey }
        assertPass(local.contacts.count == 1 && local.conversations.count == 1, "Pasting a public key starts a contact thread before the first message")
        let contact = local.contacts[0]
        assertPass(local.review?.id == contact.id && !contact.isVerified, "A newly added contact offers fingerprint review")
        waitUntil { window.attachedSheet != nil }
        settle(0.45)
        guard let sheet = window.attachedSheet, let review = sheet.contentView,
              let reference = firstEditor(review, "Fingerprint from contact") else {
            throw AppIssue("Opening a contact should automatically show the verification sheet")
        }
        sheet.alphaValue = 0
        func confirmKey() {
            let location = NSPoint(x: review.bounds.width - 66, y: 39)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            NSApp.postEvent(event(.leftMouseUp), atStart: true)
            sheet.sendEvent(event(.leftMouseDown))
            if let next = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) { sheet.sendEvent(next) }
            settle(0.45)
        }
        reference.insertText(contact.shortID, replacementRange: NSRange(location: 0, length: 0))
        settle()
        confirmKey()
        assertPass(local.review != nil && !local.contacts[0].isVerified, "Review refuses a short key ID")
        let full = try local.engine.inspect(publicKey: key).grouped.lowercased()
        reference.insertText(full, replacementRange: NSRange(location: 0, length: reference.string.utf16.count))
        settle()
        confirmKey()
        assertPass(local.review == nil && local.contacts[0].isVerified && window.attachedSheet == nil,
                   "A matching full fingerprint verifies the contact through the native sheet")
        assertPass(local.contacts[0].verificationHelp.contains("fingerprint") && local.contacts[0].verificationHelp.contains("signatures"),
                   "Hover text distinguishes a fingerprint check from message signatures")
        local.draft = "Message to contact"
        local.submit()
        waitUntil { !local.busy }
        assertPass(local.outgoingSaved == contact.id, "Outgoing text is saved even without a private key for the recipient")

        let generator = Process()
        generator.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        generator.arguments = ["gpg", "--no-options", "--homedir", contactHome.path, "--batch", "--quiet",
                               "--disable-dirmngr", "--pinentry-mode", "loopback", "--passphrase", "",
                               "--quick-gen-key", "New Test Identity <new@example.invalid>", "default", "default", "1d"]
        if let engine = ProcessInfo.processInfo.environment["KEYFOLD_TEST_ENGINE"] {
            generator.executableURL = URL(fileURLWithPath: engine + "/gpg")
            generator.arguments = ["--agent-program", engine + "/agent-launcher", "--keyboxd-program", engine + "/keyboxd"] + Array((generator.arguments ?? []).dropFirst())
        }
        generator.environment = ProcessInfo.processInfo.environment.merging(["GNUPGHOME": contactHome.path]) { _, new in new }
        try generator.run()
        generator.waitUntilExit()
        guard generator.terminationStatus == 0 else { throw AppIssue("Failed to create disposable second identity") }
        local.refreshKeys()
        waitUntil { !local.scanning }
        assertPass(local.conversations.count == 2 && local.conversations.filter(\.isOwn).count == 1,
                   "A new GPG private key adds a separate conversation without disturbing the contact")
        let identity = local.conversations.first(where: \.isOwn)!
        let publicPart = try local.engine.export(fingerprint: identity.fingerprint)
        let answer = try local.engine.encrypt(message: "Reply from contact", publicKey: publicPart)
        local.continueThread(contact, mode: .decrypt)
        local.incoming = answer
        local.submit()
        waitUntil { !local.busy }
        let pair = try secondStore.messages(in: contact.id)
        assertPass(pair.map(\.text) == ["Message to contact", "Reply from contact"],
                   "Decrypt here places a reply with the selected contact")
        local.clear()
        local.switchTo(.decrypt)
        local.incoming = try local.engine.encrypt(message: "Automatic filing", publicKey: publicPart)
        local.submit()
        waitUntil { !local.busy }
        assertPass(local.incomingSaved == identity.id && local.conversations.count == 2,
                   "With no contact selected the message uses the matching private key inbox")
        local.clear()
        local.viewHistory(contact.id)
        local.switchTo(.encrypt)
        waitUntil { !local.checkingKey }
        assertPass(local.recipient?.fingerprint == contact.fingerprint, "Opening a saved conversation restores its public key for replies")

        // Start a chat from the compose icon without resetting the standalone editor.
        let fresh = Workspace(engine: GPG(home: contactHome), clipboard: board)
        fresh.history = try HistoryStore(file: nil, key: SymmetricKey(size: .bits256))
        fresh.viewHistory()
        fresh.draft = "Keep this draft"
        let freshHost = NSHostingView(rootView: MainView().environmentObject(fresh))
        freshHost.sizingOptions = []
        window.contentView = freshHost
        settle(0.5)
        try click(393, 56)
        waitUntil { window.attachedSheet != nil }
        settle(0.35)
        guard let form = window.attachedSheet, let surface = form.contentView,
              let field = firstEditor(surface, "New contact public key") else {
            throw AppIssue("New conversation did not present the key field")
        }
        form.alphaValue = 0
        assertPass(fresh.panel == .newChat && fresh.messages.isEmpty, "Compose opens New conversation")
        board.clearContents()
        board.setString("-----BEGIN PGP PRIVATE KEY BLOCK-----", forType: .string)
        try click(436, 86, in: form)
        assertPass(field.string.isEmpty && fresh.conversations.isEmpty, "Private key blocks stay out of the form")
        board.clearContents()
        board.setString(key, forType: .string)
        try click(436, 86, in: form)
        assertPass(field.string == key, "Public key paste populates the form")
        try click(245, surface.bounds.height - 48, in: form)
        waitUntil { fresh.review != nil && window.attachedSheet != nil }
        assertPass(fresh.review?.id == fresh.currentThread?.id && fresh.currentThread?.publicKey == key &&
                   fresh.currentThread?.isVerified == false && fresh.draft == "Keep this draft" &&
                   fresh.panel == nil && window.attachedSheet !== form && window.attachedSheet != nil,
                   "Open chat selects the new contact and requests fingerprint review without losing a draft")
        func capture(_ name: String) throws {
            guard CommandLine.arguments.count > 2 else { return }
            let file = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name + ".png")
            let bounds = freshHost.bounds
            guard let rep = freshHost.bitmapImageRepForCachingDisplay(in: bounds) else {
                throw AppIssue("Could not capture synthetic window")
            }
            freshHost.cacheDisplay(in: bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: file)
        }
        guard let initialReview = window.attachedSheet, let content = initialReview.contentView else {
            throw AppIssue("Missing initial review")
        }
        initialReview.alphaValue = 0
        settle(0.4)
        try click(81, content.bounds.height - 40, in: initialReview)
        waitUntil { window.attachedSheet == nil }
        guard let target = fresh.currentThread, let chatField = fresh.chatReference.editor else {
            throw AppIssue("No chat after Verify later")
        }
        assertPass(fresh.review == nil && window.attachedSheet == nil && target.isUnverifiedContact &&
                   target.verification == nil, "Verify later closes the sheet and keeps the key unverified")
        let sample = "Can we compare fingerprints on a call?"
        chatField.insertText(sample, replacementRange: NSRange(location: 0, length: 0))
        settle()
        chatField.insertNewline(nil)
        waitUntil { !fresh.busy }
        let sent = board.string(forType: .string) ?? ""
        assertPass(try sent.hasPrefix("-----BEGIN PGP MESSAGE-----") && model.engine.decrypt(message: sent) == sample &&
                   fresh.currentThread?.isUnverifiedContact == true && fresh.messages.count == 1 &&
                   fresh.review == nil && window.attachedSheet == nil,
                   "Enter copies a decryptable message without marking the contact verified or reopening review")
        try capture("unverified")
        try click(1100, 55)
        waitUntil { window.attachedSheet != nil }
        guard let later = window.attachedSheet, let body = later.contentView,
              let input = firstEditor(body, "Fingerprint from contact") else {
            throw AppIssue("Unverified key warning did not open review")
        }
        later.alphaValue = 0
        input.insertText(full, replacementRange: NSRange(location: 0, length: 0))
        settle(0.45)
        try click(body.bounds.width - 66, body.bounds.height - 39, in: later)
        waitUntil { window.attachedSheet == nil }
        assertPass(fresh.currentThread?.isVerified == true && fresh.currentThread?.isUnverifiedContact == false &&
                   fresh.messages.first?.text == sample && fresh.currentThread?.id == target.id,
                   "Clicking the warning and confirming a full fingerprint updates the badge in the same chat")
        try capture("verified")
        try fresh.forgetVerification(target)
        assertPass(fresh.currentThread?.isUnverifiedContact == true && fresh.messages.count == 1,
                   "Removing verification restores the warning without losing the conversation")
        fresh.continueThread(fresh.currentThread!, mode: .encrypt)
        waitUntil { !fresh.busy && !fresh.checkingKey }
        assertPass(fresh.composeThread?.isUnverifiedContact == true && fresh.review == nil,
                   "Reusing the same key in Encrypt shows the warning without a new modal")
        try capture("unverified-encrypt")
    }
}
