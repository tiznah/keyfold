import SwiftUI
import AppKit

@MainActor final class ChatReference {
    weak var editor: ChatTextView?
}

struct ChatHooks {
    let reference: ChatReference
    let submit: () -> Void
    let paste: () -> String?
    let resize: (CGFloat) -> Void
}

// Local to the inline composer. Standalone Encrypt and Decrypt editors keep
// normal macOS Return and Paste behavior.
final class ChatTextView: LocalTextView {
    var hooks: ChatHooks?
    private var previousHeight: CGFloat = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { focusEditor() }
    }
    func focusEditor() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditable, let window = self.window, window.attachedSheet == nil else { return }
            window.makeFirstResponder(self)
        }
    }
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76) && !hasMarkedText() {
            guard isEditable else { return }
            if !event.modifierFlags.intersection([.shift,.option]).isEmpty {
                super.insertNewline(nil)
            } else if !event.isARepeat {
                insertNewline(nil)
            }
            return
        }
        super.keyDown(with: event)
    }
    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return }
        if hasMarkedText() { super.insertNewline(sender) }
        else { hooks?.submit() }
    }
    override func paste(_ sender: Any?) {
        guard isEditable, let ordinary = hooks?.paste() else { return }
        insertText(ordinary, replacementRange: selectedRange())
    }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let height = min(98, max(24, ceil(newSize.height)))
        guard height != previousHeight else { return }
        previousHeight = height
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil, self.previousHeight == height else { return }
            self.hooks?.resize(height)
        }
    }
}

struct ChatComposer: View {
    @EnvironmentObject private var model: Workspace
    let item: Conversation
    private var reference: ChatReference { model.chatReference }
    @LocalState private var height: CGFloat = 24
    @LocalState private var focused = false
    private var text: String { model.chatDrafts[item.id] ?? "" }
    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canSend: Bool { !model.busy && hasText && model.chatDestination(for: item) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if item.isOwn || item.fingerprint.isEmpty { recipientPicker }
            HStack(alignment: .center, spacing: 8) {
                Button {
                    reference.editor?.focusEditor()
                    reference.editor?.paste(nil)
                } label: {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.blueInk).frame(width: 34, height: 34).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.busy).help("Paste text or decrypt a PGP reply  ⌘V")
                    .accessibilityLabel("Paste into chat")
                ZStack(alignment: .topLeading) {
                    PlainText(value: Binding(get: { text }, set: { model.setChatDraft($0, in: item.id) }),
                              label: "Chat message", editable: !model.busy, limit: GPG.messageLimit,
                              onFocus: { focused = $0 }, onError: { model.reportChat(.failure($0)) },
                              chat: ChatHooks(reference: reference,
                                              submit: { model.sendChat(in: item) },
                                              paste: { model.chatPaste(in: item) },
                                              resize: { height = text.isEmpty ? 24 : $0 }))
                    if text.isEmpty {
                        Text("Write a message or paste a PGP reply")
                            .font(.system(size: 15)).foregroundStyle(Color.hint).lineLimit(1)
                            .padding(.top, 2).padding(.leading, 2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }.frame(height: height)
                Button { model.sendChat(in: item) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold)).foregroundStyle(Color.white)
                        .frame(width: 34, height: 34)
                        .background(canSend ? Color.blueFill : Color.blueFill.opacity(0.46), in: Circle())
                }.buttonStyle(.plain).disabled(!canSend)
                    .help("Encrypt and copy  ↩").accessibilityLabel("Encrypt and copy")
            }
            .padding(.leading, 9).padding(.trailing, 9).padding(.vertical, 9)
            .background(Color.well, in: RoundedRectangle(cornerRadius: 26))
            .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(focused ? Color.controlLine : .clear))
            HStack(spacing: 7) {
                switch model.chatFeedback {
                case .working(let status):
                    ProgressView().controlSize(.mini)
                    Text(status)
                case .success(let status):
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.success)
                    Text(status).foregroundStyle(Color.success)
                case .failure(let problem):
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.danger)
                    Text(problem).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { model.chatFeedback = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                case nil:
                    Spacer(minLength: 0)
                    Text("Enter to encrypt and copy").font(.system(size: 11.5))
                    Spacer(minLength: 0)
                }
            }.font(.system(size: 12.5)).foregroundStyle(Color.muted).padding(.horizontal, 3).frame(minHeight: 17)
        }.padding(.horizontal, 22).padding(.top, 3).padding(.bottom, 10)
            .onChange(of: text.isEmpty) { _, empty in if empty { height = 24 } }
    }

    private var recipientPicker: some View {
        HStack(spacing: 6) {
            Text("Encrypt to").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.muted)
            Menu {
                if item.isOwn {
                    Button("Myself · " + item.shortID) { model.chatRecipients[item.id] = nil }
                }
                ForEach(model.contacts) { contact in
                    Button(contact.label + " · " + contact.shortID) {
                        model.chatRecipients[item.id] = contact.id
                        model.chatFeedback = nil
                    }
                }
            } label: {
                if let to = model.chatDestination(for: item) {
                    Text((to.isOwn ? "Myself" : to.label) + " · " + to.shortID).lineLimit(1)
                } else { Text("Choose recipient") }
            }.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320, alignment: .leading).disabled(model.busy)
            Spacer(minLength: 0)
            if let recipient = model.chatDestination(for: item), recipient.isUnverifiedContact {
                VerificationButton(contact: recipient)
            }
            if model.contacts.isEmpty {
                SmallButton("Add contact", "person.badge.plus") { model.panel = .newChat }.disabled(model.busy)
            }
        }
    }
}
