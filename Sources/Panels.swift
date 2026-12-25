import SwiftUI

struct KeysPanel: View {
    @EnvironmentObject var model: Workspace
    let own: Bool
    @LocalState private var keys: [KeyInfo] = []
    @LocalState private var loading = false
    @LocalState private var exporting: String?
    @LocalState private var copied: String?
    @LocalState private var filter = ""
    @LocalState private var issue: String?
    private var filtered: [KeyInfo] {
        if filter.isEmpty { return keys }
        return keys.filter { $0.label.localizedCaseInsensitiveContains(filter) ||
            $0.fingerprint.localizedCaseInsensitiveContains(filter.replacingOccurrences(of: " ", with: "")) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(own ? "My keys" : "Choose a recipient").font(.system(size: 22, weight: .semibold))
                Spacer()
                if own {
                    SmallButton("Create key", "plus", filled: true) { model.panel = .createKey }
                        .disabled(exporting != nil || model.busy)
                }
                SmallButton("Refresh", "arrow.clockwise") { refresh() }
                    .disabled(loading || exporting != nil)
            }
            Text(own ? "Share your public key so others can encrypt messages for you. Private keys stay in GPG."
                     : "Select an encryption key from your local GPG keyring. Check the full fingerprint with your recipient.")
                .font(.system(size: 14)).lineSpacing(2).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
                LocalInput(text: $filter, placeholder: "Search by name, email, or fingerprint")
            }.padding(11).background(Color.surface, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.line))
            Group {
                if loading { ProgressView().controlSize(.small) }
                else if filtered.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "key").font(.system(size: 28)).foregroundStyle(Color.blueFill)
                        Text(!filter.isEmpty ? "No matching keys" : "No usable encryption keys").font(.system(size: 16, weight: .semibold))
                        if filter.isEmpty {
                            Text(own ? "Choose Create key above, or import one in GPG Keychain\nand return here to refresh the list."
                                 : "Paste a public key into the Encrypt editor.\nKeyfold forgets pasted keys when you lock.")
                                .foregroundStyle(Color.muted).multilineTextAlignment(.center).lineSpacing(2)
                        }
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(filtered) { key in
                                HStack(spacing: 12) {
                                    PixelAvatar(fingerprint: key.fingerprint, side: 48)
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 5) {
                                            Text(key.label).font(.system(size: 14, weight: .semibold))
                                                .lineLimit(1).truncationMode(.middle).help(key.label)
                                            if !own, let checked = model.contacts.first(where: { $0.fingerprint == key.fingerprint && $0.isVerified }) {
                                                VerifiedSeal(contact: checked)
                                            }
                                        }
                                        Text(key.grouped).font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(Color.muted)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    if exporting == key.id { ProgressView().controlSize(.small) }
                                    else {
                                        let done = copied == key.id
                                        SmallButton(own ? (done ? "Copied" : "Copy public key") : "Use key",
                                                    own ? (done ? "checkmark" : "doc.on.doc") : "arrow.right", filled: true) { choose(key) }
                                            .disabled(exporting != nil)
                                    }
                                }.padding(.horizontal, 15).padding(.vertical, 14)
                                Divider()
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, minHeight: 245, maxHeight: 245)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.line))
            if let issue { Text(issue).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Done") { model.panel = nil }.keyboardShortcut(.cancelAction).controlSize(.large)
                    .buttonStyle(.borderedProminent).tint(Color.blueFill)
            }
        }.padding(26).frame(width: 634).background(Color.canvas).foregroundStyle(Color.ink)
            .onAppear { refresh() }
    }
    private func refresh() {
        if own { model.refreshKeys() }
        let gpg = model.engine, personal = own, token = model.session
        loading = true
        copied = nil
        issue = nil
        Task {
            defer { loading = false }
            do {
                let result = try await Task.detached { try personal ? gpg.ownKeys() : gpg.recipients() }.value
                guard !model.locked, model.session == token, model.panel == (own ? .identity : .recipients) else { return }
                keys = result
            } catch {
                guard !model.locked, model.session == token, model.panel == (own ? .identity : .recipients) else { return }
                issue = error.localizedDescription
            }
        }
    }
    private func choose(_ key: KeyInfo) {
        let gpg = model.engine
        issue = nil
        exporting = key.id
        let token = model.session
        Task {
            defer { exporting = nil }
            do {
                let text = try await Task.detached { try gpg.export(fingerprint: key.fingerprint) }.value
                guard !model.locked, model.session == token else { return }
                guard model.panel == (own ? .identity : .recipients) else { return }
                if own {
                    guard model.copyText(text) else { throw AppIssue("The clipboard is unavailable.") }
                    copied = key.id
                } else {
                    model.keyText = text
                    model.panel = nil
                }
            } catch {
                guard !model.locked, model.session == token, model.panel == (own ? .identity : .recipients) else { return }
                issue = error.localizedDescription
            }
        }
    }
}

struct HelpPanel: View {
    @EnvironmentObject var model: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Mark(size: 34).foregroundStyle(Color.blueFill)
                Text("Using Keyfold").font(.system(size: 22, weight: .semibold))
                Spacer()
                Text("GnuPG \(model.version)").foregroundStyle(Color.muted)
            }
            helpLine("lock", "Encrypt and copy",
                     "Choose Verify later to chat now. Click Unverified key to compare fingerprints. The blue check means you confirmed a match. Enter encrypts and copies. Shift + Enter adds a line.")
            helpLine("lock.open", "Paste an encrypted reply",
                     "Create a profile key or use an existing GPG key. Paste into the matching chat. Signed messages require the sender’s public key in your local GPG keyring. Anyone can send an unsigned reply.")
            helpLine("person.crop.circle", "Switch profiles",
                     "Use your avatar to see chats for one key. Profiles share a local password-encrypted archive if you choose to save history. Press ⌘L to lock and discard temporary chats and drafts.")
            if model.oldVersion || model.version == "Unavailable" {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.oldVersion ? "This GnuPG release is past public support. Update GnuPG before using sensitive messages." :
                              "Check your Keyfold installation and reopen the app.")
                    }.fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(13)
                    .background(Color.warningWash, in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                Spacer()
                Button("Done") { model.panel = nil }.keyboardShortcut(.cancelAction).controlSize(.large)
                    .buttonStyle(.borderedProminent).tint(Color.blueFill)
            }
        }.padding(27).frame(width: 555).foregroundStyle(Color.ink).background(Color.surface)
    }
    private func helpLine(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.blueInk).frame(width: 22)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(text).font(.system(size: 13.5)).lineSpacing(2).foregroundStyle(Color.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
