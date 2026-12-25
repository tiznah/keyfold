import AppKit
import SwiftUI
import CryptoKit

// Uses the same view hierarchy as the app. PREVIEW explicitly prevents
// user authentication and login Keychain access and ignores saved preferences.
@main
struct PrivacyCheck {
    @MainActor static func main() throws {
        guard OfflinePolicy.install() else { throw AppIssue("Couldn’t install the offline policy") }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let target = root.appending(path: "Archive/History.kfv")
        let model = Workspace(engine: GPG(home: root), clipboard: board)
        model.appearance.apply()
        model.testVault = target
        model.lock()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 754), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: KeyfoldRoot(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func settle(_ duration: Double = 0.33) { RunLoop.main.run(until: Date().addingTimeInterval(duration)) }
        func check(_ passed: Bool, _ name: String) {
            guard passed else { print("FAIL  " + name, model.lockIssue ?? model.historyError ?? ""); exit(1) }
            print("PASS  " + name)
        }
        func unlock(_ password: String? = nil, temporary: Bool = false) {
            var done = false
            Task { await model.unlock(password: password, temporary: temporary); done = true }
            let until = Date().addingTimeInterval(12)
            repeat { settle(0.03) } while (!done || model.scanning) && Date() < until
            if !done { print("FAIL  Timed out"); exit(1) }
        }
        func capture(_ name: String, _ surface: NSView? = nil) throws {
            settle()
            guard CommandLine.arguments.count > 2 else { return }
            let view = surface ?? host
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                      bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            let path = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name + ".png")
            try rep.representation(using: .png, properties: [:])!.write(to: path)
        }
        do {
            let field = LocalTextView(frame: NSRect(x: 0, y: 0, width: 180, height: 24))
            field.restrictEditingServices()
            field.string = "restricted fixture"
            field.selectAll(nil)
            let before = board.changeCount
            check(field.writablePasteboardTypes.isEmpty && field.acceptableDragTypes.isEmpty &&
                  !field.writeSelection(to: board, type: .string) &&
                  !field.writeSelection(to: board, types: [.string]) && board.changeCount == before &&
                  field.validRequestor(forSendType: .string, returnType: nil) == nil,
                  "Native pasteboard export, Services and drag types are disabled")
            check(!field.allowsUndo && !field.isContinuousSpellCheckingEnabled &&
                  !field.isAutomaticTextReplacementEnabled && !field.isAutomaticTextCompletionEnabled &&
                  !field.isAutomaticDataDetectionEnabled && !field.isAutomaticLinkDetectionEnabled &&
                  field.inlinePredictionType == .no, "No editor undo, spelling, completions, predictions or link detection")
        }
        try capture("lock")
        check(model.locked && model.history == nil && model.autoLockMinutes == 5 && model.appearance == .dark &&
              app.appearance?.name == .darkAqua && !model.signOutgoing && !FileManager.default.fileExists(atPath: target.path),
              "Launch defaults to dark, locked and unsigned without creating a store")
        model.testAuthorization = { false }
        unlock()
        check(model.locked && model.history == nil && !model.copyText("blocked"), "Denied authentication cannot open a store or copy")
        model.testAuthorization = { model.lock(); return true }
        unlock()
        check(model.locked && model.history == nil && !model.openingHistory, "A stale system authentication callback cannot reopen a locked session")
        model.testAuthorization = { true }
        unlock()
        check(model.locked && model.creatingVault && model.needsPassword && model.history == nil && !model.showMessagePreviews, "System authentication alone creates no archive")
        try capture("setup")
        model.legacyAvailable = true
        try capture("import")
        model.legacyAvailable = false
        unlock(temporary: true)
        check(!model.locked && model.temporarySession && !FileManager.default.fileExists(atPath: target.path),
             "Temporary mode opens without a disk archive")
        let ephemeral = Conversation(fingerprint: String(repeating: "AA", count: 20), label: "Transient", isOwn: false, publicKey: "transient material")
        try model.history?.save(ephemeral)
        try model.history?.append(SavedMessage(outgoing: true, text: "temporary", armor: "encrypted"), to: ephemeral.id)
        try capture("temporary")
        weak var temporaryStore: HistoryStore?
        temporaryStore = model.history
        model.refreshKeys()
        model.lock()
        check(temporaryStore == nil && !FileManager.default.fileExists(atPath: target.path),
              "Lock releases temporary messages and the history key during refresh")
        unlock()
        let pass = UUID().uuidString
        unlock(pass)
        check(!model.locked && !model.temporarySession && model.history?.passwordProtected == true, "Password creates an encrypted archive")
        check(model.allThreads.isEmpty && model.profiles.isEmpty && model.messages.isEmpty,
              "A fresh GPG home opens with only the user’s empty workspace")
        try capture("main")
        model.panel = .settings
        settle(0.65)
        guard let sheet = window.attachedSheet, let content = sheet.contentView else { throw AppIssue("Missing Settings") }
        sheet.alphaValue = 0
        try capture("settings", content)
        check(sheet.frame.height < 560, "Settings opens and fits the smallest window")
        model.appearance = .light
        settle()
        check(app.appearance?.name == .aqua, "Appearance can switch to light")
        model.appearance = .system
        check(app.appearance == nil, "System appearance follows macOS")
        model.appearance = .dark
        model.panel = nil
        settle(0.55)
        model.clipboardLifetime = 110_000_000
        check(model.copyText("session text", sensitive: true), "Local test clipboard accepts a copy")
        check(board.data(forType: .init("org.nspasteboard.ConcealedType")) != nil &&
              board.data(forType: .init("org.nspasteboard.TransientType")) != nil, "Protected clipboard flags are present")
        settle()
        check(board.string(forType: .string) == nil, "An untouched app copy expires")
        _ = model.copyText("expired text")
        board.clearContents()
        board.setString("newer copy", forType: .string)
        settle()
        check(board.string(forType: .string) == "newer copy", "A later external copy survives the app timer")
        let contact = Conversation(fingerprint: String(repeating: "32AC89D107", count: 4),
                                   label: "June Silva", isOwn: false, publicKey: "sample recipient armor")
        do {
        guard let store = model.history else { throw AppIssue("Missing store") }
        try store.save(contact)
        try store.setVerification(for: contact, date: Date())
        try store.append(SavedMessage(outgoing: false, text: "Are we still on for tomorrow?", armor: "sample",
                                      signature: .valid(contact.fingerprint)), to: contact.id)
        try store.append(SavedMessage(outgoing: true, text: "Yes, see you at the studio at ten.", armor: "sample two",
                                      signedBy: String(repeating: "ABCD", count: 10)), to: contact.id)
        try model.loadProfiles(store, restore: true)
        }
        model.viewHistory(contact.id)
        model.setChatDraft("unsent local draft", in: contact.id)
        try capture("messages")
        model.clipboardLifetime = 60_000_000_000
        _ = model.copyText("clear on lock")
        model.panel = .settings
        settle(0.55)
        model.lastInteraction = 100
        model.lockIfIdle(now: 399)
        check(!model.locked, "Idle timeout does not fire early")
        model.lockIfIdle(now: 400)
        settle(0.65)
        check(model.locked && model.history == nil && model.allThreads.isEmpty && model.messages.isEmpty &&
              model.chatDrafts.isEmpty && model.panel == nil && window.attachedSheet == nil &&
              board.string(forType: .string) == nil, "Idle lock clears the sheet, history, messages, drafts and own clipboard entry")
        check(model.profileDrafts.isEmpty && model.keyText.isEmpty, "No key drafts survive lock")
        var authorizations = 0
        model.testAuthorization = { authorizations += 1; return true }
        unlock()
        check(model.locked && model.needsPassword && model.history == nil && authorizations == 1,
              "Protected history requires the second password after system authentication")
        try capture("password")
        unlock("wrong")
        check(model.locked && model.needsPassword && model.lockIssue != nil && model.allThreads.isEmpty,
              "Incorrect history password reveals no contacts")
        model.lockIfIdle(now: model.lastInteraction + 310)
        check(model.locked && !model.needsPassword, "Pending history authentication also expires")
        unlock()
        unlock(pass)
        check(authorizations == 2 && !model.locked && model.history?.passwordProtected == true &&
              model.messages.count == 2 && model.chatDrafts.isEmpty && model.currentThread?.publicKey == nil && model.currentThread?.isVerified == true,
              "Correct credentials restore verified conversations without retaining public keys or drafts")
        model.copyText("old")
        board.clearContents()
        board.setString("external", forType: .string)
        model.lock()
        check(board.string(forType: .string) == "external", "Lock preserves an unrelated clipboard item")
    }
}
