import SwiftUI

struct ProfilePicker: View {
    @EnvironmentObject var model: Workspace
    var compact = false
    @LocalState private var showing = false
    @LocalState private var over = false

    var body: some View {
        if model.profiles.isEmpty {
            if compact {
                IconControl(title: "My keys", icon: "person.crop.circle", size: 26, side: 44) { model.panel = .identity }
            } else {
                HStack {
                    SmallButton("My keys", "key") { model.panel = .identity }
                    Spacer()
                    SmallButton("Create key", "plus", filled: true) { model.panel = .createKey }
                }.padding(.horizontal, 7)
            }
        } else {
            let item = model.profile
            Button { showing.toggle() } label: {
                HStack(spacing: 11) {
                    PixelAvatar(fingerprint: item?.fingerprint ?? "", side: compact ? 36 : 40)
                    if !compact {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item?.displayName ?? "Unassigned").font(.system(size: 15, weight: .semibold))
                                .lineLimit(1).truncationMode(.tail)
                            Text(item?.keyCaption ?? "No active key").font(.system(size: 13))
                                .foregroundStyle(Color.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color.muted)
                    }
                }.padding(.leading, compact ? 4 : 8).padding(.trailing, compact ? 4 : 12)
                    .frame(height: compact ? 44 : 60)
                    .background(over || showing ? Color.elevated : .clear, in: RoundedRectangle(cornerRadius: compact ? 22 : 16))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(model.busy || model.openingHistory)
                .accessibilityLabel("Switch profile").accessibilityValue(item?.label ?? "Unassigned")
                .help("Switch profile" + (item.map { "\n" + $0.label + "\n" + $0.fingerprint } ?? ""))
                .onHover { over = $0 }
                .popover(isPresented: $showing, arrowEdge: compact ? .trailing : .top) {
                    ProfileMenu { showing = false }.environmentObject(model)
                }
                .onChange(of: showing) { _, value in
                    if !value && model.browsing { model.chatReference.editor?.focusEditor() }
                }
        }
    }
}

struct ProfileMenu: View {
    @EnvironmentObject var model: Workspace
    var dismiss: () -> Void
    @LocalState private var hovered: String?
    @LocalState private var copying = false
    @LocalState private var copied = false
    @LocalState private var issue: String?
    var body: some View {
        let count = model.profiles.count + (model.hasUnassigned ? 1 : 0)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Switch profile").font(.system(size: 16, weight: .semibold))
                Spacer()
                if model.scanning { ProgressView().controlSize(.small) }
                else {
                    SmallButton("", "arrow.clockwise") { model.refreshKeys() }
                        .help("Refresh keys").accessibilityLabel("Refresh keys")
                }
            }.padding(.horizontal, 16).padding(.vertical, 13)
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(model.profiles) { profile in row(profile) }
                    if model.hasUnassigned { row(nil) }
                }.padding(.horizontal, 8)
            }.frame(height: min(310, CGFloat(max(1, count) * 62 - 4)))
                .disabled(copying || model.busy)
            Divider().padding(.top, 10)
            VStack(alignment: .leading, spacing: 7) {
                if model.profile?.isHiddenInbox == true {
                    SmallButton("Reopen inbox", "tray") { dismiss(); model.reopenInbox() }
                }
                if let active = model.profile, model.installedProfiles.contains(active.fingerprint) {
                    SmallButton(copying ? "Copying…" : (copied ? "Copied public key" : "Copy this profile’s public key"),
                                copied ? "checkmark" : "doc.on.doc") { copyKey(active.fingerprint) }.disabled(copying)
                }
                if let issue { Text(issue).font(.system(size: 12)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    SmallButton("My keys", "key") { dismiss(); model.panel = .identity }
                    Spacer()
                    SmallButton("Create key", "plus", filled: true) { dismiss(); model.panel = .createKey }
                }
            }.padding(12).disabled(copying)
        }.frame(width: 330).background(Color.surface).foregroundStyle(Color.ink)
    }
    private func row(_ profile: Conversation?) -> some View {
        let key = profile?.fingerprint
        let chosen = key == model.selectedProfile
        let count = model.countChats(for: key)
        let missing = key.map { !model.installedProfiles.contains($0) } == true
        return Button {
            model.selectProfile(key)
            dismiss()
        } label: {
            HStack(spacing: 11) {
                PixelAvatar(fingerprint: key ?? "", side: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text(profile?.displayName ?? "Unassigned").lineLimit(1).truncationMode(.middle)
                        .font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 6) {
                        if let profile {
                            Text(profile.shortID).font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            Text("·")
                        }
                        Text(missing ? "Key unavailable" : "\(count) " + (count == 1 ? "chat" : "chats"))
                    }.font(.system(size: 12)).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 2)
                if chosen { Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(Color.blueFill) }
            }.padding(.horizontal, 11).frame(height: 58).frame(maxWidth: .infinity)
                .background(chosen ? Color.selectedRow : (hovered == (key ?? "") ? Color.elevated : Color.surface),
                            in: RoundedRectangle(cornerRadius: 11)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
            .onHover { hovered = $0 ? (key ?? "") : nil }
            .help(profile.map { $0.label + "\n" + $0.fingerprint } ?? "Older chats without a profile")
    }
    private func copyKey(_ fingerprint: String) {
        let gpg = model.engine
        copying = true
        issue = nil
        let token = model.session
        Task {
            defer { copying = false }
            do {
                let armor = try await Task.detached { try gpg.export(fingerprint: fingerprint) }.value
                guard !model.locked, model.session == token else { return }
                guard model.selectedProfile == fingerprint else { return }
                guard model.copyText(armor) else { throw AppIssue("The clipboard is unavailable.") }
                copied = true
            } catch { issue = error.localizedDescription }
        }
    }
}
