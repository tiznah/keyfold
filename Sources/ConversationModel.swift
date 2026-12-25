import SwiftUI

extension Workspace {
    var currentThread: Conversation? { conversations.first { $0.id == readingID } }
    var composeThread: Conversation? {
        guard let recipient else { return nil }
        return conversations.first { $0.fingerprint == recipient.fingerprint }
    }
    var resultThread: UUID? { encrypting ? outgoingSaved : incomingSaved }
    var highlightedID: UUID? {
        if browsing { return readingID }
        return resultThread ?? (encrypting ? composeThread?.id : filingID)
    }
    var contacts: [Conversation] { conversations.filter { !$0.isOwn && !$0.fingerprint.isEmpty } }

    func beginHistory() {
        guard !locked, !openingHistory else { return }
        // Retry using the existing unlocked store. Never replace a protected
        // session with an unprotected history after an I/O error.
        guard let history else { lock(); return }
        do {
            try loadProfiles(history, restore: false)
            historyError = nil
            refreshKeys()
        } catch { historyError = error.localizedDescription }
    }

    func refreshKeys() {
        guard !locked, history != nil, !generatingKey, !switchingAgent, !scanning else { return }
        scanning = true
        keySyncError = nil
        let gpg = engine, token = session
        Task {
            defer { if token == session { scanning = false } }
            do {
                if version.isEmpty || version == "Unavailable" {
                    let reported = try? await Task.detached { try gpg.version() }.value
                    guard token == session, !locked else { return }
                    version = reported ?? "Unavailable"
                }
                let (keys, version) = try await Task.detached { (try gpg.identities(), gpg.activeAgentVersion()) }.value
                guard token == session, !locked, let history else { return }
                agentVersion = version
                let initial = profiles.isEmpty
                installedProfiles = Set(keys.map(\.fingerprint))
                try history.synchronize(keys)
                try loadProfiles(history, restore: initial)
                if let filingID, !contacts.contains(where: { $0.id == filingID }) { self.filingID = nil }
                if let recipient, composeThread == nil { acceptRecipient(recipient, armor: keyText) }
            } catch { if token == session { keySyncError = error.localizedDescription } }
        }
    }

    @discardableResult
    func remember(_ key: KeyInfo, armor: String) -> (id: UUID, created: Bool)? {
        guard let history else { return nil }
        do {
            let existing = allThreads.first { $0.owner == selectedProfile && $0.fingerprint == key.fingerprint }
            var entry = existing ??
                Conversation(fingerprint: key.fingerprint, label: key.label, isOwn: false, publicKey: nil, profile: selectedProfile)
            if entry.publicKey != armor || entry.isHiddenInbox {
                entry.inboxHidden = nil
                entry.publicKey = armor
                try history.save(entry)
                allThreads = try history.conversations()
            }
            return (entry.id, existing == nil)
        } catch { historyError = error.localizedDescription; return nil }
    }

    func archive(_ item: SavedMessage, primary: String?, target: UUID?) throws -> UUID {
        guard let history else { throw AppIssue("History unavailable. This message wasn’t saved.") }
        let id: UUID
        if let target {
            guard conversations.contains(where: { $0.id == target }) else { throw AppIssue("Choose a chat in this profile.") }
            id = target
        }
        else if item.outgoing {
            guard let recipient, let existing = remember(recipient, armor: keyText) else {
                throw AppIssue("Couldn’t save the selected recipient.")
            }
            id = existing.id
        } else {
            let fp = primary ?? ""
            if let found = allThreads.first(where: { $0.owner == selectedProfile && $0.fingerprint == fp }) {
                id = found.id
            } else {
                let name = fp.isEmpty ? "Unassigned" : "My key · " + fp.suffix(8)
                let entry = Conversation(fingerprint: fp, label: name, isOwn: !fp.isEmpty, publicKey: nil, profile: selectedProfile)
                try history.save(entry)
                id = entry.id
            }
        }
        // Reopening the same incoming ciphertext should not create a second copy.
        let previous = try history.messages(in: id, limit: 1).last
        let savedID: UUID
        if !item.outgoing, let previous, !previous.outgoing,
           previous.armor.trimmingCharacters(in: .whitespacesAndNewlines) == item.armor.trimmingCharacters(in: .whitespacesAndNewlines) {
            savedID = previous.id
        } else {
            try history.append(item, to: id)
            savedID = item.id
        }
        allThreads = try history.conversations()
        let location = SavedLocation(thread: id, message: savedID)
        if item.outgoing { archivedOutgoing = location } else { archivedIncoming = location }
        return id
    }

    func viewHistory(_ id: UUID? = nil) {
        guard !busy else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        if let id, !conversations.contains(where: { $0.id == id }) { return }
        let target = id ?? conversations.first(where: { $0.id == highlightedID })?.id ?? conversations.first?.id
        if browsing, target == readingID { chatReference.editor?.focusEditor() }
        chatFeedback = nil
        readingID = target
        browsing = true
        messages = []
        readEarlier()
    }

    func readEarlier() {
        guard let history, let readingID, currentThread != nil else { return }
        do {
            let page = try history.messages(in: readingID, limit: 40, offset: messages.count)
            messages.insert(contentsOf: page, at: 0)
        } catch { historyError = error.localizedDescription }
    }

    func leaveHistory() {
        chatFeedback = nil
        browsing = false
        readingID = nil
        messages = []
    }

    // Browsing never changes an unfinished draft's recipient. Retain unfinished
    // text only in memory when explicitly starting a new conversation.
    func newConversation() {
        guard !busy else { return }
        leaveHistory()
        if !draft.isEmpty, encrypted == nil { unsent[composeThread?.id] = draft }
        resetEditors()
        mode = .encrypt
        if let text = unsent.removeValue(forKey: nil) { draft = text }
    }

    func continueThread(_ item: Conversation, mode next: Mode) {
        guard !busy, conversations.contains(where: { $0.id == item.id }) else { return }
        leaveHistory()
        if next == .decrypt {
            filingID = item.isOwn || item.fingerprint.isEmpty ? nil : item.id
            if decrypted != nil { incoming = ""; invalidate(.decrypt) }
            mode = .decrypt
            notice = nil
            copied = false
            return
        }
        if composeThread?.id != item.id {
            if !draft.isEmpty && encrypted == nil { unsent[composeThread?.id] = draft }
            draft = unsent.removeValue(forKey: item.id) ?? ""
            if let key = item.publicKey {
                keyText = key
            } else {
                keyText = ""
                let token = session, gpg = engine, op = UUID()
                active = op
                Task {
                    let key = try? await Task.detached { try gpg.export(fingerprint: item.fingerprint) }.value
                    guard token == session, !locked, active == op else { return }
                    active = nil
                    if let key { keyText = key }
                    else { notice = "Key unavailable. Paste this contact’s public key again." }
                }
            }
        } else if encrypted != nil {
            draft = ""
        }
        filingID = item.isOwn ? nil : item.id
        mode = .encrypt
        copied = false
        notice = nil
    }

    func rename(_ thread: Conversation, to name: String) {
        guard let history, conversations.contains(where: { $0.id == thread.id }) else { return }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do {
            var updated = thread
            updated.label = String(value.prefix(120))
            try history.save(updated)
            allThreads = try history.conversations()
        } catch { historyError = error.localizedDescription }
    }

    func move(_ message: SavedMessage, to destination: UUID) {
        guard !busy, let history, let readingID, currentThread != nil, conversations.contains(where: { $0.id == destination }) else { return }
        do {
            try history.move(message, from: readingID, to: destination)
            if incomingSaved == readingID, archivedIncoming?.message == message.id {
                archivedIncoming?.thread = destination
                filingID = contacts.first(where: { $0.id == destination })?.id
            }
            allThreads = try history.conversations()
            viewHistory(destination)
        } catch { historyError = error.localizedDescription }
    }
}
