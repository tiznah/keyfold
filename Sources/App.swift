import SwiftUI
import AppKit

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    let model = Workspace()
    private var events: Any?
    private var idleTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.appearance.apply()
        NSWindow.allowsAutomaticWindowTabbing = false
        setMenu()
        model.lock()
        monitorPrivacy()

        let size = NSSize(width: 1280, height: 754)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(origin: .zero, size: size)
        let bounds = NSRect(x: 0, y: 0, width: min(size.width, visible.width), height: min(size.height, visible.height))
        window = NSWindow(contentRect: bounds,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Keyfold"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = NSColor(Color.canvas)
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 948, height: 596)
        let host = NSHostingView(rootView: KeyfoldRoot(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.setFrame(bounds, display: false)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        model.lockIfIdle()
        model.refreshKeys()
    }

    private func monitorPrivacy() {
        events = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged]) { [weak self] event in
            guard let self else { return event }
            self.model.lockIfIdle()
            self.model.lastInteraction = ProcessInfo.processInfo.systemUptime
            return event
        }
        let timer = Timer(timeInterval: 2, target: self, selector: #selector(checkIdle), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(screenLocked(_:)), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(screenLocked(_:)),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
    }
    @objc private func screenLocked(_ notification: Notification) { model.lock() }
    @objc private func checkIdle() { model.lockIfIdle() }
    func applicationWillTerminate(_ notification: Notification) {
        idleTimer?.invalidate()
        if let events { NSEvent.removeMonitor(events) }
        model.lock()
        model.expireCopy()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func setMenu() {
        let bar = NSMenu()
        func menu(_ name: String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: name)
            item.submenu = submenu
            bar.addItem(item)
            return submenu
        }
        func action(_ menu: NSMenu, _ name: String, _ method: Selector, _ key: String = "",
                    modifiers: NSEvent.ModifierFlags = .command) {
            let item = menu.addItem(withTitle: name, action: method, keyEquivalent: key)
            item.target = self
            item.keyEquivalentModifierMask = modifiers
        }
        let app = menu("Keyfold")
        app.addItem(withTitle: "About Keyfold", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        action(app, "Settings…", #selector(settings), ",")
        app.addItem(.separator())
        action(app, "Lock Keyfold", #selector(lockApp), "l")
        app.addItem(withTitle: "Hide Keyfold", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Keyfold", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = menu("Message")
        action(file, "New Conversation", #selector(newConversation), "n")
        action(file, "Encrypt", #selector(encryptMode), "1")
        action(file, "Decrypt", #selector(decryptMode), "2")
        action(file, "Conversation History", #selector(showHistory), "3")
        file.addItem(.separator())
        action(file, "Process Message", #selector(submit), "\r")
        action(file, "Copy Result", #selector(copyOutput), "c", modifiers: [.command, .shift])
        action(file, "Clear Inputs", #selector(clearAll), "k", modifiers: [.command, .shift])
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = menu("Edit")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let keys = menu("Keys")
        action(keys, "My Keys…", #selector(ownKeys), "k")
        action(keys, "Create Key…", #selector(createKey))
        action(keys, "Choose Recipient…", #selector(chooseKey), "r")

        let windowMenu = menu("Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu
        let help = menu("Help")
        action(help, "Keyfold Help", #selector(showHelp), "?", modifiers: [.command, .shift])
        NSApp.helpMenu = help
        NSApp.mainMenu = bar
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(lockApp) { return !model.locked }
        guard !model.locked, model.panel == nil, model.review == nil, model.pendingRemoval == nil else { return false }
        switch item.action {
        case #selector(submit): return model.ready
        case #selector(clearAll): return !model.empty
        case #selector(copyOutput): return !model.browsing && model.result != nil
        default: return !model.busy
        }
    }
    @objc func settings() { if !model.locked { model.panel = .settings } }
    @objc func lockApp() { model.lock() }
    @objc func newConversation() { model.panel = .newChat }
    @objc func showHistory() { model.sidebarVisible = true; model.viewHistory() }
    @objc func encryptMode() { model.switchTo(.encrypt) }
    @objc func decryptMode() { model.switchTo(.decrypt) }
    @objc func submit() { model.submit() }
    @objc func copyOutput() { model.copyResult() }
    @objc func clearAll() { model.clear() }
    @objc func chooseKey() { encryptMode(); model.panel = .recipients }
    @objc func createKey() { model.panel = .createKey }
    @objc func ownKeys() { model.panel = .identity }
    @objc func showHelp() { model.panel = .help }
}

#if !PREVIEW
#if !PERSONAL
#error("Use build.sh for the release configuration.")
#endif
@main
struct KeyfoldApp {
    @MainActor static func main() {
        guard OfflinePolicy.install() else { exit(1) }
        umask(0o077)
        var noCore = rlimit(rlim_cur: 0, rlim_max: 0)
        guard setrlimit(RLIMIT_CORE, &noCore) == 0 else { exit(1) }
        let runtime = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Engine", isDirectory: true)
        guard EngineIntegrity.validate(runtime) else { exit(1) }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let controller = AppController()
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
#endif
