import SwiftUI

extension Workspace {
    @MainActor func generateIdentity(name: String, email: String, expiration: KeyExpiration,
                                     algorithm: KeyAlgorithm) async throws -> KeyInfo {
        guard !locked else { throw AppIssue("Unlock Keyfold before creating a key.") }
        guard !busy, !openingHistory, !scanning else { throw AppIssue("Wait for the current operation to finish.") }
        let gpg = engine, token = session
        generatingKey = true
        defer { generatingKey = false; if token != session && !locked { refreshKeys() } }
        let generated = try await Task.detached(priority: .userInitiated) {
            try gpg.createKey(name: name, email: email, expiration: expiration, algorithm: algorithm)
        }.value
        // Key generation has already committed in GPG. An unavailable history
        // must never look like a generation failure and invite another attempt.
        if token == session, !locked, history != nil {
            do {
                let keys = try await Task.detached { try gpg.identities() }.value
                guard session == token, !locked, let history else { return generated }
                let first = profiles.isEmpty
                installedProfiles = Set(keys.map(\.fingerprint))
                try history.synchronize(keys)
                try loadProfiles(history, restore: first)
                generatingKey = false
                selectProfile(generated.fingerprint)
                if let profile, profile.fingerprint == generated.fingerprint { viewHistory(profile.id) }
            } catch { if session == token { keySyncError = error.localizedDescription } }
        }
        return generated
    }
}

struct CreateKeyPanel: View {
    @EnvironmentObject var model: Workspace
    @LocalState private var focus: String?
    @LocalState private var name = ""
    @LocalState private var email = ""
    @LocalState private var algorithm: KeyAlgorithm = .curve25519
    @LocalState private var expiration: KeyExpiration = .twoYears
    @LocalState private var result: KeyInfo?
    @LocalState private var problem: String?
    @LocalState private var copying = false
    @LocalState private var copied = false

    private var pending: Bool { model.generatingKey || copying }
    private var canCreate: Bool {
        !model.busy && !model.openingHistory && !model.scanning &&
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                Image(systemName: result == nil ? "key.fill" : "checkmark.circle.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(result == nil ? Color.blueInk : Color.success)
                    .frame(width: 38, height: 38)
                    .background(result == nil ? Color.selectedRow : Color.successWash, in: RoundedRectangle(cornerRadius: 11))
                Text(result == nil ? "Create a PGP key" : "Key created")
                    .font(.system(size: 22, weight: .semibold))
                Spacer()
            }
            if let result { success(result) }
            else if model.generatingKey { progress }
            else { fields }
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 13)).foregroundStyle(Color.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.generatingKey {
                Divider()
                HStack(spacing: 11) {
                    if let result {
                        SmallButton(copied ? "Public key copied" : (copying ? "Copying…" : "Copy public key"),
                                    copied ? "checkmark" : "doc.on.doc", filled: true) { copyPublic(result) }
                            .disabled(copying)
                        Spacer()
                        Button(model.selectedProfile == result.fingerprint ? "Open inbox" : "Done") { model.panel = nil }
                            .buttonStyle(.borderedProminent).tint(Color.blueFill)
                            .controlSize(.large).disabled(copying).keyboardShortcut(.cancelAction)
                    } else {
                        Button("Cancel") { model.panel = nil }.keyboardShortcut(.cancelAction).controlSize(.large)
                        Spacer()
                        if model.scanning || model.openingHistory { ProgressView().controlSize(.small) }
                        Button("Create key") { generate() }
                            .buttonStyle(.borderedProminent).tint(Color.blueFill)
                            .controlSize(.large).disabled(!canCreate)
                    }
                }
            }
        }
        .padding(24).frame(width: 530)
        .background(Color.surface).foregroundStyle(Color.ink)
        .interactiveDismissDisabled(pending)
    }
    private var fields: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Anyone you share the public key with can see this name and email. You can use an alias and leave the email blank.")
                .font(.system(size: 14)).foregroundStyle(Color.muted)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            input("Name or alias", "Alex Morgan", value: $name)
            input("Email (optional)", "alex@example.com", value: $email)
            HStack(spacing: 15) {
                choice("Key type", value: $algorithm, options: KeyAlgorithm.allCases) { $0.rawValue }
                choice("Expires in", value: $expiration, options: KeyExpiration.allCases) { $0.title }
            }
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.shield").foregroundStyle(Color.blueInk).font(.system(size: 17))
                Text("GPG saves new keys to its local keyring even in temporary mode. Set a strong passphrase in the GPG window. Leave “Save in Keychain” off.")
                    .font(.system(size: 13)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentWash, in: RoundedRectangle(cornerRadius: 11))
            if model.oldVersion {
                Text("Update this older GnuPG release before sensitive use.")
                    .font(.system(size: 12.5)).foregroundStyle(Color.warning)
            }
        }
    }
    private func choice<T: Hashable>(_ title: String, value: Binding<T>, options: [T],
                                     format: @escaping (T) -> String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            caption(title)
            Picker(title, selection: value) {
                ForEach(options, id: \.self) { Text(format($0)).tag($0) }
            }.labelsHidden().controlSize(.large).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(title)
        }
    }
    private func caption(_ title: String) -> some View {
        Text(title).font(.system(size: 13.5, weight: .semibold))
    }
    private func input(_ title: String, _ hint: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            caption(title)
            LocalInput(text: value, placeholder: hint, label: title) { active in
                if active { focus = title } else if focus == title { focus = nil }
            }
                .padding(.horizontal, 12).frame(height: 37)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(focus == title ? Color.focus : Color.line))
                .contentShape(Rectangle())
                .onChange(of: value.wrappedValue) { _, _ in problem = nil }
        }
    }
    private var progress: some View {
        VStack(spacing: 16) {
            ProgressView()
            Text("Creating your key in GPG…").font(.system(size: 17, weight: .semibold))
            Text("Set and confirm your passphrase in the GPG window. You can cancel there. Keep Keyfold open while GPG finishes.")
                .multilineTextAlignment(.center).frame(maxWidth: 345)
                .font(.system(size: 14)).foregroundStyle(Color.muted).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, minHeight: 203)
    }
    private func success(_ key: KeyInfo) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 13) {
                PixelAvatar(fingerprint: key.fingerprint, side: 58)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: key.label).lineLimit(2).truncationMode(.middle)
                        .font(.system(size: 16, weight: .semibold)).help(key.label)
                    Text(algorithm.rawValue + "  ·  " + (expiration == .never ? "No expiry" : "Expires in " + expiration.title))
                        .font(.system(size: 13)).foregroundStyle(Color.muted)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                caption("Full fingerprint")
                Text(verbatim: key.grouped)
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.accentWash, in: RoundedRectangle(cornerRadius: 11))
            Text("Share the public key to receive encrypted replies. Keep a secure backup of your private key and revocation certificate using GPG Keychain.")
                .font(.system(size: 14)).foregroundStyle(Color.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            if model.selectedProfile != key.fingerprint {
                Text("Your key is saved in GPG. Reopen history and refresh My keys to show its profile.")
                    .font(.system(size: 13)).foregroundStyle(Color.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    private func generate() {
        guard canCreate else { return }
        let enteredName = name, address = email, lifetime = expiration, kind = algorithm
        problem = nil
        let token = model.session
        Task {
            guard !model.locked, model.session == token, model.panel == .createKey else { return }
            do {
                let key = try await model.generateIdentity(name: enteredName, email: address,
                                                           expiration: lifetime, algorithm: kind)
                guard !model.locked, model.session == token, model.panel == .createKey else { return }
                result = key
            } catch {
                guard !model.locked, model.session == token, model.panel == .createKey else { return }
                problem = error.localizedDescription
            }
        }
    }
    private func copyPublic(_ key: KeyInfo) {
        let gpg = model.engine
        copying = true
        problem = nil
        let token = model.session
        Task {
            defer { copying = false }
            do {
                let publicKey = try await Task.detached { try gpg.export(fingerprint: key.fingerprint) }.value
                guard !model.locked, model.session == token, model.panel == .createKey else { return }
                guard model.copyText(publicKey) else { throw AppIssue("The clipboard is unavailable.") }
                copied = true
            } catch {
                guard !model.locked, model.session == token, model.panel == .createKey else { return }
                problem = error.localizedDescription
            }
        }
    }
}
