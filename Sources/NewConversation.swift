import SwiftUI

// Keep the key and validation state local to this sheet. Starting a chat can
// then leave both the current conversation and the standalone editors intact.
struct NewConversation: View {
    @EnvironmentObject var model: Workspace
    let open: (UUID, Bool) -> Void
    @LocalState private var armor = ""
    @LocalState private var errorText: String?
    @LocalState private var checking = false
    @LocalState private var operation: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("New conversation").font(.system(size: 23, weight: .bold)).tracking(-0.5)
                Spacer()
                IconControl(title: "Cancel", icon: "xmark", size: 15, side: 30) { model.panel = nil }
                    .keyboardShortcut(.cancelAction)
            }
            if let profile = model.profile {
                HStack(spacing: 9) {
                    PixelAvatar(fingerprint: profile.fingerprint, side: 30)
                    Text(profile.displayName).fontWeight(.medium).lineLimit(1)
                    Text(profile.shortID).foregroundStyle(Color.muted).fontDesign(.monospaced)
                }.font(.system(size: 13))
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Recipient’s public key").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    SmallButton("Paste", "doc.on.clipboard") {
                        guard let text = model.clipboard.string(forType: .string), !text.isEmpty else {
                            errorText = "Copy a public key first."
                            return
                        }
                        setKey(text)
                    }
                }.disabled(checking)
                ZStack(alignment: .topLeading) {
                    PlainText(value: $armor, label: "New contact public key", mono: true, editable: !checking,
                              onError: { errorText = $0 }, acceptsPublicKey: true)
                    if armor.isEmpty {
                        Text("-----BEGIN PGP PUBLIC KEY BLOCK-----")
                            .font(.system(size: 13, design: .monospaced)).foregroundStyle(Color.hint)
                            .padding(2).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }.padding(12).frame(height: 150).background(Color.well, in: RoundedRectangle(cornerRadius: 14))
                    .onChange(of: armor) { _,_ in errorText = nil }
            }
            Text(errorText ?? "Check the full fingerprint with your contact. Keyfold forgets the pasted key when you lock. To verify signed replies, add the public key to GPG.")
                .font(.system(size: 13)).foregroundStyle(errorText == nil ? Color.muted : Color.danger)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: start) {
                Text(checking ? "Checking key…" : "Open chat")
            }.buttonStyle(PrimaryStyle()).disabled(checking || armor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(25).frame(width: 492).foregroundStyle(Color.ink).background(Color.canvas)
            .onDisappear { operation?.cancel(); operation = nil; armor = "" }
    }

    private func setKey(_ value: String) {
        if !PlainText.allowsPaste(value, publicKey: true) { errorText = GPG.privateWarning }
        else if value.utf8.count > GPG.armorLimit { errorText = "This PGP block exceeds 2 MB." }
        else { armor = value; errorText = nil }
    }

    private func start() {
        guard !checking else { return }
        let engine = model.engine, session = model.session, owner = model.selectedProfile, keyText = armor
        checking = true
        errorText = nil
        operation = Task {
            defer { checking = false }
            do {
                let key = try await Task.detached { try engine.inspect(publicKey: keyText) }.value
                guard !Task.isCancelled, session == model.session, !model.locked, model.panel == .newChat else { return }
                guard owner == model.selectedProfile else { throw AppIssue("The active profile changed. Check your profile and try again.") }
                guard let saved = model.remember(key, armor: keyText) else {
                    throw AppIssue(model.historyError ?? "Couldn’t open this conversation. Unlock Keyfold and try again.")
                }
                open(saved.id, saved.created)
            } catch {
                guard !Task.isCancelled, session == model.session, !model.locked, model.panel == .newChat else { return }
                errorText = error.localizedDescription
            }
        }
    }
}
