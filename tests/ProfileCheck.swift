import SwiftUI
import CryptoKit
import AppKit

// Same contact, two same-named local keys, a private clipboard and a temporary
// on-disk database. No login Keychain item or personal GPG home is involved.
@main
struct ProfileCheck {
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
        let file = root.appendingPathComponent("profiles.sqlite")
        let key = SymmetricKey(size: .bits256)
        let store = try HistoryStore(file: file, key: key)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let local = GPG(home: root.appendingPathComponent("local"))
        let peer = GPG(home: root.appendingPathComponent("peer"))
        let publicKey = try String(contentsOf: root.appendingPathComponent("peer.asc"), encoding: .utf8)
        let signingID = try String(contentsOf: root.appendingPathComponent("signing.fpr"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let expired = try String(contentsOf: root.appendingPathComponent("expired.asc"), encoding: .utf8)
        let model = Workspace(engine: local, clipboard: board, history: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: HistoryPanel().environmentObject(model))
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func check(_ passed: Bool, _ label: String) throws {
            guard passed else { throw AppIssue(label) }
            print("PASS  \(label)")
        }
        func waitForUI(_ workspace: Workspace) throws {
            let stop = Date().addingTimeInterval(12)
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
                guard Date() < stop else { throw AppIssue("Timed out loading a profile or processing a message") }
            } while workspace.busy || workspace.scanning || workspace.checkingKey
            if let issue = workspace.historyError ?? workspace.keySyncError { throw AppIssue(issue) }
        }
        func field() throws -> ChatTextView {
            guard let text = model.chatReference.editor, text.window === window else {
                throw AppIssue("Missing chat editor after switching profiles")
            }
            return text
        }
        func addContact() throws -> Conversation {
            model.newConversation()
            model.keyText = publicKey
            try waitForUI(model)
            guard model.contacts.count == 1, let contact = model.contacts.first else {
                throw AppIssue(model.keyProblem ?? "The pasted public key must create one contact in this profile")
            }
            try check(contact.isUnverifiedContact && !contact.isVerified && model.review?.id == contact.id,
                      "A new contact is saved unverified and opens fingerprint review for this profile")
            model.review = nil
            return contact
        }
        func rejectReference(_ contact: Conversation, compared: Bool, reference: String, label: String) throws {
            var rejected = false
            do { try model.confirmFingerprint(contact, compared: compared, reference: reference) }
            catch { rejected = true }
            try check(rejected && model.contacts.first?.isVerified == false, label)
        }
        let deferredEditor = "Editor before verification"
        let deferredChat = "Chat before verification ☕"
        let deferred = [deferredEditor, deferredChat]
        let firstExchange = deferred + ["From A", "Reply A"]
        func verifyFirst(_ contact: Conversation, wrongSigner: String) throws {
            board.clearContents()
            guard board.setString("Keep this clipboard", forType: .string) else {
                throw AppIssue("Private clipboard unavailable")
            }
            let before = board.changeCount
            model.draft = deferredEditor
            model.submit()
            try waitForUI(model)
            guard let armor = model.encrypted else { throw AppIssue(model.notice ?? "Deferred encryption failed") }
            try check(try model.review == nil && model.composeThread?.isUnverifiedContact == true &&
                      transcript(contact) == [deferredEditor] && board.changeCount == before &&
                      peer.decrypt(message: armor) == deferredEditor,
                      "Verify later allows standalone encryption and filing without a new prompt or verification")
            model.copyResult()
            try check(board.string(forType: .string) == armor, "Copy Result copies the unverified recipient's ciphertext")
            model.draft = ""
            model.keyText = ""
            model.keyText = publicKey
            try waitForUI(model)
            try check(model.review == nil && model.composeThread?.id == contact.id &&
                      model.composeThread?.isUnverifiedContact == true,
                      "Pasting a deferred key again retains its warning and conversation without another prompt")
            model.viewHistory(contact.id)
            try waitForUI(model)
            try send(deferredChat)
            let saved = try store.messages(in: contact.id)
            try check(try model.review == nil && model.currentThread?.isUnverifiedContact == true &&
                      store.conversations().first(where: { $0.id == contact.id })?.isVerified == false &&
                      saved.map(\.text) == deferred && saved.map(\.id) == model.messages.map(\.id) &&
                      saved.last?.armor == board.string(forType: .string) && field().string.isEmpty,
                      "Enter encrypts, copies and saves to the unverified contact without assigning a check")
            try paste(wrongSigner)
            guard case .failure = model.chatFeedback else { throw AppIssue("Deferred verification accepted the wrong signer") }
            try check(try transcript(contact) == deferred && model.currentThread?.isVerified == false,
                      "Deferring the fingerprint check still rejects a different signer")
            model.reviewFingerprint(contact)
            try check(model.review?.id == contact.id, "Fingerprint review remains available after chatting")
            let fp = contact.fingerprint
            let mismatch = (fp.first == "A" ? "B" : "A") + String(fp.dropFirst())
            try rejectReference(contact, compared: false, reference: "",
                                label: "An empty comparison without manual confirmation is refused")
            try rejectReference(contact, compared: true, reference: String(fp.suffix(8)),
                                label: "A short key ID cannot pass even with manual confirmation")
            try rejectReference(contact, compared: true, reference: mismatch,
                                label: "One wrong digit in a full fingerprint overrides manual confirmation")
            guard let grouped = model.recipient?.grouped else { throw AppIssue("Missing recipient fingerprint") }
            try model.confirmFingerprint(contact, compared: false, reference: grouped.lowercased())
            try check(try model.review == nil && model.currentThread?.isVerified == true &&
                      model.currentThread?.isUnverifiedContact == false && transcript(contact) == deferred,
                      "A full lowercase, spaced fingerprint verifies the contact without losing earlier messages")
            model.setChatDraft("", in: contact.id)
            model.switchTo(.encrypt)
            model.keyText = ""
            model.keyText = publicKey
            try waitForUI(model)
            try check(model.contacts.map(\.id) == [contact.id] && model.contacts.first?.isVerified == true && model.review == nil,
                      "Pasting the verified key again reuses its verification and conversation")
            model.viewHistory(contact.id)
            try waitForUI(model)
        }
        func paste(_ text: String) throws {
            board.clearContents()
            guard board.setString(text, forType: .string) else { throw AppIssue("Private clipboard unavailable") }
            try field().paste(nil)
            try waitForUI(model)
        }
        func send(_ text: String) throws {
            try paste(text)
            try field().insertNewline(nil)
            try waitForUI(model)
            let copied = board.string(forType: .string) ?? ""
            guard try peer.decrypt(message: copied) == text else { throw AppIssue("Contact could not read the copied message") }
        }
        func transcript(_ contact: Conversation) throws -> [String] {
            try store.messages(in: contact.id).map(\.text)
        }

        try waitForUI(model)
        model.selectProfile(signingID)
        model.signOutgoing = true
        try waitForUI(model)
        guard model.profiles.count == 2,
              let first = model.profiles.first(where: { $0.fingerprint == signingID && $0.fingerprint == model.selectedProfile }),
              let second = model.profiles.first(where: { $0.fingerprint != first.fingerprint }) else {
            throw AppIssue("Expected two profiles with one initially selected")
        }
        try check(first.label == second.label && model.conversations.map(\.id) == [first.id],
                  "Two same-named private keys have distinct profiles with only the selected inbox visible")
        let firstKey = try local.export(fingerprint: first.fingerprint)
        let peerID = try local.inspect(publicKey: publicKey).fingerprint
        let replyA = try peer.encrypt(message: "Reply A", publicKey: firstKey, signingFingerprint: peerID)
        let replyB = try peer.encrypt(message: "Reply B", publicKey: local.export(fingerprint: second.fingerprint))
        let otherSigner = try local.encrypt(message: "Signed by another key", publicKey: firstKey, signingFingerprint: signingID)
        let a = try addContact()
        try verifyFirst(a, wrongSigner: otherSigner)
        try send("From A")
        let copied = try peer.readMessage(message: board.string(forType: .string) ?? "", contactKey: firstKey)
        try check(copied.signature == .valid(first.fingerprint) && model.messages.last?.signedBy == first.fingerprint,
                  "Enter signs with the selected profile and copies a verifiable encrypted message")
        try paste(replyA)
        try paste("Draft A")
        try check(try transcript(a) == firstExchange && field().string == "Draft A" &&
                  model.messages.last?.signature == .valid(peerID),
                  "The first profile verifies a signed reply against the pasted contact key")
        for refused in [otherSigner, expired] {
            try paste(refused)
            guard case .failure = model.chatFeedback else { throw AppIssue("Unexpected signature accepted in chat") }
            try check(try transcript(a) == firstExchange && field().string == "Draft A" &&
                      board.string(forType: .string) == refused,
                      "Chat rejects a wrong or expired signature without changing the transcript, draft or clipboard")
        }
        model.switchTo(.decrypt)
        for refused in [otherSigner, expired] {
            model.incoming = refused
            model.submit()
            try waitForUI(model)
            try check(try model.decrypted == nil && model.incomingSaved == nil && model.notice != nil &&
                      transcript(a) == firstExchange,
                      "Standalone decryption withholds wrong or expired signatures from the selected chat")
        }
        model.incoming = replyA
        model.submit()
        try waitForUI(model)
        try check(try model.decrypted == "Reply A" && model.incomingSignature == .valid(peerID) &&
                  model.incomingSaved == a.id && transcript(a) == firstExchange,
                  "Standalone decryption verifies the same reply without saving a duplicate")
        model.selectProfile(second.fingerprint)
        try waitForUI(model)
        try check(model.conversations.map(\.id) == [second.id] && model.messages.isEmpty &&
                  model.recipient == nil && model.keyText.isEmpty && model.filingID == nil,
                  "Switching keys removes the first profile’s contacts, messages and editor target")
        let b = try addContact()
        model.viewHistory(b.id)
        try waitForUI(model)
        try check(try a.fingerprint == b.fingerprint && a.id != b.id && model.messages.isEmpty && field().string.isEmpty,
                  "The same contact starts a separate conversation with an empty draft under the second key")
        try model.confirmFingerprint(b, compared: true, reference: "")
        model.review = nil
        try waitForUI(model)
        try check(model.contacts.first?.isVerified == true,
                  "Manual comparison verifies this profile’s own copy of the contact")
        model.signOutgoing = true
        try paste("Keep this failed draft")
        let beforeFailure = board.changeCount
        try field().insertNewline(nil)
        try waitForUI(model)
        guard case .failure = model.chatFeedback else { throw AppIssue("Signing failure must be reported in chat") }
        try check(try transcript(b).isEmpty && field().string == "Keep this failed draft" &&
                  board.changeCount == beforeFailure && model.messages.isEmpty,
                  "An encryption-only profile cannot sign as another identity or silently send unsigned")
        model.signOutgoing = false
        model.setChatDraft("", in: b.id)
        try waitForUI(model)
        try send("From B")
        let unsigned = try peer.readMessage(message: board.string(forType: .string) ?? "")
        try check(unsigned.signature == .unsigned && model.messages.last?.signedBy == nil,
                  "Disabling signing explicitly allows unsigned output")
        try paste("Draft B")
        try paste(replyA)
        guard case .failure(let reason) = model.chatFeedback, !reason.isEmpty else {
            throw AppIssue("Pasting a reply for the other local key must report a profile mismatch")
        }
        try check(try transcript(b) == ["From B"] && model.messages.map(\.text) == ["From B"] &&
                  field().string == "Draft B" && board.string(forType: .string) == replyA,
                  "An encrypted paste for a different local key preserves the chat, draft and clipboard")
        try paste(replyB)
        try check(try transcript(b) == ["From B", "Reply B"] && transcript(a) == firstExchange,
                  "The second key accepts its own reply without changing the first profile’s history")
        model.viewHistory(a.id)
        try check(model.readingID == b.id && model.messages.map(\.text) == ["From B", "Reply B"],
                  "A stale thread ID cannot open a different profile’s conversation")
        guard let received = model.messages.last else { throw AppIssue("Missing test reply") }
        var refused = false
        do { try store.move(received, from: b.id, to: a.id) }
        catch is AppIssue { refused = true }
        try check(try refused && transcript(a) == firstExchange && transcript(b) == ["From B", "Reply B"],
                  "Storage refuses to move a reply between different profiles")

        model.switchTo(.decrypt)
        model.incoming = replyA
        model.submit()
        try waitForUI(model)
        try check(try model.decrypted == nil && model.incomingSaved == nil && model.notice != nil &&
                  transcript(b) == ["From B", "Reply B"] && transcript(a) == firstExchange,
                  "The Decrypt tab also withholds plaintext and history when a reply belongs to the other key")
        model.selectProfile(first.fingerprint)
        model.viewHistory(a.id)
        try waitForUI(model)
        try check(try model.contacts.map(\.id) == [a.id] && model.messages.map(\.text) == firstExchange &&
                  field().string == "Draft A", "Switching back restores only the first profile’s chat and draft")
        // Make A the most recently used thread, then select B without sending.
        // This distinguishes a remembered choice from sorting by message time.
        try paste(peer.encrypt(message: "Later A", publicKey: local.export(fingerprint: first.fingerprint)))
        model.selectProfile(second.fingerprint)
        model.viewHistory(b.id)
        try waitForUI(model)
        try check(try field().string == "Draft B" && model.messages.map(\.text) == ["From B", "Reply B"],
                  "The second draft is restored independently for the same contact")

        let reopened = Workspace(engine: local, clipboard: board, history: try HistoryStore(file: file, key: key))
        try waitForUI(reopened)
        reopened.viewHistory(b.id)
        try check(reopened.contacts.first?.isVerified == true, "Manual verification survives reopening")
        try check(reopened.selectedProfile == second.fingerprint && reopened.contacts.map(\.id) == [b.id] &&
                  reopened.messages.map(\.text) == ["From B", "Reply B"] && reopened.chatDrafts.isEmpty &&
                  reopened.messages.last?.signature == .unsigned,
                  "Reopening restores unsigned status and the selected key’s conversation without persisting drafts")
        reopened.selectProfile(first.fingerprint)
        reopened.viewHistory(a.id)
        try check(reopened.contacts.map(\.id) == [a.id] && reopened.messages.map(\.text) == firstExchange + ["Later A"],
                  "The other profile remains independently readable after reopening")
        try check(reopened.messages.first?.signedBy == first.fingerprint && reopened.messages[deferred.count + 1].signature == .valid(peerID),
                  "Signing identity and verified signature survive encrypted storage and reopening")
        guard let verified = reopened.contacts.first, verified.isVerified else {
            throw AppIssue("The matching reference fingerprint must stay verified after reopening")
        }
        reopened.signOutgoing = true
        reopened.continueThread(verified, mode: .encrypt)
        try waitForUI(reopened)
        reopened.draft = "Editor A"
        reopened.submit()
        try waitForUI(reopened)
        let standalone = try peer.readMessage(message: reopened.encrypted ?? "", contactKey: firstKey)
        try check(try standalone.signature == .valid(first.fingerprint) && standalone.text == "Editor A" &&
                  store.messages(in: a.id).last?.signedBy == first.fingerprint,
                  "Standalone encryption signs and archives using the selected profile")
        try reopened.forgetVerification(verified)
        try check(try reopened.contacts.first?.isUnverifiedContact == true && transcript(a) == firstExchange + ["Later A", "Editor A"],
                  "Forgetting a saved verification preserves that contact’s messages")
        reopened.selectProfile(second.fingerprint)
        try check(try reopened.contacts.first?.isVerified == true &&
                  store.conversations().first(where: { $0.id == a.id })?.isVerified == false,
                  "Forgetting verification persists for one profile only")
        let bytes = try Data(contentsOf: file)
        try check(![first.fingerprint, second.fingerprint, a.fingerprint, deferredEditor, deferredChat, "Later A", "From B"].contains {
            bytes.range(of: Data($0.utf8)) != nil
        }, "Profile fingerprints and message text are absent from the raw database")
    }
}
