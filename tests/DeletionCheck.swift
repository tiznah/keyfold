import AppKit
import CryptoKit

// Exercise the shared confirmation action against temporary encrypted storage.
// Keep identities synthetic so synchronization never reads a personal keyring.
@main
struct DeletionCheck {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let file = root.appendingPathComponent("history.sqlite")
        let key = SymmetricKey(size: .bits256)
        let first = KeyInfo(fingerprint: String(repeating: "A", count: 40), label: "One", usable: true)
        let second = KeyInfo(fingerprint: String(repeating: "B", count: 40), label: "Two", usable: true)
        let store = try HistoryStore(file: file, key: key)
        try store.synchronize([first, second])
        try store.prefer(first.fingerprint)
        func workspace(_ db: HistoryStore) throws -> Workspace {
            let model = Workspace(engine: GPG(home: root), clipboard: board)
            model.history = db
            model.installedProfiles = [first.fingerprint, second.fingerprint]
            try model.loadProfiles(db, restore: true)
            return model
        }
        func check(_ result: Bool, _ label: String) {
            guard result else { print("FAIL  " + label); exit(1) }
            print("PASS  " + label)
        }
        func addContact(_ digit: String, _ owner: KeyInfo, _ text: String) throws -> UUID {
            let item = Conversation(fingerprint: String(repeating: digit, count: 40), label: "Robin",
                                    isOwn: false, publicKey: nil, profile: owner.fingerprint)
            try store.save(item)
            try store.setVerification(for: item, date: Date())
            try store.append(SavedMessage(outgoing: false, text: text, armor: "Test block " + text), to: item.id)
            return item.id
        }
        func request(_ model: Workspace, _ id: UUID, clearOnly: Bool = false) throws -> ConversationRemoval {
            guard let row = model.conversations.first(where: { $0.id == id }) else { throw AppIssue("Missing row") }
            model.requestRemoval(row, clearOnly: clearOnly)
            guard let action = model.pendingRemoval, action.thread.id == id else {
                throw AppIssue("Confirmation did not target the chosen conversation")
            }
            return action
        }

        let target = try addContact("C", first, "Remove me")
        let counterpart = try addContact("C", second, "Other profile")
        let active = try addContact("D", first, "Keep me")
        let sidebar = try addContact("E", first, "Sidebar")
        let model = try workspace(store)
        guard let own = model.profile else { throw AppIssue("Missing key profile") }
        model.viewHistory(own.id)
        model.chatRecipients[own.id] = target
        model.setChatDraft("Addressed to Robin", in: own.id)
        model.viewHistory(target)
        model.setChatDraft("Target draft", in: target)
        model.viewHistory(active)
        model.setChatDraft("Keep draft", in: active)
        let cancelled = try request(model, target)
        model.pendingRemoval = nil
        model.confirmRemoval(cancelled)
        check(try store.messages(in: target).count == 1 && model.chatDrafts[target] == "Target draft",
              "A cancelled confirmation cannot be replayed to erase a draft or message")
        model.confirmRemoval(try request(model, target))
        check(try !store.conversations().contains { $0.id == target } && store.messages(in: target).isEmpty &&
              model.chatDrafts[target] == nil, "Deleting a background chat removes only its row, draft and saved messages")
        check(model.readingID == active && model.messages.map(\.text) == ["Keep me"] &&
              model.chatDrafts[active] == "Keep draft", "The open chat with the same display name stays selected and intact")
        check(model.chatDrafts[own.id] == "Addressed to Robin" && model.chatDestination(for: own) == nil,
              "An inbox draft addressed to a deleted contact does not silently switch recipients")
        check(try store.conversations().contains { $0.id == counterpart && $0.isVerified } &&
              store.messages(in: counterpart).map(\.text) == ["Other profile"],
              "The same fingerprint in a different profile retains verification and history")

        model.newConversation()
        model.draft = "Unrelated editor"
        let outdated = try request(model, sidebar)
        let writer = try HistoryStore(file: file, key: key)
        try writer.append(SavedMessage(outgoing: false, text: "Just arrived", armor: "New block"), to: sidebar)
        model.confirmRemoval(outdated)
        check(try model.historyError != nil && store.messages(in: sidebar).map(\.text) == ["Sidebar", "Just arrived"],
              "A new message arriving in another window invalidates the old confirmation")
        try model.loadProfiles(store, restore: true)
        model.historyError = nil
        model.confirmRemoval(try request(model, sidebar))
        check(try !model.browsing && model.draft == "Unrelated editor" && store.messages(in: sidebar).isEmpty,
              "Deleting from the sidebar preserves the unrelated standalone editor")
        let stale = try request(model, active)
        try store.prefer(second.fingerprint)
        try model.loadProfiles(store, restore: true)
        model.confirmRemoval(stale)
        check(try model.selectedProfile == second.fingerprint && store.messages(in: active).count == 1,
              "A confirmation from the previous profile cannot delete a conversation")
        model.pendingRemoval = nil
        let beforeLock = try request(model, counterpart)
        model.lock()
        model.confirmRemoval(beforeLock)
        check(try model.pendingRemoval == nil && store.messages(in: counterpart).count == 1,
              "Lock invalidates the confirmation and preserves the selected profile’s records")

        try store.prefer(first.fingerprint)
        let live = try workspace(store)
        guard let inbox = live.profile else { throw AppIssue("Missing key profile") }
        live.viewHistory(active)
        live.confirmRemoval(try request(live, active))
        check(live.currentThread?.id == inbox.id && live.messages.isEmpty && live.contacts.isEmpty,
              "Deleting the active contact selects the remaining inbox without stale messages")
        let item = SavedMessage(outgoing: false, text: "Incoming", armor: "Test block")
        _ = try live.archive(item, primary: first.fingerprint, target: nil)
        live.viewHistory(inbox.id)
        live.confirmRemoval(try request(live, inbox.id, clearOnly: true))
        check(try live.currentThread?.id == inbox.id && live.messages.isEmpty && store.messages(in: inbox.id).isEmpty,
              "Clear history keeps the empty inbox visible")
        _ = try live.archive(SavedMessage(outgoing: false, text: "Delete", armor: "Test 2"), primary: first.fingerprint, target: nil)
        live.viewHistory(inbox.id)
        live.confirmRemoval(try request(live, inbox.id))
        check(try live.conversations.isEmpty && live.currentThread == nil && live.messages.isEmpty &&
              live.profile?.id == inbox.id && store.messages(in: inbox.id).isEmpty,
              "Deleting the last inbox removes its history and row while retaining the profile")

        let reopened = try HistoryStore(file: file, key: key)
        try reopened.synchronize([first, second])
        let restored = try workspace(reopened)
        check(restored.profiles.count == 2 && restored.profile?.id == inbox.id && restored.conversations.isEmpty &&
              restored.countChats(for: first.fingerprint) == 0, "Key synchronization and relaunch do not recreate the deleted inbox")
        restored.reopenInbox()
        check(restored.currentThread?.id == inbox.id && restored.messages.isEmpty,
              "Reopening explicitly brings back an empty inbox")
        restored.confirmRemoval(try request(restored, inbox.id))
        let destination = try restored.archive(item, primary: first.fingerprint, target: nil)
        check(try destination == inbox.id && restored.conversations.map(\.id) == [inbox.id] &&
              reopened.messages(in: inbox.id).map(\.id) == [item.id],
              "A new incoming message restores the correct inbox without recovering deleted messages")
    }
}
