import AppKit
import CryptoKit

// Exercise message removal with synthetic profiles and a disposable, encrypted database.
@main
struct MessageDeletionCheck {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = root.appendingPathComponent("history.sqlite")
        let key = SymmetricKey(size: .bits256)
        let store = try HistoryStore(file: file, key: key)
        let first = KeyInfo(fingerprint: String(repeating: "A", count: 40), label: "First", usable: true)
        let second = KeyInfo(fingerprint: String(repeating: "B", count: 40), label: "Second", usable: true)
        try store.synchronize([first, second])
        try store.prefer(first.fingerprint)
        func contact(_ owner: KeyInfo) throws -> Conversation {
            let row = Conversation(fingerprint: String(repeating: "C", count: 40), label: "Robin",
                                   isOwn: false, publicKey: "Fixture public key", profile: owner.fingerprint)
            try store.save(row)
            try store.setVerification(for: row, date: Date())
            return row
        }
        let chat = try contact(first), other = try contact(second)
        let time = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func twin() -> SavedMessage {
            SavedMessage(outgoing: false, text: "Same reply", armor: "Same block", date: time)
        }
        let keep = twin(), remove = twin(), elsewhere = twin()
        let sent = SavedMessage(outgoing: true, text: "Thanks", armor: "Sent block", date: time.addingTimeInterval(1))
        for message in [keep, remove, sent] { try store.append(message, to: chat.id) }
        try store.append(elsewhere, to: other.id)
        let model = Workspace(engine: GPG(home: root), clipboard: board)
        model.history = store
        model.installedProfiles = [first.fingerprint, second.fingerprint]
        try model.loadProfiles(store, restore: true)
        guard let inbox = model.profile else { throw AppIssue("Missing profile") }
        model.viewHistory(chat.id)
        model.setChatDraft("Unfinished reply", in: chat.id)

        func check(_ result: Bool, _ label: String) {
            guard result else { print("FAIL  " + label); exit(1) }
            print("PASS  " + label)
        }
        func request(_ message: SavedMessage) throws -> ConversationRemoval {
            guard let row = model.currentThread else { throw AppIssue("Missing conversation") }
            model.requestRemoval(message, in: row)
            guard let action = model.pendingRemoval, action.thread.id == row.id, action.message?.id == message.id else {
                throw AppIssue("Confirmation did not target the requested message")
            }
            return action
        }
        func rejects(_ message: SavedMessage, from thread: Conversation) -> Bool {
            do { _ = try store.eraseMessage(message, from: thread); return false }
            catch { return true }
        }

        let cancelled = try request(keep)
        model.pendingRemoval = nil
        let chosen = try request(remove)
        model.confirmRemoval(cancelled)
        check(try model.pendingRemoval?.id == chosen.id && store.messages(in: chat.id).count == 3,
              "Replaying a cancelled request cannot delete or replace the next selection")
        model.confirmRemoval(chosen)
        check(try model.messages.map(\.id) == [keep.id, sent.id] && model.currentThread?.count == 2 &&
              store.messages(in: chat.id).map(\.id) == [keep.id, sent.id],
              "Only the selected incoming message disappears when text, armor and time match")
        guard let current = model.currentThread else { throw AppIssue("Missing active conversation") }
        var wrongOwner = current
        wrongOwner.profile = second.fingerprint
        check(try rejects(keep, from: wrongOwner) && rejects(elsewhere, from: current) && rejects(remove, from: current) &&
              store.messages(in: chat.id).map(\.id) == [keep.id, sent.id],
              "Storage rejects a different owner, a foreign message and an already deleted ID")
        let changed = SavedMessage(id: keep.id, outgoing: false, text: "Different reply", armor: keep.armor, date: time)
        check(try rejects(changed, from: current) && store.messages(in: chat.id).first?.text == keep.text,
              "A confirmation with the right ID but changed message contents is rejected")

        let stale = try request(sent)
        model.selectProfile(second.fingerprint)
        model.viewHistory(other.id)
        model.confirmRemoval(stale)
        check(try model.messages.map(\.id) == [elsewhere.id] && store.messages(in: chat.id).count == 2,
              "A prior profile’s confirmation cannot delete messages from either profile")
        model.selectProfile(first.fingerprint)
        model.viewHistory(chat.id)
        let beforeArrival = try request(sent)
        let writer = try HistoryStore(file: file, key: key)
        let arrival = SavedMessage(outgoing: false, text: "New reply", armor: "New block", date: time.addingTimeInterval(2))
        try writer.append(arrival, to: chat.id)
        model.confirmRemoval(beforeArrival)
        check(try store.messages(in: chat.id).map(\.id) == [keep.id, sent.id, arrival.id],
              "An arrival in a second window invalidates the pending deletion")
        try writer.move(arrival, from: chat.id, to: inbox.id)
        try model.loadProfiles(store, restore: false)
        model.viewHistory(chat.id)
        guard let source = model.currentThread else { throw AppIssue("Missing source after move") }
        check(try rejects(arrival, from: source) && store.messages(in: inbox.id).map(\.id) == [arrival.id],
              "A moved reply cannot be deleted through its old conversation")
        model.confirmRemoval(try request(sent))
        check(model.messages.map(\.id) == [keep.id] && model.currentThread?.count == 1 && model.currentThread?.updated == keep.date,
              "Deleting the latest outgoing message restores the prior message’s date and count")
        model.confirmRemoval(try request(keep))
        check(model.currentThread?.id == chat.id && model.messages.isEmpty && model.currentThread?.count == 0 &&
              model.currentThread?.isVerified == true && model.currentThread?.publicKey == chat.publicKey &&
              model.chatDrafts[chat.id] == "Unfinished reply" && model.profile?.id == inbox.id,
              "Deleting the last message keeps the verified contact, selected profile and draft")

        // Reprocessing a reply reuses the saved row, even though the new result has a fresh UUID.
        let reply = twin()
        let outgoing = SavedMessage(outgoing: true, text: "New draft", armor: "New ciphertext")
        model.incoming = reply.armor
        model.decrypted = reply.text
        _ = try model.archive(reply, primary: first.fingerprint, target: chat.id)
        _ = try model.archive(twin(), primary: first.fingerprint, target: chat.id)
        model.draft = outgoing.text
        model.encrypted = outgoing.armor
        _ = try model.archive(outgoing, primary: nil, target: chat.id)
        model.viewHistory(chat.id)
        model.confirmRemoval(try request(reply))
        check(model.incoming.isEmpty && model.decrypted == nil && model.incomingSaved == nil &&
              model.encrypted == outgoing.armor && model.messages.map(\.id) == [outgoing.id],
              "Deleting a reprocessed reply clears only its matching decryption result")
        model.confirmRemoval(try request(outgoing))
        check(model.draft.isEmpty && model.encrypted == nil && model.outgoingSaved == nil &&
              model.chatDrafts[chat.id] == "Unfinished reply",
              "Removing an archived outgoing result clears its editor and preserves the chat draft")

        // Delete inside the newest page, then load earlier messages using the new offset.
        var expected = [arrival]
        for index in 0..<42 {
            let message = SavedMessage(outgoing: false, text: "Reply \(index)", armor: "Block \(index)")
            try store.append(message, to: inbox.id)
            expected.append(message)
        }
        try model.loadProfiles(store, restore: false)
        model.viewHistory(inbox.id)
        let middle = expected.remove(at: 16)
        model.confirmRemoval(try request(middle))
        model.readEarlier()
        check(model.messages.map(\.id) == expected.map(\.id) && model.currentThread?.count == expected.count,
              "Loading earlier messages after deletion leaves no gaps or duplicates")
        let beforeLock = try request(arrival)
        model.lock()
        model.confirmRemoval(beforeLock)
        let reopened = try HistoryStore(file: file, key: key)
        let rows = try reopened.conversations()
        check(try model.pendingRemoval == nil && reopened.messages(in: inbox.id).map(\.id) == expected.map(\.id) &&
              rows.contains { $0.id == inbox.id && $0.count == expected.count },
              "Lock cancels pending deletion and reopening restores the correct message IDs and count")
        check(try rows.contains { $0.id == chat.id && $0.isVerified && $0.count == 0 } && reopened.messages(in: chat.id).isEmpty &&
              rows.contains { $0.id == other.id && $0.isVerified && $0.count == 1 } &&
              reopened.messages(in: other.id).map(\.id) == [elsewhere.id],
              "The empty chat and the same contact’s independent history in another profile survive reopening")
    }
}
