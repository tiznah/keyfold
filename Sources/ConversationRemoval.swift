import SwiftUI

// Bind both menus to the row actually invoked, independent of the active editor.
struct ConversationRemoval: Identifiable {
    enum Target {
        case conversation, history, message(SavedMessage)
    }
    let id = UUID()
    let thread: Conversation
    let target: Target
    var message: SavedMessage? {
        if case .message(let message) = target { return message }
        return nil
    }
    var clearOnly: Bool {
        if case .history = target { return true }
        return false
    }
    var title: String {
        switch target {
        case .conversation: return "Delete conversation"
        case .history: return "Clear history"
        case .message: return "Delete message"
        }
    }
}

extension Workspace {
    private var canRequestRemoval: Bool {
        !locked && !busy && !checkingKey && !openingHistory && history != nil &&
        pendingRemoval == nil && panel == nil && review == nil
    }

    func requestRemoval(_ message: SavedMessage, in thread: Conversation) {
        guard canRequestRemoval, browsing, let current = currentThread,
              current.id == thread.id, current.owner == thread.owner,
              messages.contains(message) else { return }
        pendingRemoval = ConversationRemoval(thread: current, target: .message(message))
    }

    func requestRemoval(_ item: Conversation, clearOnly: Bool = false) {
        guard canRequestRemoval,
              let thread = conversations.first(where: { $0.id == item.id }),
              thread.owner == item.owner, thread.fingerprint == item.fingerprint,
              thread.isOwn == item.isOwn, !clearOnly || thread.isOwn else { return }
        pendingRemoval = ConversationRemoval(thread: thread, target: clearOnly ? .history : .conversation)
    }

    func confirmRemoval(_ request: ConversationRemoval) {
        guard let pending = pendingRemoval, pending.id == request.id else { return }
        pendingRemoval = nil
        let item = pending.thread
        guard !locked, !busy, !checkingKey, !openingHistory, let history,
              item.owner == selectedProfile,
              let index = conversations.firstIndex(where: { $0.id == item.id }) else { return }
        do {
            if let message = pending.message {
                guard browsing, readingID == item.id, let row = messages.firstIndex(of: message),
                      let position = allThreads.firstIndex(where: { $0.id == item.id }) else { return }
                let updated = try history.eraseMessage(message, from: item)
                messages.remove(at: row)
                allThreads[position] = updated
                if item.updated != updated.updated { allThreads.sort { $0.updated > $1.updated } }
                if archivedOutgoing?.message == message.id { draft = ""; invalidate(.encrypt) }
                if archivedIncoming?.message == message.id { incoming = ""; invalidate(.decrypt) }
                if messages.isEmpty && updated.count > 0 { readEarlier() }
                chatFeedback = nil
                return
            }
            try history.erase(item, clearOnly: pending.clearOnly)
            unsent[item.id] = nil
            chatDrafts[item.id] = nil
            chatRecipients[item.id] = nil
            // If a different draft targeted this key, retain its selection ID.
            // Resolving a missing contact then requires choosing a recipient
            // instead of silently falling back to encryption to oneself.
            if filingID == item.id { filingID = nil }
            if composeThread?.id == item.id || outgoingSaved == item.id {
                let otherFiling = filingID
                keyText = ""
                draft = ""
                filingID = otherFiling
                invalidate(.encrypt)
            }
            if incomingSaved == item.id { incoming = ""; invalidate(.decrypt) }
            allThreads = try history.conversations()
            if readingID == item.id {
                leaveHistory()
                let remaining = conversations
                let next = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
                viewHistory(pending.clearOnly ? item.id : next)
            }
        } catch { historyError = error.localizedDescription }
    }

    func reopenInbox() {
        guard !locked, !busy, let history, var inbox = profile, inbox.isHiddenInbox else { return }
        do {
            inbox.inboxHidden = nil
            try history.save(inbox)
            allThreads = try history.conversations()
            viewHistory(inbox.id)
        } catch { historyError = error.localizedDescription }
    }
}

struct ConversationRemovalActions: View {
    @EnvironmentObject private var model: Workspace
    let thread: Conversation

    var body: some View {
        if thread.isOwn {
            Button(role: .destructive) {
                model.requestRemoval(thread, clearOnly: true)
            } label: {
                Label("Clear history…", systemImage: "eraser")
            }.disabled(model.busy || model.checkingKey)
        }
        Button(role: .destructive) {
            model.requestRemoval(thread)
        } label: {
            Label("Delete conversation…", systemImage: "trash")
        }.disabled(model.busy || model.checkingKey)
    }
}

struct ConversationRemovalSheet: View {
    @EnvironmentObject private var model: Workspace
    let request: ConversationRemoval
    private var item: Conversation { request.thread }

    private var explanation: String {
        if request.message != nil {
            return "This permanently deletes the message from Keyfold on this Mac. Copies shared elsewhere stay untouched."
        }
        if request.clearOnly {
            return "This permanently removes the saved messages and drafts. Your inbox and PGP key stay in place."
        }
        if item.isOwn {
            return "This permanently deletes the messages and drafts and removes the inbox from the sidebar. Your profile and PGP key stay in place."
        }
        if item.fingerprint.isEmpty {
            return "This permanently deletes the conversation, its saved messages and drafts. Your GPG keys stay in place."
        }
        return "This permanently deletes the chat, drafts, saved public key and fingerprint check from this profile. Your GPG keyring stays unchanged."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: request.clearOnly ? "eraser" : "trash")
                    .foregroundStyle(Color.danger).font(.system(size: 19, weight: .medium))
                Text(request.title + "?").font(.system(size: 21, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 12) {
                    PixelAvatar(fingerprint: item.fingerprint, side: 42)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: item.label).font(.system(size: 15, weight: .semibold))
                            .lineLimit(2).truncationMode(.middle).help(item.label)
                        HStack(spacing: 7) {
                            if let message = request.message {
                                Text(message.outgoing ? "Outgoing" : "Incoming")
                                Text("·")
                                Text(message.date.formatted(date: .abbreviated, time: .shortened))
                            } else {
                                if !item.fingerprint.isEmpty {
                                    Text(item.shortID).fontDesign(.monospaced).help(item.fingerprint)
                                    Text("·")
                                }
                                Text(item.count == 1 ? "1 message" : "\(item.count) messages")
                            }
                        }.font(.system(size: 13)).foregroundStyle(Color.muted)
                    }
                }
                if let message = request.message {
                    Divider()
                    Text(verbatim: message.text.isEmpty ? "(Empty message)" : String(message.text.prefix(240)))
                        .font(.system(size: 14)).lineSpacing(2).lineLimit(3)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 12))
            Text(explanation).font(.system(size: 14)).lineSpacing(2)
                .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", role: .cancel) { model.pendingRemoval = nil }
                    .keyboardShortcut(.cancelAction)
                Button(role: .destructive) {
                    model.confirmRemoval(request)
                } label: {
                    Text(request.title).font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 15).frame(height: 32)
                        .foregroundStyle(.white)
                        .background(Color(0xBD383B), in: Capsule())
                        .contentShape(Capsule())
                }.buttonStyle(.plain).disabled(model.busy || model.locked)
            }.controlSize(.large)
        }.padding(24).frame(width: 438).foregroundStyle(Color.ink).background(Color.surface)
    }
}
