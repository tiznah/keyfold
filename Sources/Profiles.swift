import SwiftUI
import AppKit

struct ProfileDraft {
    let reading: UUID?
    let key: String
    let text: String
    let incoming: String
    let unsent: [UUID?: String]
    let filing: UUID?
    let mode: Mode
}

extension Workspace {
    var profiles: [Conversation] {
        allThreads.filter(\.isOwn).sorted { a, b in
            let order = a.label.localizedCaseInsensitiveCompare(b.label)
            return order == .orderedSame ? a.fingerprint < b.fingerprint : order == .orderedAscending
        }
    }
    var profile: Conversation? { profiles.first { $0.fingerprint == selectedProfile } }
    var hasUnassigned: Bool { allThreads.contains { $0.owner == nil } }
    var conversations: [Conversation] {
        allThreads.filter { $0.owner == selectedProfile && !$0.isHiddenInbox }
    }
    func countChats(for fingerprint: String?) -> Int {
        allThreads.filter { $0.owner == fingerprint && !$0.isHiddenInbox }.count
    }

    func loadProfiles(_ store: HistoryStore, restore: Bool) throws {
        let all = try store.conversations()
        let saved = restore ? try store.preferredProfile() : nil
        allThreads = all
        let choices = profiles
        if !restore, let selectedProfile, choices.contains(where: { $0.fingerprint == selectedProfile }) { return }
        if let saved, choices.contains(where: { $0.fingerprint == saved }) {
            selectedProfile = saved
        } else if (saved == "" || (!restore && unassignedSelected)) && hasUnassigned {
            selectedProfile = nil
        } else {
            selectedProfile = choices.first(where: { installedProfiles.contains($0.fingerprint) })?.fingerprint
                ?? choices.first?.fingerprint
        }
        unassignedSelected = selectedProfile == nil && hasUnassigned && !choices.isEmpty
        if !choices.isEmpty, saved != (selectedProfile ?? "") {
            try store.prefer(selectedProfile)
        }
        if let readingID, !conversations.contains(where: { $0.id == readingID }) {
            leaveHistory()
            viewHistory()
        }
    }

    func selectProfile(_ fingerprint: String?) {
        guard !busy, review == nil, let history, !openingHistory,
              profiles.contains(where: { $0.fingerprint == fingerprint }) || (fingerprint == nil && hasUnassigned) else { return }
        if fingerprint == selectedProfile {
            sidebarVisible = true
            if !browsing { viewHistory() }
            else { chatReference.editor?.focusEditor() }
            return
        }
        do {
            let latest = try history.conversations()
            try history.prefer(fingerprint)
            profileDrafts[selectedProfile ?? ""] = ProfileDraft(reading: readingID, key: keyText,
                text: encrypted == nil ? draft : "", incoming: decrypted == nil ? incoming : "",
                unsent: unsent, filing: filingID, mode: mode)
            leaveHistory()
            resetEditors()
            chatFeedbackTask?.cancel()
            selectedProfile = fingerprint
            unassignedSelected = fingerprint == nil
            allThreads = latest
            let saved = profileDrafts.removeValue(forKey: fingerprint ?? "")
            mode = saved?.mode ?? .encrypt
            unsent = saved?.unsent ?? [:]
            keyText = saved?.key ?? ""
            draft = saved?.text ?? ""
            incoming = saved?.incoming ?? ""
            if let id = saved?.filing, contacts.contains(where: { $0.id == id }) { filingID = id }
            sidebarVisible = true
            let previous = conversations.first { $0.id == saved?.reading }
            viewHistory(previous?.id ?? conversations.first?.id)
        } catch { historyError = error.localizedDescription }
    }

    func assignToProfile(_ item: Conversation, _ destination: Conversation) {
        guard !busy, selectedProfile == nil, let history, item.owner == nil,
              currentThread?.id == item.id, destination.isOwn else { return }
        do {
            try history.assignUnlinked(item.id, to: destination.fingerprint)
            if composeThread?.id == item.id {
                if encrypted == nil && !draft.isEmpty && chatDrafts[item.id] == nil { chatDrafts[item.id] = draft }
                keyText = ""
                draft = ""
            }
            chatRecipients[item.id] = nil
            selectProfile(destination.fingerprint)
            viewHistory(item.id)
        } catch { reportChat(.failure(error.localizedDescription)) }
    }

    // GPG can use any installed secret key. Check the primary fingerprint it
    // actually reported before displaying or filing plaintext in a profile.
    func checkReceivingProfile(_ primary: String?) throws {
        guard history != nil else { return }
        if let primary {
            guard primary == selectedProfile else {
                let name = profiles.first(where: { $0.fingerprint == primary })?.label ?? "Key"
                throw AppIssue("This reply belongs to \(name) · \(primary.suffix(8)). Switch profiles and paste it there.")
            }
        } else if selectedProfile != nil {
            throw AppIssue("GPG couldn’t identify the receiving key. Ask the sender to encrypt to this profile’s public key.")
        }
    }
}
