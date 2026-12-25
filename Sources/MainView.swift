import SwiftUI

struct KeyfoldRoot: View {
    @ObservedObject var model: Workspace

    var body: some View {
        Group {
            if model.locked { LockView() }
            else { MainView() }
        }
        .environmentObject(model)
        .ignoresSafeArea()
    }
}

struct MainView: View {
    @LocalState private var newContactID: UUID?
    @EnvironmentObject var model: Workspace
    var body: some View {
        GeometryReader { geometry in
            let showList = model.sidebarVisible && (model.browsing || geometry.size.width >= 1200)
            let width = min(382, max(292, floor(geometry.size.width * 0.27)))
            HStack(spacing: 0) {
                NavigationRail(showList: showList, canExpand: model.browsing || geometry.size.width >= 1200)
                Hairline(vertical: true)
                if showList {
                    ConversationList().id(model.selectedProfile).frame(width: width)
                    Hairline(vertical: true)
                }
                VStack(spacing: 0) {
                    if let issue = model.historyError ?? model.keySyncError {
                        HStack(spacing: 9) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text((model.historyError == nil ? "Key refresh failed. " : "History needs attention. ") + issue)
                                .font(.system(size: 13)).lineLimit(3)
                            Spacer()
                            Button("Retry") {
                                if model.historyError != nil { model.beginHistory() }
                                else { model.refreshKeys() }
                            }
                        }.foregroundStyle(Color.danger).padding(.horizontal, 20).padding(.top, 34)
                    }
                    if model.browsing { HistoryPanel() }
                    else { editors }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(Color.ink)
        .background(Color.canvas.ignoresSafeArea())
        .sheet(item: $model.review, onDismiss: { model.chatReference.editor?.focusEditor() }) { contact in
            VerificationSheet(contact: contact).environmentObject(model)
        }
        .sheet(item: $model.pendingRemoval) { request in
            ConversationRemovalSheet(request: request).environmentObject(model)
        }
        .sheet(item: $model.panel, onDismiss: {
            guard let id = newContactID else { return }
            newContactID = nil
            guard !model.locked, model.currentThread?.id == id,
                  let contact = model.contacts.first(where: { $0.id == id }), !contact.isVerified else { return }
            model.reviewFingerprint(contact)
        }) { panel in
            Group {
                if panel == .newChat {
                    NewConversation { id, created in
                        newContactID = created ? id : nil
                        model.sidebarVisible = true
                        model.viewHistory(id)
                        model.panel = nil
                    }
                } else if panel == .settings { SettingsPanel() }
                else if panel == .createKey { CreateKeyPanel() }
                else if panel == .help { HelpPanel() }
                else { KeysPanel(own: panel == .identity) }
            }.environmentObject(model)
        }
        
        .ignoresSafeArea()
    }
    private var editors: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(model.mode.rawValue).font(.system(size: 23, weight: .bold)).tracking(-0.6)
                Spacer()
                if model.encrypting { SigningControl() }
                SmallButton("Clear inputs", "eraser") { model.clear() }
                    .disabled(model.empty || model.busy)
                    .help("Clear both editors, chat drafts and the last Keyfold copy  ⇧⌘K")
            }.padding(.horizontal, 24).frame(height: 62).padding(.top, 24)
            Hairline()
            HStack(spacing: 0) {
                Composer().frame(maxWidth: .infinity, maxHeight: .infinity)
                Hairline(vertical: true)
                OutputPanel().frame(maxWidth: .infinity, maxHeight: .infinity)
            }.id(model.resetID)
        }
    }
}

struct SigningControl: View {
    @EnvironmentObject var model: Workspace
    var body: some View {
        IconControl(title: model.signOutgoing ? "Signing on · Click to stop signing" :
                    "Signing off · Click to sign with your profile key", icon: "signature",
                    size: 16, active: model.signOutgoing) { model.signOutgoing.toggle() }
            .accessibilityValue(model.signOutgoing ? "Signing on" : "Signing off")
            .disabled(model.busy)
    }
}

private struct NavigationRail: View {
    @EnvironmentObject var model: Workspace
    let showList: Bool
    let canExpand: Bool

    var body: some View {
        VStack(spacing: 0) {
            Mark(size: 32).foregroundStyle(Color.ink).frame(height: 62).padding(.top, 24)
                .help("Keyfold")
            VStack(spacing: 9) {
                rail("Messages  ⌘3", "bubble.left.and.bubble.right", model.browsing) {
                    model.sidebarVisible = true
                    if !model.browsing { model.viewHistory() }
                }
                rail("Encrypt  ⌘1", "lock", !model.browsing && model.encrypting) { model.switchTo(.encrypt) }
                rail("Decrypt  ⌘2", "lock.open", !model.browsing && !model.encrypting) { model.switchTo(.decrypt) }
                rail("My keys  ⌘K", "key.horizontal", false) { model.panel = .identity }
                if canExpand {
                    IconControl(title: showList ? "Hide conversations" : "Show conversations",
                                icon: "sidebar.left", size: 20, side: 44) { model.sidebarVisible.toggle() }
                }
            }.padding(.top, 13).disabled(model.busy)
            Spacer(minLength: 8)
            VStack(spacing: 5) {
                if !showList { ProfilePicker(compact: true) }
                let alert = model.legacyAgent != nil || model.oldVersion || model.version == "Unavailable"
                IconControl(title: alert ? "Review GPG · " + model.version : "Help · GnuPG " + model.version,
                            icon: alert ? "exclamationmark.triangle" : "questionmark.circle", size: 21, side: 44,
                            active: alert) { model.panel = model.legacyAgent != nil ? .settings : .help }
                IconControl(title: "Settings  ⌘,", icon: "gearshape", size: 21, side: 44) {
                    model.panel = .settings
                }.disabled(model.busy)
                IconControl(title: model.temporarySession ? "Lock and discard temporary chats  ⌘L" : "Lock Keyfold  ⌘L", icon: model.temporarySession ? "clock.badge.xmark" : "lock.shield", size: 21, side: 44) { model.lock() }
            }.padding(.bottom, 17)
        }.frame(width: 76)
    }
    private func rail(_ name: String, _ icon: String, _ active: Bool, _ action: @escaping () -> Void) -> some View {
        IconControl(title: name, icon: icon + (active ? ".fill" : ""), size: 22,
                    side: 44, active: active, action: action)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct Composer: View {
    @EnvironmentObject var model: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.encrypting {
                publicKey
                HStack {
                    title("Message")
                    Spacer()
                    SmallButton("Paste", "doc.on.clipboard") { model.paste(\.draft) }
                }.padding(.bottom, 8)
                InputBox(text: $model.draft, placeholder: "Write your message here…", counter: true)
                    .id("draft")
            } else {
                HStack(spacing: 12) {
                    title("Save to")
                    Menu {
                        Button("My receiving key") { model.filingID = nil }
                        if !model.contacts.isEmpty { Divider() }
                        ForEach(model.contacts) { item in
                            Button(item.label + "  " + item.shortID) { model.filingID = item.id }
                        }
                    } label: {
                        Text(model.contacts.first(where: { $0.id == model.filingID })?.label ?? "My receiving key")
                            .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                    }.controlSize(.large).disabled(model.busy)
                }.padding(.bottom, 13)
                HStack {
                    title("Encrypted message")
                    Spacer()
                    SmallButton("Paste", "doc.on.clipboard") { model.paste(\.incoming) }
                }.padding(.bottom, 8)
                InputBox(text: $model.incoming, placeholder: "Paste the complete PGP message…",
                         example: "-----BEGIN PGP MESSAGE-----", mono: true).id("incoming")
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "key").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.blueInk)
                    Text(model.filingID == nil ? "Replies are saved to this profile’s inbox. If another key opens the message, switch profiles." :
                         "Signed replies need this contact’s public key in GPG. Anyone can send an unsigned message.")
                        .font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 16)
            }
            if let notice = model.notice {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.circle.fill")
                    Text(notice).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { model.notice = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss")
                }.font(.system(size: 13)).foregroundStyle(Color.danger).padding(.top, 12)
            }
            Button { model.submit() } label: {
                HStack(spacing: 9) {
                    if model.busy { ProgressView().controlSize(.small).tint(.white) }
                    else { Image(systemName: model.mode.symbol).font(.system(size: 14)) }
                    Text(model.busy ? (model.encrypting ? "Encrypting…" : "Decrypting…") : model.mode.rawValue + " message")
                }.frame(maxWidth: .infinity).overlay(alignment: .trailing) {
                    HStack(spacing: 3) {
                        Image(systemName: "command")
                        Image(systemName: "return")
                    }.font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 4)
                        .background(.white.opacity(0.15), in: RoundedRectangle(cornerRadius: 5)).padding(.trailing, 14)
                }
            }.buttonStyle(PrimaryStyle()).disabled(model.busy || model.openingHistory || (model.encrypting && model.checkingKey)).padding(.top, 18)
        }.padding(21)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: 16, weight: .semibold)).fixedSize()
    }

    private var publicKey: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                title("Public key")
                Spacer(minLength: 2)
                if model.recipient != nil {
                    SmallButton("Change", "arrow.triangle.2.circlepath") { model.keyText = "" }
                } else {
                    SmallButton("Choose key", "key") { model.panel = .recipients }
                        .help("Choose a key from your local GPG keyring")
                    SmallButton("Paste", "doc.on.clipboard") { model.paste(\.keyText) }
                }
            }.disabled(model.busy)
            if let key = model.recipient {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 7) {
                        PixelAvatar(fingerprint: key.fingerprint, side: 24)
                        Text(key.label).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    }.help(key.label)
                    Text(key.grouped).font(.system(size: 12, weight: .medium, design: .monospaced))
                        .lineLimit(2).minimumScaleFactor(0.86)
                    if let contact = model.composeThread, !contact.isOwn {
                        VerificationButton(contact: contact)
                    } else {
                        Text(model.composeThread?.isOwn == true ? "Your own key" : "Open history to verify this key.")
                            .font(.system(size: 12.5)).foregroundStyle(Color.muted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background(Color.well, in: RoundedRectangle(cornerRadius: 11))
                    .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color.line))
            } else {
                InputBox(text: $model.keyText, placeholder: "Paste a PGP public key…",
                         example: "-----BEGIN PGP PUBLIC KEY BLOCK-----", mono: true, problem: model.keyProblem != nil,
                         acceptsPublicKey: true)
                    .frame(height: 106)
                    .overlay(alignment: .bottomTrailing) {
                        if model.checkingKey { ProgressView().controlSize(.small).padding(9) }
                    }
                if let issue = model.keyProblem {
                    HStack(alignment: .top, spacing: 6) {
                        Text(issue).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Clear") { model.keyText = "" }.buttonStyle(.plain).underline()
                    }.font(.system(size: 12.5)).foregroundStyle(Color.danger)
                }
            }
        }.padding(.bottom, 17)
    }
}

private struct OutputPanel: View {
    @EnvironmentObject var model: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(model.encrypting ? "Encrypted message" : "Decrypted message")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                SmallButton(model.copied ? "Copied" : "Copy", model.copied ? "checkmark" : "doc.on.doc", filled: true) {
                    model.copyResult()
                }.disabled(model.result == nil)
            }
            if let value = model.result {
                PlainText(value: .constant(value), label: model.encrypting ? "Encrypted output" : "Decrypted output",
                          mono: model.encrypting, editable: false)
                    .id(model.mode).padding(.vertical, 18)
                Divider()
                HStack(spacing: 7) {
                    if let id = model.resultThread, let item = model.conversations.first(where: { $0.id == id }) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.success)
                        Text("Saved in " + item.label).font(.system(size: 13)).foregroundStyle(Color.muted)
                            .lineLimit(1).help(item.label)
                        Spacer(minLength: 0)
                        SmallButton("View", "bubble.left") { model.viewHistory(id) }
                    } else {
                        Text("Not saved to history").font(.system(size: 13)).foregroundStyle(Color.danger)
                    }
                }.padding(.top, 11)
                SignatureSummary(outgoing: model.encrypting, signedBy: model.signedBy, signature: model.incomingSignature,
                                 contact: model.conversations.first { $0.id == model.resultThread }).padding(.top, 5)
            } else {
                Spacer(minLength: 0)
                VStack(spacing: 12) {
                    Image(systemName: model.encrypting ? "lock.doc" : "doc.plaintext")
                        .font(.system(size: 33, weight: .light)).foregroundStyle(Color.muted)
                    Text(model.encrypting ? "Encrypted text will appear here" : "Decrypted text will appear here")
                        .font(.system(size: 14)).foregroundStyle(Color.muted)
                }.frame(maxWidth: .infinity).multilineTextAlignment(.center).padding(.bottom, 35)
                Spacer(minLength: 0)
            }
        }.padding(21)
    }
}
