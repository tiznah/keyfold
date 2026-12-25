import AppKit
import CryptoKit

// Exercise the standalone editor and history actions without window clicks.
@main
struct WorkflowCheck {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let db = root.appendingPathComponent("app.sqlite")
        let key = SymmetricKey(size: .bits256)
        let history = try HistoryStore(file: db, key: key)
        let engine = GPG(home: root.appendingPathComponent("recipient"))
        let model = Workspace(engine: engine, clipboard: board, history: history)
        func finish(_ model: Workspace) throws {
            let stop = Date().addingTimeInterval(30)
            while model.scanning || model.busy || model.checkingKey {
                guard Date() < stop else { throw AppIssue("Timeout waiting for model") }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }
        func check(_ test: Bool, _ info: String) {
            guard test else { print("FAIL  " + info, model.notice ?? model.keyProblem ?? ""); exit(1) }
            print("PASS  " + info)
        }
        func put(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
        }
        try finish(model)
        guard let inbox = model.profile else { throw AppIssue("Inbox missing") }
        let publicKey = try String(contentsOf: root.appendingPathComponent("public.asc"), encoding: .utf8)
        let input = "  Workflow test\n🌒\n"
        put(publicKey)
        model.paste(\.keyText)
        try finish(model)
        check(model.recipient?.fingerprint == inbox.fingerprint && model.review == nil, "Paste recognizes this profile’s public key")
        model.draft = input
        model.submit()
        try finish(model)
        model.copyResult()
        check(board.string(forType: .string)?.hasPrefix("-----BEGIN PGP MESSAGE-----") == true, "Encrypt action copies armor")
        model.switchTo(.decrypt)
        model.paste(\.incoming)
        model.submit()
        try finish(model)
        model.copyResult()
        check(model.decrypted == input && board.string(forType: .string) == input && model.incomingSignature == .unsigned,
              "Decrypt restores exact text and shows unsigned status")
        model.clear()
        check(!model.locked && model.empty && board.string(forType: .string) == nil, "Clear leaves history unlocked and clears the app copy")
        model.viewHistory(inbox.id)
        check(model.messages.map(\.outgoing) == [true,false] && model.messages.map(\.text) == [input,input], "Reopening inbox after Clear restores both saved messages")
        let second = try HistoryStore(file: db, key: key)
        check(try second.messages(in: inbox.id).map(\.text) == [input,input], "Fresh connection restores the conversation")
        let destination = Conversation(fingerprint: String(repeating: "A31C0FE02B", count: 4), label: "June", isOwn: false,
                                       publicKey: nil, profile: inbox.fingerprint)
        try history.save(destination)
        model.refreshKeys()
        try finish(model)
        model.move(model.messages[1], to: destination.id)
        check(model.currentThread?.id == destination.id && model.messages.count == 1 && !model.messages[0].outgoing,
              "Moving an incoming message updates both conversations")
        model.viewHistory(inbox.id)
        model.requestRemoval(inbox, clearOnly: true)
        guard let request = model.pendingRemoval else { throw AppIssue("Missing clear-history prompt") }
        model.confirmRemoval(request)
        check(model.currentThread?.id == inbox.id && model.messages.isEmpty, "Clearing an inbox retains its key profile")

        let contactStore = try HistoryStore(file: nil, key: SymmetricKey(size: .bits256))
        let other = Workspace(engine: GPG(home: root.appendingPathComponent("contacts")), clipboard: board, history: contactStore)
        try finish(other)
        put(publicKey)
        other.paste(\.keyText)
        try finish(other)
        guard let recipient = other.review else { throw AppIssue("Missing fingerprint review") }
        other.draft = input
        do {
            try other.confirmFingerprint(recipient, compared: false, reference: recipient.shortID)
            throw AppIssue("Accepted a short key ID")
        } catch where !other.contacts[0].isVerified {}
        check(!other.contacts[0].isVerified, "A short key ID cannot mark a key verified")
        try other.confirmFingerprint(recipient, compared: false, reference: recipient.formattedFingerprint.lowercased())
        other.submit()
        try finish(other)
        guard let armor = other.encrypted else { throw AppIssue("Missing ciphertext") }
        check(try engine.decrypt(message: armor) == input && other.outgoingSaved == recipient.id,
              "A full matching fingerprint enables verified contact encryption and filing")
        other.viewHistory(recipient.id)
        other.switchTo(.encrypt)
        try finish(other)
        check(other.recipient?.fingerprint == inbox.fingerprint, "Saved contact returns to the Encrypt editor")
    }
}
