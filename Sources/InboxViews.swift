import SwiftUI

struct ConversationList: View {
    @EnvironmentObject var model: Workspace
    @LocalState private var query = ""
    @LocalState private var searching = false

    private var matches: [Conversation] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = term.replacingOccurrences(of: " ", with: "")
        return model.conversations.filter {
            term.isEmpty || $0.label.localizedCaseInsensitiveContains(term) ||
            $0.fingerprint.localizedCaseInsensitiveContains(key)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Text("Messages").font(.system(size: 24, weight: .bold)).tracking(-0.8)
                Spacer(minLength: 0)
                if model.temporarySession {
                    Text("Temporary").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
                        .help("These chats are held in memory until you lock or quit.")
                }
                if model.scanning || model.openingHistory { ProgressView().controlSize(.small) }
                Menu {
                    Toggle("Show message previews", isOn: $model.showMessagePreviews)
                    Button("Refresh keys and history") { model.refreshKeys() }
                        .disabled(model.scanning)
                    Button("Create key…") { model.panel = .createKey }
                    Divider()
                    Button("Clear inputs") { model.clear() }.disabled(model.empty)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 18, weight: .bold))
                        .frame(width: 30, height: 34).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Message list options").help("Message list options")
                IconControl(title: "New conversation  ⌘N", icon: "square.and.pencil",
                            size: 19, side: 34) { model.panel = .newChat }
            }.padding(.leading, 20).padding(.trailing, 12).frame(height: 62).padding(.top, 24)
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium))
                    .foregroundStyle(searching ? Color.blueFill : Color.hint)
                LocalInput(text: $query, placeholder: "Search conversations",
                           label: "Search conversations by name, email or fingerprint",
                           onFocus: { searching = $0 })
                    .onExitCommand { query = ""; searching = false }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted)
                    }.buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(.horizontal, 15).frame(height: 40)
                .background(searching ? Color.canvas : Color.well, in: Capsule())
                .overlay(Capsule().strokeBorder(searching ? Color.focus : .clear, lineWidth: 1.4))
                .padding(.horizontal, 16).padding(.top, 3).padding(.bottom, 14)
            let rows = matches
            if rows.isEmpty {
                VStack(spacing: 7) {
                    if model.scanning || model.openingHistory { ProgressView().controlSize(.small) }
                    else {
                        Text(query.isEmpty ? "No conversations yet" : "No matching conversations")
                            .font(.system(size: 15, weight: .semibold))
                        Text(query.isEmpty ? "New chats will appear here." : "Try a name, email or key ID.")
                            .font(.system(size: 14)).foregroundStyle(Color.muted)
                    }
                }.multilineTextAlignment(.center).padding(.top, 48).padding(.horizontal, 16)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { item in
                            InboxRow(item: item, selected: model.highlightedID == item.id)
                        }
                    }
                }.scrollIndicators(.never)
            }
            Hairline()
            ProfilePicker().padding(.horizontal, 11).frame(height: 78)
        }.frame(maxHeight: .infinity).disabled(model.busy)
    }
}

private struct InboxRow: View {
    @EnvironmentObject var model: Workspace
    let item: Conversation
    let selected: Bool
    @LocalState private var over = false
    @LocalState private var excerpt: String?

    private struct Version: Equatable {
        let id: UUID
        let date: Date
        let count: Int
        let previews: Bool
    }

    private var time: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(item.updated) { return item.updated.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(item.updated) { return "Yesterday" }
        return item.updated.formatted(.dateTime.month(.abbreviated).day())
    }
    private var caption: String {
        if model.showMessagePreviews, let excerpt, item.count > 0 { return excerpt }
        if item.count == 0 { return item.keyCaption }
        return item.keyCaption + " · " + String(item.count) + (item.count == 1 ? " message" : " messages")
    }
    var body: some View {
        Button { model.viewHistory(item.id) } label: {
            HStack(spacing: 12) {
                PixelAvatar(fingerprint: item.fingerprint, side: 48)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Text(verbatim: item.displayName).font(.system(size: 15, weight: .semibold))
                            .lineLimit(1).truncationMode(.tail)
                        if item.isVerified { VerifiedSeal(contact: item) }
                        else if item.isUnverifiedContact {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12))
                                .foregroundStyle(Color.warning).accessibilityLabel("Unverified key")
                                .help(item.verificationHelp)
                        }
                        if item.isOwn {
                            Image(systemName: "tray").font(.system(size: 12)).foregroundStyle(Color.muted)
                                .accessibilityLabel("My inbox")
                        }
                        Spacer(minLength: 1)
                        if item.count > 0 {
                            Text(time).font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize()
                        }
                    }
                    HStack(spacing: 5) {
                        if model.chatDrafts[item.id] != nil {
                            Text("Draft").fontWeight(.medium).foregroundStyle(Color.danger)
                        }
                        Text(verbatim: caption).foregroundStyle(Color.muted)
                    }.font(.system(size: 14)).lineLimit(1).truncationMode(.tail)
                }
            }.padding(.horizontal, 18).frame(maxWidth: .infinity).frame(height: 76)
                .background(selected ? Color.selectedRow : (over ? Color.ink.opacity(0.055) : .clear))
                .overlay(alignment: .trailing) {
                    if selected { Rectangle().fill(Color.blueFill).frame(width: 3) }
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onHover { over = $0 }
            .onChange(of: Version(id: item.id, date: item.updated, count: item.count,
                                  previews: model.showMessagePreviews), initial: true) { _, _ in
                excerpt = model.sidebarPreview(for: item)
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(item.isVerified || item.isUnverifiedContact ? item.verificationHelp : item.label + "\n" + item.fingerprint)
            .contextMenu { ConversationRemovalActions(thread: item) }
    }
}
