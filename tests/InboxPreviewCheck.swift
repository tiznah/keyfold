import AppKit
import CryptoKit

// Exercise the sidebar against disposable encrypted history, without a window or personal keys.
@main
struct InboxPreviewCheck {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let originalClipboard = board.changeCount
        let store = try HistoryStore(file: root.appendingPathComponent("history.sqlite"),
                                     key: SymmetricKey(size: .bits256))
        let first = KeyInfo(fingerprint: String(repeating: "A", count: 40), label: "Personal", usable: true)
        let second = KeyInfo(fingerprint: String(repeating: "B", count: 40), label: "Work", usable: true)
        try store.synchronize([first, second])
        try store.prefer(first.fingerprint)
        func contact(_ owner: KeyInfo, text: String) throws -> UUID {
            let row = Conversation(fingerprint: String(repeating: "C", count: 40), label: "Robin",
                                   isOwn: false, publicKey: nil, profile: owner.fingerprint)
            try store.save(row)
            try store.append(SavedMessage(outgoing: false, text: text, armor: "Test block"), to: row.id)
            return row.id
        }
        let personalID = try contact(first, text: "Meet\r\nat the café")
        let workID = try contact(second, text: "Private work notes")
        let model = Workspace(engine: GPG(home: root), clipboard: board)
        model.history = store
        model.installedProfiles = [first.fingerprint, second.fingerprint]
        model.showMessagePreviews = true
        try model.loadProfiles(store, restore: true)
        func check(_ result: Bool, _ label: String) {
            guard result else { print("FAIL  " + label); exit(1) }
            print("PASS  " + label)
        }
        func thread(_ id: UUID) throws -> Conversation {
            guard let row = model.allThreads.first(where: { $0.id == id }) else {
                throw AppIssue("Missing test conversation")
            }
            return row
        }
        func files() throws -> [String: Data] {
            let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            var contents = [String: Data]()
            for file in urls where !file.hasDirectoryPath {
                contents[file.lastPathComponent] = try Data(contentsOf: file)
            }
            return contents
        }
        let personal = try thread(personalID), work = try thread(workID)
        guard let inbox = model.profile else { throw AppIssue("Missing personal inbox") }
        let before = try files()
        let incoming = model.sidebarPreview(for: personal)
        check(incoming == "Meet at the café" && model.sidebarPreview(for: inbox) == nil,
              "Incoming text is a single line and an empty inbox has no preview")
        model.showMessagePreviews = false
        check(model.sidebarPreview(for: personal) == nil, "Turning previews off hides text already shown")
        model.showMessagePreviews = true
        check(try model.sidebarPreview(for: personal) == incoming && !before.isEmpty && files() == before,
              "Reading and hiding previews leaves the database and its directory unchanged")

        check(model.sidebarPreview(for: work) == nil, "The same contact in another profile stays private")
        model.selectProfile(second.fingerprint)
        check(model.sidebarPreview(for: personal) == nil && model.sidebarPreview(for: work) == "Private work notes",
              "Switching profiles immediately switches preview visibility")
        model.selectProfile(first.fingerprint)
        let outgoing = SavedMessage(outgoing: true, text: "See you there", armor: "Outgoing")
        _ = try model.archive(outgoing, primary: nil, target: personalID)
        check(try model.sidebarPreview(for: thread(personalID)) == "You: See you there",
              "The latest saved outgoing message replaces the previous preview")
        let long = SavedMessage(outgoing: false, text: "Maps 🗺️\n" + String(repeating: "café ", count: 800),
                                armor: "Long reply")
        _ = try model.archive(long, primary: first.fingerprint, target: personalID)
        let snippet = try model.sidebarPreview(for: thread(personalID)) ?? ""
        check(snippet.hasPrefix("Maps 🗺️") && snippet.count <= 120 && !snippet.contains(where: \.isNewline),
              "A long Unicode reply produces a bounded one-line snippet")
        model.viewHistory(personalID)
        model.move(long, to: inbox.id)
        let destination = try thread(inbox.id)
        check(try model.sidebarPreview(for: thread(personalID)) == "You: See you there" &&
              model.sidebarPreview(for: destination) == snippet,
              "Moving a reply updates both sidebar previews")
        model.requestRemoval(long, in: destination)
        guard let removal = model.pendingRemoval else { throw AppIssue("Missing message confirmation") }
        model.confirmRemoval(removal)
        check(try model.sidebarPreview(for: thread(inbox.id)) == nil && store.messages(in: inbox.id).isEmpty,
              "Removing the last message clears the inbox preview")
        let latest = try thread(personalID)
        model.requestRemoval(latest)
        guard let deletion = model.pendingRemoval else { throw AppIssue("Missing conversation confirmation") }
        model.confirmRemoval(deletion)
        check(!model.allThreads.contains { $0.id == personalID } && model.sidebarPreview(for: latest) == nil,
              "A deleted conversation cannot expose a stale preview")
        model.selectProfile(second.fingerprint)
        check(model.sidebarPreview(for: work) == "Private work notes", "Other profiles keep their own message")
        check(board.changeCount == originalClipboard, "Previewing never writes to the clipboard")
        model.lock()
        check(model.sidebarPreview(for: work) == nil, "Locking hides previously visible previews")
    }
}
