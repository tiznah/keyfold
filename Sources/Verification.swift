import Foundation

extension Conversation {
    var isUnverifiedContact: Bool { !isOwn && !fingerprint.isEmpty && !isVerified }

    var verificationHelp: String {
        guard isVerified, let check = verification else { return "Unverified key. You haven’t confirmed who owns it. Compare the full fingerprint with your contact before sharing anything sensitive." }
        let date = check.date.formatted(date: .abbreviated, time: .shortened)
        return "You checked this key’s full fingerprint on \(date). Keyfold checks message signatures separately."
    }
    var formattedFingerprint: String {
        let groups = stride(from: 0, to: fingerprint.count, by: 4).map {
            String(fingerprint.dropFirst($0).prefix(4))
        }
        let width = groups.count == 10 ? 5 : 4
        return stride(from: 0, to: groups.count, by: width).map {
            groups[$0..<min($0+width,groups.count)].joined(separator: " ")
        }.joined(separator: "\n")
    }

    func matchesFingerprint(_ reference: String) -> Bool {
        // Accept ASCII hex and common printing separators. A short or partial
        // key ID, an extra group or an unexpected character cannot match.
        guard [40, 64].contains(fingerprint.utf8.count), reference.utf8.count <= 256 else { return false }
        var digits = [UInt8]()
        for c in reference.utf8 {
            switch c {
            case 48...57, 65...70: digits.append(c)
            case 97...102: digits.append(c - 32)
            case 9,10,13,32,45,58: continue
            default: return false
            }
        }
        return fingerprint.utf8.elementsEqual(digits)
    }
}

extension Workspace {
    // Both entry points (paste and key picker) arrive here after
    // GnuPG has inspected the key. Never derive trust from a name or short ID.
    func acceptRecipient(_ key: KeyInfo, armor: String) {
        guard let saved = remember(key, armor: armor), let item = composeThread, !item.isOwn, encrypting else { return }
        filingID = saved.id
        if saved.created && !browsing && panel == nil && item.isUnverifiedContact { reviewFingerprint(item) }
    }

    func reviewFingerprint(_ item: Conversation) {
        guard !busy, let current = contacts.first(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }) else { return }
        review = current
    }

    // A fingerprint check is optional. Still bind every send to the exact
    // key in the active profile, including contacts selected in an inbox.
    func isCurrentRecipient(_ item: Conversation) -> Bool {
        guard !locked, review == nil, !item.fingerprint.isEmpty, item.owner == selectedProfile else { return false }
        return conversations.contains { $0.id == item.id && $0.fingerprint == item.fingerprint }
    }

    func confirmFingerprint(_ item: Conversation, compared: Bool, reference: String) throws {
        if reference.isEmpty {
            guard compared else { throw AppIssue("Compare every group of the fingerprint first.") }
        } else {
            guard item.matchesFingerprint(reference) else {
                throw AppIssue("The fingerprints don’t match. Check the full key with your contact.")
            }
        }
        try updateVerification(item, date: Date())
    }

    func forgetVerification(_ item: Conversation) throws {
        try updateVerification(item, date: nil)
        if composeThread?.id == item.id { invalidate(.encrypt) }
    }

    private func updateVerification(_ item: Conversation, date: Date?) throws {
        guard !busy, let history, item.owner == selectedProfile,
              contacts.contains(where: { $0.id == item.id && $0.fingerprint == item.fingerprint }) else {
            throw AppIssue("Open the contact in the correct profile and try again.")
        }
        try history.setVerification(for: item, date: date)
        allThreads = try history.conversations()
        review = nil
        if browsing { reportChat(.success(date == nil ? "Verification removed." : "Fingerprint verified for this profile.")) }
    }
}
