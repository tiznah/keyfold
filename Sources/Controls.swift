import SwiftUI
import AppKit
typealias LocalState<Value> = SwiftUI.State<Value>

struct SmallButton: View {
    let title: String
    let icon: String
    var filled = false
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @LocalState private var over = false
    init(_ title: String, _ icon: String, filled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.filled = filled
        self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .medium))
                if !title.isEmpty { Text(title).font(.system(size: 13, weight: .medium)).fixedSize() }
            }.frame(height: filled ? 32 : 28)
                .padding(.horizontal, filled ? 11 : 5)
                .contentShape(Rectangle())
                .foregroundStyle(enabled ? (over ? Color.blueInk : (filled ? Color.ink : Color.blueInk)) : Color.hint)
                .background {
                    if filled {
                        RoundedRectangle(cornerRadius: 8).fill(over && enabled ? Color.segment : Color.control)
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.controlLine))
                    } else if over && enabled { RoundedRectangle(cornerRadius: 6).fill(Color.blueInk.opacity(0.07)) }
                }
        }.buttonStyle(.plain).onHover { over = $0 }
    }
}

struct PrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.blueFill, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : (enabled ? 1 : 0.45))
    }
}

struct IconControl: View {
    let title: String
    let icon: String
    var size: CGFloat = 18
    var side: CGFloat = 36
    var active = false
    var action: () -> Void
    @LocalState private var over = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(active ? Color.blueFill : Color.ink)
                .frame(width: side, height: side)
                .background(over && enabled ? Color.ink.opacity(0.10) : .clear, in: Circle())
                .contentShape(Circle())
        }.buttonStyle(.plain)
            .accessibilityLabel(title).help(title)
            .onHover { over = $0 }.opacity(enabled ? 1 : 0.45)
    }
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        if vertical { Color.line.frame(width: 1) }
        else { Color.line.frame(height: 1) }
    }
}

// Keep copy/export behind the explicit Workspace actions. Plain text still
// supports cursor movement, selection for editing and deliberate Paste.
class LocalTextView: NSTextView {
    func restrictEditingServices() {
        isRichText = false
        importsGraphics = false
        allowsUndo = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticTextCompletionEnabled = false
        isIncrementalSearchingEnabled = false
        usesFindBar = false
        usesFindPanel = false
        inlinePredictionType = .no
        if #available(macOS 15, *) {
            writingToolsBehavior = .none
            mathExpressionCompletionType = .no
        }
    }

    override func cut(_ sender: Any?) {}
    override func copy(_ sender: Any?) {}
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [] }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool { false }
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool { false }
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? { nil }
    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool { false }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func quickLook(with event: NSEvent) {}
    override func quickLookPreviewItems(_ sender: Any?) {}
    override func complete(_ sender: Any?) {}
    override func performFindPanelAction(_ sender: Any?) {}
    override func yank(_ sender: Any?) {}
    // Delete through a selection so line and word deletions bypass the
    // shared AppKit kill ring, which can outlive this editor.
    private func removeText(using extend: (Any?) -> Void) {
        guard isEditable else { return }
        if selectedRange().length == 0 { extend(nil) }
        if selectedRange().length > 0 { delete(nil) }
    }
    override func deleteWordBackward(_ sender: Any?) { removeText(using: moveWordBackwardAndModifySelection) }
    override func deleteWordForward(_ sender: Any?) { removeText(using: moveWordForwardAndModifySelection) }
    override func deleteToBeginningOfLine(_ sender: Any?) { removeText(using: moveToBeginningOfLineAndModifySelection) }
    override func deleteToEndOfLine(_ sender: Any?) { removeText(using: moveToEndOfLineAndModifySelection) }
    override func deleteToBeginningOfParagraph(_ sender: Any?) { removeText(using: moveToBeginningOfParagraphAndModifySelection) }
    override func deleteToEndOfParagraph(_ sender: Any?) { removeText(using: moveToEndOfParagraphAndModifySelection) }
    override func deleteToMark(_ sender: Any?) {}
}

// Empty single-line fields must fill their viewport for mouse hit testing.
private final class EntryScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard let field = documentView as? NSTextView, field.isHorizontallyResizable else { return }
        let minimum = NSSize(width: max(contentSize.width, 1), height: 22)
        if field.minSize != minimum { field.minSize = minimum }
        if field.frame.width < minimum.width { field.setFrameSize(minimum) }
    }
}

// Use plain text without macOS substitutions, spelling services or rich content.
struct PlainText: NSViewRepresentable {
    @Binding var value: String
    let label: String
    var mono = false
    var editable = true
    var limit = GPG.armorLimit
    var onFocus: (Bool) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var chat: ChatHooks? = nil
    var foreground: Color = .ink
    var singleLine = false
    var acceptsPublicKey = false

    static func allowsPaste(_ text: String, publicKey: Bool) -> Bool {
        guard text.contains("-----BEGIN") else { return true }
        let inspected = publicKey ? text.replacingOccurrences(of: "-----BEGIN PGP PUBLIC KEY BLOCK-----", with: "") : text
        return !ContentPolicy.containsKey(inspected)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var owner: PlainText
        init(_ owner: PlainText) { self.owner = owner }
        func textDidBeginEditing(_ notification: Notification) { owner.onFocus(true) }
        func textDidEndEditing(_ notification: Notification) { owner.onFocus(false) }
        func textDidChange(_ notification: Notification) {
            if let text = (notification.object as? NSTextView)?.string { owner.value = text }
        }
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool {
            guard let replacementString, !replacementString.isEmpty else { return true }
            if owner.singleLine && replacementString.rangeOfCharacter(from: .newlines) != nil { return false }
            guard PlainText.allowsPaste(replacementString, publicKey: owner.acceptsPublicKey) else {
                owner.onError(replacementString.contains("PUBLIC KEY") ?
                              "Use New Conversation to add a public key." : GPG.privateWarning)
                return false
            }
            if textView.string.utf8.count + replacementString.utf8.count > owner.limit {
                let after = (textView.string as NSString).replacingCharacters(in: affectedCharRange, with: replacementString)
                if after.utf8.count > owner.limit {
                    owner.onError(owner.limit == GPG.messageLimit ? "Your message exceeds 1 MB." : "This PGP block exceeds 2 MB.")
                    return false
                }
            }
            return true
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = EntryScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = !singleLine
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        let field = chat == nil ? LocalTextView(frame: .zero) : ChatTextView(frame: .zero)
        if let input = field as? ChatTextView {
            input.hooks = chat
            chat?.reference.editor = input
        }
        field.delegate = context.coordinator
        field.setAccessibilityLabel(label)
        field.isEditable = editable
        field.isSelectable = editable
        field.isFieldEditor = singleLine
        field.restrictEditingServices()
        field.drawsBackground = false
        field.textColor = NSColor(foreground)
        field.insertionPointColor = NSColor(Color.focus)
        field.font = mono ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 15)
        field.minSize = .zero
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        field.autoresizingMask = [.width]
        field.isVerticallyResizable = !singleLine
        field.isHorizontallyResizable = singleLine
        field.textContainer?.containerSize = NSSize(width: singleLine ? CGFloat.greatestFiniteMagnitude : 0,
                                                    height: CGFloat.greatestFiniteMagnitude)
        field.textContainer?.widthTracksTextView = !singleLine
        if singleLine {
            field.setFrameSize(NSSize(width: 1, height: 22))
            field.textContainer?.maximumNumberOfLines = 1
        }
        field.textContainer?.lineFragmentPadding = 0
        field.textContainerInset = NSSize(width: 2, height: 2)
        field.string = value
        scroll.documentView = field
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.owner = self
        guard let field = scroll.documentView as? NSTextView else { return }
        if let input = field as? ChatTextView { input.hooks = chat }
        if field.isEditable != editable {
            field.isEditable = editable
            field.isSelectable = editable
            if editable { (field as? ChatTextView)?.focusEditor() }
        }
        if field.string.utf8.elementsEqual(value.utf8) == false {
            field.undoManager?.removeAllActions(withTarget: field)
            field.string = value
            field.setSelectedRange(NSRange(location: 0, length: 0))
            field.scrollToBeginningOfDocument(nil)
        }
    }
    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        guard let text = nsView.documentView as? NSTextView else { return }
        (text as? ChatTextView)?.hooks = nil
        text.delegate = nil
        text.undoManager?.removeAllActions(withTarget: text)
        text.string = ""
    }
}

// Use the same restricted editor for names, addresses and searches.
struct LocalInput: View {
    @Binding var text: String
    let placeholder: String
    var label: String? = nil
    var onFocus: (Bool) -> Void = { _ in }
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        ZStack(alignment: .leading) {
            PlainText(value: $text, label: label ?? placeholder, editable: enabled, limit: 1024,
                      onFocus: onFocus, singleLine: true)
            if text.isEmpty {
                Text(placeholder).font(.system(size: 14)).lineLimit(1).foregroundStyle(Color.hint)
                    .padding(.horizontal, 2).allowsHitTesting(false).accessibilityHidden(true)
            }
        }.frame(height: 22)
    }
}

struct InputBox: View {
    @EnvironmentObject var model: Workspace
    @Binding var text: String
    let placeholder: String
    var example: String? = nil
    var mono = false
    var counter = false
    var problem = false
    var acceptsPublicKey = false
    @LocalState private var focused = false
    var body: some View {
        VStack(spacing: 3) {
            ZStack(alignment: .topLeading) {
                PlainText(value: $text, label: placeholder, mono: mono, editable: !model.busy,
                          limit: counter ? GPG.messageLimit : GPG.armorLimit,
                          onFocus: { focused = $0 }, onError: { model.notice = $0 },
                          acceptsPublicKey: acceptsPublicKey)
                if text.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(placeholder).font(.system(size: 14.5))
                        if let example { Text(example).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.hint) }
                    }.foregroundStyle(Color.hint).padding(2).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            if counter {
                Text("\(text.count.formatted()) \(text.count == 1 ? "character" : "characters")")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.hint)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(12).background(Color.well, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(
            problem ? Color.danger : (focused ? Color.focus : Color.controlLine), lineWidth: focused ? 1.5 : 1))
    }
}
