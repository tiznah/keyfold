import SwiftUI

struct VerifiedSeal: View {
    let contact: Conversation
    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.system(size: 15, weight: .medium)).foregroundStyle(Color.blueFill)
            .accessibilityLabel("Fingerprint verified")
            .accessibilityHint(contact.verificationHelp).help(contact.verificationHelp)
    }
}

struct VerificationButton: View {
    @EnvironmentObject var model: Workspace
    let contact: Conversation
    var body: some View {
        Button { model.reviewFingerprint(contact) } label: {
            HStack(spacing: 5) {
                if contact.isVerified {
                    VerifiedSeal(contact: contact)
                    Text("Verified")
                } else {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12))
                    Text("Unverified key")
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                }
            }
            .font(.system(size: 12.5, weight: .semibold)).fixedSize()
            .foregroundStyle(contact.isVerified ? Color.blueFill : Color.warning)
            .padding(.horizontal, 9).frame(height: 26)
            .background(contact.isVerified ? Color.accentWash : Color.warningWash, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(model.busy)
        .help(contact.verificationHelp)
        .accessibilityLabel(contact.isVerified ? "Verified fingerprint" : "Unverified key. Verify fingerprint")
        .accessibilityHint(contact.verificationHelp)
    }
}

struct VerificationSheet: View {
    @EnvironmentObject var model: Workspace
    let contact: Conversation
    @LocalState private var manual = false
    @LocalState private var reference = ""
    @LocalState private var issue: String?
    @LocalState private var focused = false

    private var matches: Bool { contact.matchesFingerprint(reference) }
    private var ready: Bool { (reference.isEmpty ? manual : matches) && issue == nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 11) {
                Image(systemName: contact.isVerified ? "checkmark.seal.fill" : "key.horizontal")
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(contact.isVerified ? Color.blueFill : Color.warning)
                Text(contact.isVerified ? "Fingerprint verified" : "Verify fingerprint")
                    .font(.system(size: 22, weight: .semibold))
                Spacer()
            }
            if !contact.isVerified {
                Text("Compare the full fingerprint with your contact over a trusted channel. Choose Verify later to chat with an unverified key.")
                    .font(.system(size: 14)).foregroundStyle(Color.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 11) {
                    PixelAvatar(fingerprint: contact.fingerprint, side: 41)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: contact.label).font(.system(size: 15, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle).help(contact.label)
                        Text("Your profile · " + (model.profile?.label ?? "Unassigned"))
                            .font(.system(size: 12.5)).foregroundStyle(Color.muted).lineLimit(1)
                    }
                    Spacer()
                }
                Divider()
                Text(verbatim: contact.formattedFingerprint)
                    .font(.system(size: 19, weight: .medium, design: .monospaced)).tracking(1.15)
                    .lineSpacing(6).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("Full fingerprint " + contact.formattedFingerprint)
            }
            .padding(16).background(Color.well, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.line))
            if contact.isVerified {
                Text(contact.verificationHelp).font(.system(size: 14)).lineSpacing(3)
                    .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    Toggle("I compared every group and they all match.", isOn: $manual)
                        .toggleStyle(.checkbox).disabled(!reference.isEmpty)
                        .font(.system(size: 14, weight: .medium))
                    HStack(spacing: 10) {
                        Text("Or paste the fingerprint to compare").font(.system(size: 13)).foregroundStyle(Color.muted)
                        Spacer()
                        if !reference.isEmpty {
                            Button("Clear") { reference = ""; issue = nil }.buttonStyle(.link)
                        }
                    }
                    ZStack(alignment: .topLeading) {
                        PlainText(value: $reference, label: "Fingerprint from contact", mono: true, limit: 256,
                                  onFocus: { focused = $0 },
                                  onError: { message in manual = false; issue = message.contains("private") ? GPG.privateWarning : "Paste just the full fingerprint, up to 256 characters." })
                        if reference.isEmpty {
                            Text("Fingerprint from your contact").font(.system(size: 13.5)).foregroundStyle(Color.hint)
                                .padding(.horizontal, 2).padding(.top, 2).allowsHitTesting(false)
                        }
                    }.frame(height: 39).padding(9)
                        .background(Color.well, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? Color.blueFill : Color.line))
                        .onChange(of: reference) { _, _ in
                            manual = false
                            issue = nil
                        }
                    if !reference.isEmpty && issue == nil {
                        Label(matches ? "Full fingerprint matches." : "Fingerprints don’t match. Check the full value with your contact.",
                              systemImage: matches ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .font(.system(size: 13)).foregroundStyle(matches ? Color.success : Color.danger)
                    }
                }
            }
            if let issue {
                Button { self.issue = nil } label: {
                    Label(issue, systemImage: "xmark.circle").font(.system(size: 13)).foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }.buttonStyle(.plain)
            }
            HStack(spacing: 10) {
                if contact.isVerified {
                    Button("Remove verification", role: .destructive) {
                        do { try model.forgetVerification(contact) }
                        catch { issue = error.localizedDescription }
                    }.foregroundStyle(Color.danger)
                    Spacer()
                    Button("Done") { model.review = nil }.keyboardShortcut(.cancelAction)
                        .buttonStyle(.borderedProminent).tint(Color.blueFill)
                } else {
                    Button("Verify later") { model.review = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Verify key") {
                        do { try model.confirmFingerprint(contact, compared: manual, reference: reference) }
                        catch { issue = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).tint(Color.blueFill).disabled(!ready)
                }
            }.controlSize(.large)
        }.padding(25).frame(width: 520).background(Color.surface).foregroundStyle(Color.ink)
            
    }
}
