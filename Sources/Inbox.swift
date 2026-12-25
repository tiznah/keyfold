import Foundation

extension Conversation {
    var displayName: String {
        let name = label.prefix { $0 != "<" }.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? label : name
    }

    var keyCaption: String {
        if fingerprint.isEmpty { return "Unassigned" }
        return (isOwn ? "My key · " : "PGP · ") + shortID
    }
}

extension Workspace {
    // Only visible rows ask for a snippet. Do not put decrypted text into
    // the conversation index, preferences, or a secondary on-disk cache.
    func sidebarPreview(for item: Conversation) -> String? {
        guard !locked, showMessagePreviews, item.owner == selectedProfile,
              allThreads.contains(where: { $0.id == item.id && $0.owner == selectedProfile && $0.count > 0 }),
              let message = try? history?.messages(in: item.id, limit: 1).last else { return nil }
        let excerpt = message.text.prefix(120).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return (message.outgoing ? "You: " : "") + (excerpt.isEmpty ? "(Empty message)" : excerpt)
    }
}
