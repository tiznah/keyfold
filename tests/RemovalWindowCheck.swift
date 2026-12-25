import AppKit
import SwiftUI
import CryptoKit

// Private NSWindow and clipboard, no global input or real GPG/Keychain data.
@MainActor private final class MenuDriver: NSObject {
    var choice = "Delete conversation…"
    var titles: [String] = []
    var opened = false
    @objc func openedMenu(_ event: Notification) {
        guard let menu = event.object as? NSMenu, !opened else { return }
        opened = true
        perform(#selector(chooseAction(_:)), with: menu, afterDelay: 0.05, inModes: [.eventTracking, .default])
    }
    @objc private func chooseAction(_ menu: NSMenu) {
        titles = menu.items.map(\.title)
        let i = menu.indexOfItem(withTitle: choice)
        menu.cancelTrackingWithoutAnimation()
        if i >= 0 && menu.item(at: i)?.isEnabled == true {
            menu.performActionForItem(at: i)
        }
    }
}

@main
struct RemovalWindowCheck {
    @MainActor static func main() throws {
        alarm(45)
        setbuf(stdout, nil)
        let app = NSApplication.shared
        let previouslyActive = NSWorkspace.shared.frontmostApplication
        defer { if app.isActive { previouslyActive?.activate() } }
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        app.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = try HistoryStore(file: nil, key: SymmetricKey(size: .bits256))
        let model = Workspace(engine: GPG(home: root), clipboard: board)
        model.history = store
        let me = Conversation(fingerprint: String(repeating: "934150A2", count: 5), label: "Alex Kim", isOwn: true, publicKey: nil)
        let first = Conversation(fingerprint: String(repeating: "32AC89D107", count: 4), label: "June Silva",
                                 isOwn: false, publicKey: nil, profile: me.fingerprint)
        let second = Conversation(fingerprint: String(repeating: "C71087AA23", count: 4), label: "Owen Ellis",
                                  isOwn: false, publicKey: nil, profile: me.fingerprint)
        for row in [me, second, first] { try store.save(row) }
        let messageTest = CommandLine.arguments.contains("--messages")
        let now = Date()
        try store.append(SavedMessage(outgoing: true, text: "Tomorrow works for me.", armor: "test", date: now.addingTimeInterval(1)), to: second.id)
        try store.append(SavedMessage(outgoing: false, text: "Are we still on for tomorrow?", armor: "test", date: now.addingTimeInterval(2)), to: first.id)
        let outgoing = SavedMessage(outgoing: true, text: "Yes, see you at the café at noon.", armor: "outgoing", date: now.addingTimeInterval(3))
        if messageTest { try store.append(outgoing, to: first.id) }
        try model.loadProfiles(store, restore: true)
        model.viewHistory(first.id)
        model.installedProfiles.insert(me.fingerprint)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 754), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.center()
        let host = NSHostingView(rootView: MainView().environmentObject(model))
        host.sizingOptions = []
        window.contentView = host
        window.titlebarAppearsTransparent = true
        if messageTest { app.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let driver = MenuDriver()
        NotificationCenter.default.addObserver(driver, selector: #selector(MenuDriver.openedMenu(_:)),
                                               name: NSMenu.didBeginTrackingNotification, object: nil)
        defer { NotificationCenter.default.removeObserver(driver) }
        func settle(_ duration: TimeInterval = 0.5) {
            let until = Date().addingTimeInterval(duration)
            while Date() < until {
                if let next = app.nextEvent(matching: .any, until: min(until, Date().addingTimeInterval(0.03)), inMode: .default, dequeue: true) {
                    app.sendEvent(next)
                }
                app.updateWindows()
            }
        }
        func check(_ passed: Bool, _ title: String) {
            guard passed else {
                print("FAIL ", title, driver.titles, model.pendingRemoval?.thread.label ?? "No target", model.historyError ?? "")
                exit(1)
            }
            print("PASS ", title)
        }
        func click(_ x: CGFloat, _ y: CGFloat, right: Bool = false, count: Int = 1, in owner: NSWindow? = nil) {
            let window = owner ?? window
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.contentView!.bounds.height - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
            }
            driver.opened = false
            let down = event(right ? .rightMouseDown : .leftMouseDown)
            let up = event(right ? .rightMouseUp : .leftMouseUp)
            NSApp.postEvent(up, atStart: true)
            if right && messageTest {
                // AppKit uses currentEvent to distinguish a context click from text selection.
                app.postEvent(down, atStart: true)
                if let event = app.nextEvent(matching: .rightMouseDown, until: Date(), inMode: .default, dequeue: true) {
                    app.sendEvent(event)
                }
            } else {
                app.sendEvent(down)
            }
            if let next = NSApp.nextEvent(matching: right ? .rightMouseUp : .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                app.sendEvent(next)
            }
            if right && !messageTest { app.activate(ignoringOtherApps: true) }
            settle(0.65)
        }
        func sheet() throws -> NSWindow {
            guard let prompt = window.attachedSheet else { throw AppIssue("Expected a confirmation sheet") }
            settle(0.35)
            check(app.isActive && prompt.isKeyWindow, "Confirmation has keyboard focus")
            let surface = prompt.contentView!
            surface.layoutSubtreeIfNeeded()
            if model.pendingRemoval?.message?.outgoing == true {
                try savePreview(surface, name: "delete-message")
            } else if model.pendingRemoval?.thread.id == second.id { try savePreview(surface, name: "removal") }
            return prompt
        }
        func savePreview(_ content: NSView, name: String) throws {
            guard CommandLine.arguments.count > 2, CommandLine.arguments[2] != "--messages" else { return }
            content.layoutSubtreeIfNeeded()
            let size = content.bounds.size
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                      bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            content.cacheDisplay(in: content.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name + ".png"))
        }
        if messageTest {
            settle(0.75)
        } else {
            RunLoop.main.run(until: Date().addingTimeInterval(0.75))
        }
        check(model.conversations.map(\.id) == [first.id, second.id, me.id], "Stable fixture order")
        if messageTest {
            driver.choice = "Delete message…"
            let incoming = model.messages[0]
            click(531, 537, right: true)
            check(driver.opened && model.pendingRemoval?.message?.id == incoming.id &&
                driver.titles.contains("Copy text") && driver.titles.contains("Move to conversation"),
                "Right-clicking incoming message text offers deletion, copy and move")
            let deleteSheet = try sheet()
            click(352, deleteSheet.contentView!.bounds.height - 40, in: deleteSheet)
            check(try model.messages == [outgoing] && store.messages(in: first.id) == [outgoing] &&
                  model.currentThread?.count == 1, "Confirming deletes only the target message")
            click(1120, 610, count: 2)
            let selected = window.firstResponder as? NSTextView
            check(selected?.string != outgoing.text || (selected?.selectedRange().length ?? 0) == 0,
                  "Double-clicking cannot select plaintext for native transfer")
            driver.choice = "Copy text"
            click(1130, 610, right: true)
            check(board.string(forType: .string) == outgoing.text, "Right-click on outgoing text copies to the private clipboard")
            driver.choice = "Delete message…"
            click(1243, 641)
            check(driver.opened && model.pendingRemoval?.message?.id == outgoing.id &&
                driver.titles.contains("Copy PGP message") && !driver.titles.contains("Move to conversation"),
                "Three dots offer deletion and copy for an outgoing message")
            let cancelSheet = try sheet()
            click(252, cancelSheet.contentView!.bounds.height - 40, in: cancelSheet)
            check(model.pendingRemoval == nil && model.messages == [outgoing], "Cancel keeps the message")
            click(1243, 641)
            let activeSheet = try sheet()
            click(352, activeSheet.contentView!.bounds.height - 40, in: activeSheet)
            check(try model.readingID == first.id && model.messages.isEmpty && model.currentThread?.count == 0 &&
                  store.messages(in: first.id).isEmpty, "The last deletion keeps the conversation open")
            let long = SavedMessage(outgoing: false, text: String(repeating: "Here’s the plan for Saturday. ", count: 100), armor: "long")
            try store.append(long, to: first.id)
            try model.loadProfiles(store, restore: false)
            model.viewHistory(first.id)
            settle()
            click(520, 610)
            func hasExpandedText(_ view: NSView) -> Bool {
                if let field = view as? NSTextView, field.accessibilityLabel() == "Saved message" {
                    return field.string == long.text
                }
                return view.subviews.contains { hasExpandedText($0) }
            }
            check(hasExpandedText(host), "Read full message still opens the complete saved text")
            click(530, 463, right: true)
            check(model.pendingRemoval?.message?.id == long.id, "An expanded message has the same deletion action")
            model.pendingRemoval = nil
            settle()
            return
        }
        click(193, 259, right: true)
        check(driver.opened && model.pendingRemoval?.thread.id == second.id && model.readingID == first.id,
              "Right-click opens deletion for the clicked row and preserves the open conversation")
        let deleteSheet = try sheet()
        click(343, deleteSheet.contentView!.bounds.height - 40, in: deleteSheet)
        check(try model.readingID == first.id && model.conversations.count == 2 && store.messages(in: second.id).isEmpty,
              "Right-click confirmation deletes only the requested row and its messages")
        click(1250, 55)
        check(driver.opened && model.pendingRemoval?.thread.id == first.id && driver.titles.contains("Rename conversation…"),
              "Header ellipsis offers deletion for the active chat")
        let cancelSheet = try sheet()
        click(218, cancelSheet.contentView!.bounds.height - 40, in: cancelSheet)
        check(model.pendingRemoval == nil && window.attachedSheet == nil && model.conversations.count == 2
              && model.readingID == first.id && model.messages.count == 1, "Cancel keeps the open chat and its messages")
        click(1250, 55)
        let activeSheet = try sheet()
        click(343, activeSheet.contentView!.bounds.height - 40, in: activeSheet)
        check(model.readingID == me.id && model.conversations.count == 1 && model.messages.isEmpty, "Deleting from the header opens the remaining inbox")
        click(1250, 55)
        check(model.pendingRemoval?.thread.id == me.id && driver.titles.contains("Clear history…"), "Own key menu offers both delete and clear")
        let inboxSheet = try sheet()
        click(343, inboxSheet.contentView!.bounds.height - 40, in: inboxSheet)
        check(model.conversations.isEmpty && model.profile?.id == me.id, "Deleting the last chat preserves the key profile")
    }
}
