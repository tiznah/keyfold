import SwiftUI
import CryptoKit
import AppKit

// Drive the same native editor as a live conversation, with a private pasteboard,
// isolated GPG participants, and an in-memory history database.
@main
struct ChatCheck {
    @MainActor static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    @MainActor static func run() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let local = GPG(home: root.appendingPathComponent("local"))
        let peer = GPG(home: root.appendingPathComponent("first"))
        let store = try HistoryStore(file: nil, key: SymmetricKey(size: .bits256))

        func publicKey(_ person: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent(person + ".asc"), encoding: .utf8)
        }
        func makeContact(_ person: String) throws -> Conversation {
            let armor = try publicKey(person)
            let key = try local.inspect(publicKey: armor)
            let item = Conversation(fingerprint: key.fingerprint, label: key.label, isOwn: false, publicKey: armor)
            try store.save(item)
            return item
        }
        let first = try makeContact("first")
        let second = try makeContact("second")
        let model = Workspace(engine: local, clipboard: board, history: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 952, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: HistoryPanel().environmentObject(model))
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func settle(_ time: Double = 0.13) {
            RunLoop.main.run(until: Date().addingTimeInterval(time))
        }
        func waitForUI() throws {
            settle()
            let stop = Date().addingTimeInterval(12)
            while model.busy || model.scanning {
                guard Date() < stop else { throw AppIssue("Timed out waiting for the chat operation") }
                settle(0.03)
            }
            settle()
        }
        func editor(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.accessibilityLabel() == "Chat message" { return text }
            for child in view.subviews {
                if let text = editor(child) { return text }
            }
            return nil
        }
        func field() throws -> NSTextView {
            guard let input = editor(host) else { throw AppIssue("Chat message editor missing from the conversation") }
            return input
        }
        func paste(_ value: String) throws {
            board.clearContents()
            guard board.setString(value, forType: .string) else { throw AppIssue("Could not seed the test pasteboard") }
            try field().paste(nil)
            try waitForUI()
        }
        func check(_ passed: Bool, _ label: String) throws {
            guard passed else { throw AppIssue(label) }
            print("PASS  \(label)")
        }

        try waitForUI()
        try model.confirmFingerprint(model.contacts.first(where: { $0.id == first.id })!, compared: true, reference: "")
        model.viewHistory(first.id)
        try waitForUI()
        let outgoing = "Café at six?\n東京 ☕"
        try field().insertText(outgoing, replacementRange: NSRange(location: 0, length: 0))
        settle()
        try field().insertNewline(nil)
        try waitForUI()
        let sent = board.string(forType: .string) ?? ""
        try check(sent.hasPrefix("-----BEGIN PGP MESSAGE-----") && !sent.contains(outgoing),
                  "Return copies PGP armor to the test pasteboard")
        try check(try peer.decrypt(message: sent) == outgoing, "The selected contact can decrypt the copied message")
        let saved = try store.messages(in: first.id)
        try check(try field().string.isEmpty && saved.count == 1 && saved[0].outgoing &&
                  saved[0].text == outgoing && saved[0].armor == sent && model.messages.map(\.id) == saved.map(\.id),
                  "The chat shows one saved outgoing message and clears the editor")

        let draft = "Still drafting"
        try paste("Still draft")
        let text = try field()
        text.insertText("ing", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        settle()
        try check(try field().string == draft && model.messages.count == 1, "Plain text paste stays editable without submitting")
        let replyText = "Absolutely.\nSee you there!"
        let reply = try peer.encrypt(message: replyText, publicKey: publicKey("local"))
        try paste(reply)
        let pair = try store.messages(in: first.id)
        try check(pair.count == 2 && !pair[1].outgoing && pair[1].text == replyText &&
                  model.currentThread?.id == first.id && model.messages.map(\.id) == pair.map(\.id),
                  "A complete pasted PGP block decrypts into the open contact’s conversation without Return")
        try check(try field().string == draft && board.string(forType: .string) == reply,
                  "Incoming decryption preserves the unfinished draft and clipboard")
        try paste(reply.replacingOccurrences(of: "\n", with: "\r\n"))
        try check(try store.messages(in: first.id).map(\.id) == pair.map(\.id) &&
                  model.messages.map(\.id) == pair.map(\.id),
                  "Pasting the same incoming block with Windows line endings does not duplicate it")

        // This armor is well formed but only the contact has the matching secret key.
        try paste(sent)
        guard case .failure(let reason) = model.chatFeedback, !reason.isEmpty else {
            throw AppIssue("An unreadable message must produce an error in the chat")
        }
        let afterFailure = try store.messages(in: first.id)
        try check(try field().string == draft && board.string(forType: .string) == sent &&
                  model.messages.map(\.id) == pair.map(\.id) && afterFailure.map(\.id) == pair.map(\.id),
                  "Failed decryption leaves the draft, pasteboard and history intact")

        model.viewHistory(second.id)
        try waitForUI()
        try check(try field().string.isEmpty && model.messages.isEmpty, "Another contact opens with its own empty draft")
        try paste("A different draft")
        model.viewHistory(first.id)
        try waitForUI()
        try check(try field().string == draft && model.messages.map(\.id) == pair.map(\.id),
                  "Returning to the first contact restores only its own draft and messages")
        model.viewHistory(second.id)
        try waitForUI()
        let otherRows = try store.messages(in: second.id)
        try check(try field().string == "A different draft" && otherRows.isEmpty,
                  "The second contact’s draft survives the switch and remains unsent")
    }
}
