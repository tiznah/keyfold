import SwiftUI
import AppKit
import LocalAuthentication

enum Mode: String, Codable, CaseIterable, Identifiable {
    case encrypt = "Encrypt", decrypt = "Decrypt"
    var id: Self { self }
    var symbol: String { self == .encrypt ? "lock.fill" : "lock.open.fill" }
}

enum Panel: String, Identifiable {
    case recipients, identity, help, createKey, settings, newChat
    var id: Self { self }
}

// Bind editor results to the exact archived row, even if messages repeat.
struct SavedLocation {
    var thread: UUID
    let message: UUID
}

@MainActor
final class Workspace: ObservableObject {
    @Published var appearance = AppAppearance.initial {
        didSet { appearance.apply() }
    }
    @Published var autoLockMinutes = 5
    @Published var signOutgoing = false
    @Published var showMessagePreviews = false
    @Published var creatingVault = false
    @Published var legacyAvailable = false
    @Published var temporarySession = false
    @Published var locked = false
    @Published var lockIssue: String?
    @Published var needsPassword = false
    var authentication: LAContext?
    var session = UUID()
    var lastInteraction = ProcessInfo.processInfo.systemUptime
    var expiry: Task<Void, Never>?
    #if PREVIEW
    var testAuthorization: (() async throws -> Bool)?
    var testVault: URL?
    var clipboardLifetime: UInt64 = 60_000_000_000
    #else
    let clipboardLifetime: UInt64 = 60_000_000_000
    #endif
    let engine: GPG
    let clipboard: NSPasteboard
    let chatReference = ChatReference()
    @Published var chatDrafts = [UUID: String]()
    @Published var chatRecipients = [UUID: UUID]()
    @Published var chatFeedback: ChatFeedback?
    @Published var chatOperation: UUID?
    var chatFeedbackTask: Task<Void, Never>?
    var history: HistoryStore?
    var unsent = [UUID?: String]()
    @Published var allThreads = [Conversation]()
    @Published var selectedProfile: String?
    @Published var installedProfiles = Set<String>()
    var unassignedSelected = false
    var profileDrafts = [String: ProfileDraft]()
    @Published var messages = [SavedMessage]()
    @Published var browsing = false
    @Published var readingID: UUID?
    @Published var filingID: UUID?
    @Published var archivedOutgoing: SavedLocation?
    @Published var archivedIncoming: SavedLocation?
    var outgoingSaved: UUID? { archivedOutgoing?.thread }
    var incomingSaved: UUID? { archivedIncoming?.thread }
    @Published var historyError: String?
    @Published var keySyncError: String?
    @Published var openingHistory = false
    @Published var agentVersion: String?
    @Published var switchingAgent = false
    var legacyAgent: String? {
        guard let agentVersion, agentVersion.hasPrefix("2.2.") else { return nil }
        return agentVersion
    }
    @Published var scanning = false
    @Published var generatingKey = false
    @Published var sidebarVisible = true
    @Published var version = ""
    @Published var mode = Mode.encrypt
    @Published var panel: Panel?
    @Published var review: Conversation?
    @Published var pendingRemoval: ConversationRemoval?
    @Published var keyText = "" {
        didSet { if !oldValue.utf8.elementsEqual(keyText.utf8) { inspectKey() } }
    }
    @Published var recipient: KeyInfo?
    @Published var keyProblem: String?
    @Published var checkingKey = false
    @Published var draft = "" {
        didSet { if !oldValue.utf8.elementsEqual(draft.utf8) { invalidate(.encrypt) } }
    }
    @Published var incoming = "" {
        didSet { if !oldValue.utf8.elementsEqual(incoming.utf8) { invalidate(.decrypt) } }
    }
    @Published var incomingSignature: MessageSignature?
    @Published var signedBy: String?
    @Published var encrypted: String?
    @Published var decrypted: String?
    @Published var notice: String?
    @Published var active: UUID?
    @Published var copied = false
    @Published var resetID = UUID()
    private var validation: Task<Void, Never>?
    @Published private var lastCopy: Int?
    private var copyTimer: Task<Void, Never>?

    init(engine: GPG = GPG(), clipboard: NSPasteboard = .general, history: HistoryStore? = nil) {
        self.history = history
        self.clipboard = clipboard
        self.engine = engine
        if history != nil { refreshKeys() }
    }
    var encrypting: Bool { mode == .encrypt }
    var result: String? { encrypting ? encrypted : decrypted }
    var busy: Bool { active != nil || chatOperation != nil || generatingKey || switchingAgent }
    var ready: Bool {
        !locked && !busy && !browsing && !openingHistory && (encrypting ? (recipient != nil && !draft.isEmpty) : !incoming.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    var empty: Bool { chatDrafts.isEmpty && profileDrafts.isEmpty && unsent.isEmpty && keyText.isEmpty && draft.isEmpty && incoming.isEmpty && result == nil && notice == nil && lastCopy == nil }
    var oldVersion: Bool { ["2.0.", "2.1.", "2.2.", "2.3.", "2.4."].contains { version.hasPrefix($0) } }

    func switchTo(_ newMode: Mode) {
        guard !busy else { return }
        if browsing, let item = currentThread, newMode == .decrypt || !item.fingerprint.isEmpty {
            continueThread(item, mode: newMode)
            return
        }
        leaveHistory()
        if newMode == .encrypt, mode == .decrypt, let filingID,
           let contact = contacts.first(where: { $0.id == filingID }), !contact.fingerprint.isEmpty,
           composeThread?.id != contact.id {
            continueThread(contact, mode: .encrypt)
            return
        }
        guard mode != newMode else { return }
        NSApp.keyWindow?.makeFirstResponder(nil)
        notice = nil
        copied = false
        mode = newMode
    }

    func invalidate(_ target: Mode) {
        if target == .encrypt { encrypted = nil; archivedOutgoing = nil; signedBy = nil }
        else { decrypted = nil; archivedIncoming = nil; incomingSignature = nil }
        if mode == target {
            active = nil
            notice = nil
            copied = false
        }
    }

    func resetEditors() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        NSApp.keyWindow?.undoManager?.removeAllActions()
        active = nil
        validation?.cancel()
        validation = nil
        review = nil
        pendingRemoval = nil
        copyTimer?.cancel()
        recipient = nil
        keyText = ""
        keyProblem = nil
        checkingKey = false
        draft = ""
        incoming = ""
        encrypted = nil
        decrypted = nil
        signedBy = nil
        incomingSignature = nil
        notice = nil
        copied = false
        filingID = nil
        archivedOutgoing = nil
        archivedIncoming = nil
        resetID = UUID()
    }
    func clear() {
        chatOperation = nil
        chatDrafts.removeAll()
        profileDrafts.removeAll()
        chatRecipients.removeAll()
        leaveHistory()
        unsent.removeAll()
        resetEditors()
        expireCopy()
    }
    func expireCopy() {
        expiry?.cancel()
        expiry = nil
        if let lastCopy, clipboard.changeCount == lastCopy {
            clipboard.clearContents()
        }
        lastCopy = nil
    }

    private func inspectKey() {
        invalidate(.encrypt)
        validation?.cancel()
        keyProblem = nil
        recipient = nil
        filingID = nil
        checkingKey = false
        let input = keyText
        guard !input.contains("PRIVATE KEY") && !input.contains("SECRET KEY") else {
            keyProblem = GPG.privateWarning
            return
        }
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        checkingKey = true
        let gpg = engine
        validation = Task {
            do {
                try await Task.sleep(nanoseconds: 220_000_000)
                let key = try await Task.detached { try gpg.inspect(publicKey: input) }.value
                guard !Task.isCancelled else { return }
                recipient = key
                acceptRecipient(key, armor: input)
            } catch {
                guard !Task.isCancelled else { return }
                keyProblem = error.localizedDescription
            }
            checkingKey = false
        }
    }

    func submit() {
        guard !busy, !browsing, !openingHistory else { return }
        if encrypting, recipient != nil {
            guard let contact = composeThread else {
                notice = "Open the conversation again to choose this recipient."
                return
            }
            guard isCurrentRecipient(contact) else { return }
        }
        guard ready else {
            if !encrypting { notice = "Paste the encrypted PGP message first." }
            else if recipient == nil {
                if keyProblem == nil && !checkingKey { notice = "Paste or choose a recipient’s public key first." }
            } else { notice = "Write a message before encrypting." }
            return
        }
        NSApp.keyWindow?.makeFirstResponder(nil)
        let id = UUID(), gpg = engine, send = encrypting
        let input = send ? draft : incoming, key = keyText
        let target = send ? composeThread?.id : filingID
        let expected = recipient?.fingerprint
        let source = contacts.first { $0.id == target }
        let signer: String?
        do {
            try ContentPolicy.check(input)
            signer = try signingIdentity(for: send)
        }
        catch { notice = error.localizedDescription; return }
        invalidate(mode)
        active = id
        Task {
            do {
                let processed = try await Task.detached(priority: .userInitiated) {
                    if send {
                        return ProcessedMessage(value: try gpg.encrypt(message: input, publicKey: key,
                            expectedFingerprint: expected, signingFingerprint: signer))
                    }
                    return try gpg.receive(input, from: source)
                }.value
                guard active == id else { return }
                let value = processed.value, primary = processed.primary
                if !send { try checkReceivingProfile(primary) }
                if send { encrypted = value; signedBy = signer }
                else { decrypted = value; incomingSignature = processed.signature }
                let message = SavedMessage(outgoing: send, text: send ? input : value, armor: send ? value : input,
                                           signature: processed.signature, signedBy: signer)
                do {
                    _ = try archive(message, primary: primary, target: target)
                } catch {
                    notice = "Message wasn’t saved. " + error.localizedDescription
                }
            } catch {
                guard active == id else { return }
                notice = error.localizedDescription
            }
            active = nil
        }
    }

    func accept(_ text: String, into field: ReferenceWritableKeyPath<Workspace, String>) {
        guard !busy else { return }
        guard !ContentPolicy.containsKey(text) || (field == \.keyText && text.contains("-----BEGIN PGP PUBLIC KEY BLOCK") && !text.contains("PRIVATE KEY") && !text.contains("SECRET KEY")) else {
            notice = GPG.privateWarning
            return
        }
        let limit = field == \.draft ? GPG.messageLimit : GPG.armorLimit
        guard text.utf8.count <= limit else {
            notice = field == \.draft ? "Your message exceeds 1 MB." : "This PGP block exceeds 2 MB."
            return
        }
        notice = nil
        self[keyPath: field] = text
    }
    func paste(_ field: ReferenceWritableKeyPath<Workspace, String>) {
        guard let text = clipboard.string(forType: .string), !text.isEmpty else {
            notice = "Copy some text first, then choose Paste."
            return
        }
        accept(text, into: field)
    }
    @discardableResult
    func copyText(_ value: String, sensitive: Bool = false) -> Bool {
        guard !locked else { return false }
        let board = clipboard
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              board.setData(Data(), forType: .init("org.nspasteboard.TransientType")) else { return false }
        guard board.setString(value, forType: .string) else { return false }
        lastCopy = board.changeCount
        expiry?.cancel()
        let duration = clipboardLifetime
        expiry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: duration) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireCopy()
        }
        return true
    }
    func copyResult() {
        guard let result else { return }
        guard copyText(result, sensitive: !encrypting) else { notice = "The clipboard is unavailable."; return }
        copyTimer?.cancel()
        copied = true
        copyTimer = Task {
            try? await Task.sleep(nanoseconds: 2000000000)
            if !Task.isCancelled { copied = false }
        }
    }
}
