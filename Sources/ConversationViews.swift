import SwiftUI

struct HistoryPanel: View {
    @EnvironmentObject var model: Workspace
    @LocalState private var renaming = false
    @LocalState private var name = ""

    var body: some View {
        Group {
            if let item = model.currentThread {
                VStack(spacing: 0) {
                    header(item)
                    Hairline()
                    if model.selectedProfile == nil && !model.profiles.isEmpty {
                        HStack {
                            Label("No profile assigned", systemImage: "tray").font(.system(size: 13))
                            Spacer()
                            Menu("Assign to profile") {
                                ForEach(model.profiles) { owner in
                                    Button(owner.label + " · " + owner.shortID) { model.assignToProfile(item, owner) }
                                }
                            }.fixedSize().disabled(model.busy)
                        }.padding(.horizontal, 22).padding(.vertical, 10).background(Color.accentWash)
                    }
                    if item.count == 0 {
                        emptyThread(item)
                    } else {
                        transcript(item)
                    }
                    ChatComposer(item: item).id(item.id)
                }
                .sheet(isPresented: $renaming, onDismiss: { name = "" }) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Rename conversation").font(.system(size: 18, weight: .semibold))
                        LocalInput(text: $name, placeholder: "Name")
                            .padding(9).background(Color.well, in: RoundedRectangle(cornerRadius: 9))
                        HStack {
                            Button("Cancel") { renaming = false }.keyboardShortcut(.cancelAction)
                            Spacer()
                            Button("Save") {
                                guard !model.locked, model.currentThread?.id == item.id else { return }
                                model.rename(item, to: name)
                                renaming = false
                            }
                            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .keyboardShortcut(.defaultAction)
                        }
                    }.padding(22).frame(width: 370).foregroundStyle(Color.ink).background(Color.surface)
                }
            } else {
                VStack(alignment: .leading, spacing: 13) {
                    Text(model.conversations.isEmpty ? "Start a conversation" : "Select a message")
                        .font(.system(size: 31, weight: .heavy)).tracking(-1)
                    Text(model.conversations.isEmpty ?
                         "Add a public key to write your first encrypted message." :
                         "Pick a conversation from the list or start a new one.")
                        .font(.system(size: 16)).lineSpacing(3).foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { model.panel = .newChat } label: { Text("New conversation") }
                        .buttonStyle(PrimaryStyle()).frame(width: 178).padding(.top, 9).disabled(model.busy)
                    if model.profiles.isEmpty {
                        SmallButton("Create a PGP key", "key.horizontal") { model.panel = .createKey }
                    }
                }.frame(width: 346, alignment: .leading)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ item: Conversation) -> some View {
        HStack(spacing: 12) {
            if item.fingerprint.isEmpty { PixelAvatar(fingerprint: "", side: 42) }
            else { PortraitButton(item: item) }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(verbatim: item.displayName).font(.system(size: 17, weight: .bold)).tracking(-0.3)
                        .lineLimit(1).help(item.label)
                    if item.isVerified {
                        Button { model.reviewFingerprint(item) } label: { VerifiedSeal(contact: item) }
                            .buttonStyle(.plain).disabled(model.busy)
                            .accessibilityLabel("Verified fingerprint").help(item.verificationHelp)
                    }
                }
                Text(item.keyCaption).font(.system(size: 13)).foregroundStyle(Color.muted)
                    .help(item.fingerprint)
            }
            Spacer(minLength: 0)
            if item.isUnverifiedContact { VerificationButton(contact: item) }
            SigningControl()
            Menu {
                if !item.isOwn && !item.fingerprint.isEmpty {
                    Button(item.isVerified ? "Review fingerprint…" : "Verify key…") { model.reviewFingerprint(item) }
                }
                if !item.fingerprint.isEmpty {
                    Button("Copy fingerprint") { model.copyText(item.fingerprint) }
                }
                Button("Rename conversation…") { name = item.label; renaming = true }
                Divider()
                if !item.fingerprint.isEmpty && !item.isOwn {
                    Button("Open in Encrypt") { model.continueThread(item, mode: .encrypt) }
                }
                Button("Open in Decrypt") { model.continueThread(item, mode: .decrypt) }
                Divider()
                ConversationRemovalActions(thread: item)
            } label: {
                Image(systemName: "ellipsis.circle").imageScale(.large).font(.system(size: 22))
                    .frame(width: 34, height: 36).contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).controlSize(.large).fixedSize()
                .accessibilityLabel("Conversation actions").help("Conversation actions · \(item.count) messages")
                .disabled(model.busy)
        }.padding(.leading, 22).padding(.trailing, 17).frame(height: 62).padding(.top, 24)
    }

    private func emptyThread(_ item: Conversation) -> some View {
        VStack(spacing: 10) {
            PixelAvatar(fingerprint: item.fingerprint, side: 78).padding(.bottom, 6)
            Text(item.isOwn ? "Your inbox" : item.displayName)
                .font(.system(size: 23, weight: .bold)).tracking(-0.6).lineLimit(2)
            Text(item.isOwn ? "Paste a PGP message to decrypt it here." :
                    "Write a message below or paste an encrypted reply.")
                .font(.system(size: 15)).foregroundStyle(Color.muted)
        }.multilineTextAlignment(.center).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transcript(_ item: Conversation) -> some View {
        let rows = model.messages
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 13) {
                    if model.messages.count < item.count {
                        Button("Load earlier messages") { model.readEarlier() }.buttonStyle(.link)
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, message in
                        VStack(spacing: 0) {
                            if index == 0 || !Calendar.current.isDate(rows[index - 1].date, inSameDayAs: message.date) {
                                Text(day(message.date)).font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Color.muted).padding(.vertical, 18)
                            }
                            MessageLine(thread: item, message: message)
                        }.id(message.id)
                    }
                }.padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 16)
            }.defaultScrollAnchor(.bottom)
                .onChange(of: item.count) { previous, count in
                    if count > previous, let last = model.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
        }.id(item.id)
    }

    private func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .long, time: .omitted)
    }
}

private struct MessageLine: View {
    @EnvironmentObject var model: Workspace
    let thread: Conversation
    let message: SavedMessage
    @LocalState private var expanded = false
    @LocalState private var copied = false
    private var long: Bool { message.text.utf8.count > 1800 }
    var body: some View {
        HStack(spacing: 0) {
            if message.outgoing { Spacer(minLength: 82) }
            VStack(alignment: message.outgoing ? .trailing : .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 9) {
                    if expanded && long {
                        PlainText(value: .constant(message.text), label: "Saved message", editable: false,
                                  foreground: message.outgoing ? .white : .ink).frame(height: 240)
                    } else {
                        Text(verbatim: message.text.isEmpty ? "(Empty message)" :
                            (long ? String(message.text.prefix(480)) + "…" : message.text))
                            .font(.system(size: 15.5)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    }
                    if long {
                        Button { expanded.toggle() } label: {
                            Text(expanded ? "Show less" : "Read full message").fontWeight(.semibold).underline()
                        }.buttonStyle(.plain)
                    }
                }.foregroundStyle(message.outgoing ? Color.white : Color.ink)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(message.outgoing ? Color.outgoing : Color.incoming,
                                in: UnevenRoundedRectangle(topLeadingRadius: 21,
                                    bottomLeadingRadius: message.outgoing ? 21 : 5,
                                    bottomTrailingRadius: message.outgoing ? 5 : 21, topTrailingRadius: 21))
                    .overlay {
                        if #available(macOS 14.4, *) { MessageContextMenu(actions: actions) }
                    }
                HStack(spacing: 6) {
                    Text(message.date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                        .help(message.date.formatted(date: .complete, time: .standard))
                    SignatureSummary(outgoing: message.outgoing, signedBy: message.signedBy,
                                     signature: message.signature, contact: thread, compact: true)
                    if copied { Image(systemName: "checkmark").foregroundStyle(Color.success) }
                    Menu { actions } label: {
                        Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold))
                            .frame(width: 23, height: 19).contentShape(Rectangle())
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Message actions").help("Message actions").disabled(model.busy)
                }.font(.system(size: 11.5)).foregroundStyle(Color.muted).padding(.horizontal, 3)
            }.contextMenu { actions }
                .frame(maxWidth: 570, alignment: message.outgoing ? .trailing : .leading)
            if !message.outgoing { Spacer(minLength: 82) }
        }
    }
    @ViewBuilder private var actions: some View {
        Group {
            Button("Copy text") { announce(model.copyText(message.text, sensitive: true)) }
            Button("Copy PGP message") { announce(model.copyText(message.armor)) }
            if !message.outgoing && model.conversations.count > 1 {
                Menu("Move to conversation") {
                    ForEach(model.conversations.filter { $0.id != thread.id }) { target in
                        Button(target.label + "  " + target.shortID) { model.move(message, to: target.id) }
                    }
                }
            }
            Divider()
            Button(role: .destructive) {
                model.requestRemoval(message, in: thread)
            } label: {
                Label("Delete message…", systemImage: "trash")
            }.disabled(model.checkingKey)
        }.disabled(model.busy)
    }
    private func announce(_ ok: Bool) {
        copied = ok
        let indicator = $copied
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { indicator.wrappedValue = false }
    }
}

// Route secondary clicks on the expanded editor to the protected actions
// while keeping its scrolling behavior intact.
@available(macOS 14.4, *)
private struct MessageContextMenu<Actions: View>: NSViewRepresentable {
    let actions: Actions

    final class Surface: NSView {
        var actions: Actions?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .rightMouseDown ||
                  (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard let actions else { return nil }
            return NSHostingMenu(rootView: actions)
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.actions = actions }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.actions = nil }
}
