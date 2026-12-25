import SwiftUI
import CryptoKit
import AppKit

// Interact with a private app window, throwaway GPG home and private pasteboard.
@main
struct GenerationWindowCheck {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        let previouslyActive = NSWorkspace.shared.frontmostApplication
        defer { if app.isActive { previouslyActive?.activate() } }
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let dbFile = root.appendingPathComponent("History.sqlite")
        let testKey = SymmetricKey(size: .bits256)
        let store = try HistoryStore(file: dbFile, key: testKey)
        let model = Workspace(engine: GPG(home: root.appendingPathComponent("local")), clipboard: board, history: store)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 754),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.alphaValue = 0
        let host = NSHostingView(rootView: MainView().environmentObject(model))
        host.sizingOptions = []
        window.contentView = host
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func settle(_ time: Double = 0.22) {
            // Dispatch activation events so the sheet becomes key before
            // AppKit decides whether to deliver a click to its text view.
            let until = Date().addingTimeInterval(time)
            while Date() < until {
                if let next = app.nextEvent(matching: .any, until: min(until, Date().addingTimeInterval(0.03)),
                                            inMode: .default, dequeue: true) {
                    app.sendEvent(next)
                }
                app.updateWindows()
            }
        }
        func click(_ x: CGFloat, _ y: CGFloat, in target: NSWindow? = nil) throws {
            let window = target ?? window
            let pos = NSPoint(x: x, y: (window.contentView?.bounds.height ?? host.bounds.height) - y)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: pos, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            let down = event(.leftMouseDown), up = event(.leftMouseUp)
            NSApp.postEvent(up, atStart: true)
            window.sendEvent(down)
            if let next = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                window.sendEvent(next)
            }
            settle()
        }
        func assertPass(_ passed: Bool, _ text: String) {
            guard passed else {
                print("FAIL  \(text) — \(model.notice ?? model.keyProblem ?? "No error displayed")")
                exit(1)
            }
            print("PASS  \(text)")
        }
        func waitUntil(_ done: () -> Bool) {
            let stop = Date().addingTimeInterval(30)
            while !done() && Date() < stop { settle(0.05) }
            settle(0.1)
        }

        func capture(_ name: String, _ view: NSView) throws {
            settle(0.25)
            guard CommandLine.arguments.count > 2 else { return }
            view.layoutSubtreeIfNeeded()
            let size = view.bounds.size
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                        bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            view.cacheDisplay(in: view.bounds, to: rep)
            let dest = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name + ".png")
            try rep.representation(using: .png, properties: [:])!.write(to: dest)
        }

        waitUntil { !model.scanning && !model.version.isEmpty }
        let before = model.profiles.count
        model.panel = .identity
        settle(0.6)
        guard let keys = window.attachedSheet, let list = keys.contentView else { throw AppIssue("Missing keys window") }
        keys.alphaValue = 0
        try capture("key-list", list)
        try click(465, 40, in: keys)
        settle(0.65)
        assertPass(model.panel == .createKey, "My keys opens the create-key panel")
        guard let sheet = window.attachedSheet, let form = sheet.contentView else { throw AppIssue("Missing creation sheet") }
        sheet.alphaValue = 0
        try capture("key-form", form)
        func findEditor(_ node: NSView, _ label: String) -> LocalTextView? {
            if let editor = node as? LocalTextView, editor.accessibilityLabel() == label { return editor }
            for child in node.subviews {
                if let editor = findEditor(child, label) { return editor }
            }
            return nil
        }
        func fill(_ text: String, _ label: String) throws {
            guard let editor = findEditor(form, label) else { throw AppIssue("Missing protected editor") }
            let location = editor.convert(editor.bounds, to: nil)
            assertPass(location.width > 250, "Protected field accepts clicks across the viewport")
            try click(location.midX, form.bounds.height - location.midY, in: sheet)
            assertPass(sheet.firstResponder === editor, "Click focuses " + label)
            editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            settle()
        }
        try fill("Harper Lane", "Name or alias")
        try fill("harper@example.invalid", "Email (optional)")
        try capture("key-filled", form)
        try click(form.bounds.width - 80, form.bounds.height - 39, in: sheet)
        waitUntil { !model.generatingKey }
        settle(0.6)
        try capture("key-result", form)
        let added = model.profiles.first { $0.label == "Harper Lane <harper@example.invalid>" }
        assertPass(model.profiles.count == before + 1 && added != nil, "Form creates one profile for this user ID")
        assertPass(model.profile?.id == added?.id && model.currentThread?.id == added?.id, "New profile and inbox are selected")
        try click(100, form.bounds.height - 38, in: sheet)
        waitUntil { board.string(forType: .string) != nil }
        let publicKey = board.string(forType: .string) ?? ""
        assertPass(publicKey.hasPrefix("-----BEGIN PGP PUBLIC KEY BLOCK-----") &&
                   !publicKey.contains("PRIVATE KEY"), "The success screen copies only the public key")
        assertPass(try model.engine.inspect(publicKey: publicKey).fingerprint == added?.fingerprint, "The public key matches the selected profile")
        try click(form.bounds.width - 80, form.bounds.height - 39, in: sheet)
        settle(0.55)
        assertPass(model.panel == nil && window.attachedSheet == nil && model.browsing, "Open inbox closes the sheet")
        let reopened = try HistoryStore(file: dbFile, key: testKey)
        assertPass(try reopened.preferredProfile() == added?.fingerprint, "The new profile selection persists")
    }
}
