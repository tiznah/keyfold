import AppKit
import CryptoKit
import LocalAuthentication

enum AppAppearance: String, CaseIterable {
    case dark = "Dark", light = "Light", system = "System"
    static let initial = AppAppearance.dark
    @MainActor func apply() {
        switch self {
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .system: NSApp.appearance = nil
        }
    }
}

enum PrivacySettings {
    static let delays = [1, 5, 10, 15, 30]
}

extension Workspace {
    func lockIfIdle(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !locked || needsPassword || openingHistory else { return }
        if now - lastInteraction >= Double(autoLockMinutes * 60) { lock() }
    }

    func lock() {
        authentication?.invalidate()
        authentication = nil
        session = UUID()
        needsPassword = false
        creatingVault = false
        legacyAvailable = false
        temporarySession = false
        lockIssue = nil
        openingHistory = false
        if locked { return }
        locked = true
        panel = nil
        chatFeedbackTask?.cancel()
        chatFeedbackTask = nil
        clear()
        history = nil
        scanning = false
        agentVersion = nil
        selectedProfile = nil
        unassignedSelected = false
        allThreads = []
        installedProfiles = []
        keySyncError = nil
        historyError = nil
        mode = .encrypt
    }

    private func authenticateMac() async throws -> Bool {
        #if PREVIEW
        if let testAuthorization { return try await testAuthorization() }
        throw AppIssue("Test authorization is missing.")
        #else
        let context = LAContext()
        authentication = context
        defer { if authentication === context { authentication = nil }; context.invalidate() }
        return try await context.evaluatePolicy(.deviceOwnerAuthentication,
             localizedReason: "Unlock your Keyfold conversations and profiles.")
        #endif
    }

    func unlock(password: String? = nil, temporary: Bool = false,
                importLegacy: Bool = false, legacyPassword: String? = nil) async {
        guard locked, !openingHistory else { return }
        lockIfIdle()
        let token = session
        lastInteraction = ProcessInfo.processInfo.systemUptime
        openingHistory = true
        lockIssue = nil
        defer { if token == session { openingHistory = false } }
        do {
            if !needsPassword {
                guard try await authenticateMac() else { throw AppIssue("Keyfold is still locked. Try again.") }
                guard token == session, locked else { return }
                #if PREVIEW
                guard let url = testVault else { throw AppIssue("Temporary history missing.") }
                #else
                let url = LocalVault.location
                #endif
                creatingVault = !FileManager.default.fileExists(atPath: url.path)
                legacyAvailable = creatingVault && FileManager.default.fileExists(atPath: LegacyHistory.file(nextTo: url).path)
                needsPassword = true
                return
            }
            let store: HistoryStore
            if temporary {
                store = try HistoryStore(file: nil, key: SymmetricKey(size: .bits256))
            } else {
                guard let password else { throw HistoryPasswordError.required }
                #if PREVIEW
                guard let url = testVault else { throw AppIssue("Temporary history missing.") }
                #else
                let url = LocalVault.location
                #endif
                let create = creatingVault
                let migrate = create && legacyAvailable && importLegacy
                var payload: VaultPayload?
                if migrate {
                    #if PREVIEW
                    throw AppIssue("System Keychain access is disabled for tests.")
                    #else
                    payload = try await Task.detached {
                        try LegacyHistory.read(nextTo: url, password: legacyPassword)
                    }.value
                    guard token == session, locked else { return }
                    #endif
                }
                store = try HistoryStore.session(at: url, password: password, create: create, importing: payload)
            }
            guard token == session, locked else { return }
            try loadProfiles(store, restore: true)
            history = store
            temporarySession = temporary
            needsPassword = false
            creatingVault = false
            legacyAvailable = false
            locked = false
            lastInteraction = ProcessInfo.processInfo.systemUptime
            viewHistory(conversations.first(where: { $0.count > 0 })?.id)
            refreshKeys()
        } catch {
            guard token == session else { return }
            allThreads = []
            selectedProfile = nil
            if let issue = error as? LAError, [.userCancel, .appCancel, .systemCancel].contains(issue.code) { return }
            if importLegacy && error is HistoryPasswordError {
                lockIssue = "Check the old history password and use at least 12 characters for the new password."
            } else { lockIssue = error.localizedDescription }
        }
    }
}
