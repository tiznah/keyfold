import SwiftUI

struct LockView: View {
    @EnvironmentObject var model: Workspace
    @LocalState private var password = ""
    @LocalState private var repeated = ""
    @LocalState private var oldPassword = ""
    @LocalState private var migrate = true
    @FocusState private var focused: Bool
    private var creating: Bool { model.creatingVault }
    private var importing: Bool { model.legacyAvailable && migrate }
    private var canSubmit: Bool {
        !model.needsPassword || (!password.isEmpty && (!creating || (!repeated.isEmpty && repeated == password)))
    }
    private func clearFields() {
        password = ""
        repeated = ""
        oldPassword = ""
    }
    private func submit(temporary: Bool = false) {
        let input = model.needsPassword && !temporary ? password : nil
        let old = !temporary && importing && !oldPassword.isEmpty ? oldPassword : nil
        let legacy = !temporary && importing
        clearFields()
        Task { await model.unlock(password: input, temporary: temporary, importLegacy: legacy, legacyPassword: old) }
    }

    var body: some View {
        ZStack {
            Color.canvas
            VStack(spacing: 14) {
                Mark(size: model.needsPassword ? 42 : 66).foregroundStyle(Color.blueFill)
                Text(model.needsPassword ? (creating ? "Set up history" : "Unlock history") : "Keyfold")
                    .font(.system(size: model.needsPassword ? 28 : 38, weight: .heavy)).tracking(-1)
                if model.needsPassword {
                    Text(creating ? "Save encrypted chats on this Mac with a unique password. There’s no recovery if you lose it." :
                        "Enter your password for the encrypted chats on this Mac.")
                        .font(.system(size: 14)).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 9) {
                        SecureField(creating ? "New password · at least 12 characters" : "History password", text: $password)
                            .focused($focused).onAppear { focused = true }
                        if creating {
                            SecureField("Confirm new password", text: $repeated)
                            if !repeated.isEmpty && password != repeated {
                                Text("Passwords don’t match.").foregroundStyle(Color.danger)
                            }
                        }
                        if model.legacyAvailable {
                            Toggle("Import older conversations", isOn: $migrate)
                                .onChange(of: migrate) { _, _ in oldPassword = "" }
                            if importing {
                                SecureField("Old history password, if you set one", text: $oldPassword)
                                Text("Reads your old Keychain item once. The original file and item stay in place.")
                                    .foregroundStyle(Color.muted).font(.system(size: 12))
                            } else {
                                Text("The new archive will start empty. Import is only available during setup.")
                                    .foregroundStyle(Color.warning).font(.system(size: 12))
                            }
                        }
                    }.textFieldStyle(.roundedBorder).controlSize(.large).multilineTextAlignment(.leading)
                } else {
                    Text("Use Touch ID or your Mac password.").foregroundStyle(Color.muted)
                        .font(.system(size: 15)).padding(.bottom, 8)
                }
                if let issue = model.lockIssue {
                    Text(issue).font(.system(size: 13)).foregroundStyle(Color.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button { submit() } label: {
                    HStack(spacing: 9) {
                        if model.openingHistory { ProgressView().controlSize(.small).tint(.white) }
                        else { Image(systemName: model.needsPassword ? "lock.open" : "touchid") }
                        Text(model.openingHistory ? "Unlocking…" :
                            (creating ? (importing ? "Import and encrypt" : "Create encrypted history") : "Unlock Keyfold"))
                    }
                }.keyboardShortcut(.defaultAction).buttonStyle(PrimaryStyle()).disabled(!canSubmit)
                if model.needsPassword {
                    HStack {
                        SmallButton("Back", "chevron.left") { clearFields(); model.lock() }
                        Spacer()
                        SmallButton("Use without saving", "clock") { submit(temporary: true) }
                    }
                    Text("Temporary chats, unsent drafts and pasted keys disappear when you lock or quit.")
                        .foregroundStyle(Color.muted).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
            }.disabled(model.openingHistory).multilineTextAlignment(.center).frame(width: 370)
                .onChange(of: model.needsPassword) { _, active in
                    if !active { clearFields(); migrate = true }
                }.onDisappear { clearFields() }
            if !model.needsPassword {
                VStack {
                    Spacer()
                    Label("Keyfold 4.1 · Local only", systemImage: "lock.fill")
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.hint).padding(.bottom, 28)
                }
            }
        }.foregroundStyle(Color.ink).ignoresSafeArea()
    }
}

struct SettingsPanel: View {
    @EnvironmentObject var model: Workspace
    @LocalState private var editing = false
    @LocalState private var confirmSwitch = false
    @LocalState private var current = ""
    @LocalState private var password = ""
    @LocalState private var repeatPassword = ""
    @LocalState private var issue: String?
    @LocalState private var confirmation: String?
    private var protected: Bool { model.history?.passwordProtected == true }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Image(systemName: editing ? "lock.shield" : "gearshape").font(.system(size: 20)).foregroundStyle(Color.blueInk)
                Text(editing ? "History password" : (confirmSwitch ? "Restart GPG agent?" : "Settings")).font(.system(size: 22, weight: .semibold))
                Spacer()
                if !editing && !confirmSwitch {
                    Button("Done") { model.panel = nil }.keyboardShortcut(.cancelAction).controlSize(.large)
                }
            }
            if editing {
                passwordEditor
            } else if confirmSwitch {
                note("GPG agent \(model.agentVersion ?? "") can prevent Curve25519 decryption. Restarting the shared agent clears cached passphrases and can interrupt signing or decryption in other apps. Finish that work first.")
                note("Keyfold will request its bundled GPG agent. Your keys and GPG configuration stay in place. Other GPG apps may use this agent until it exits.")
                if let issue { Text(issue).font(.system(size: 13)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Spacer()
                    if model.switchingAgent { ProgressView().controlSize(.small) }
                    Button("Cancel") { confirmSwitch = false; issue = nil }.keyboardShortcut(.cancelAction)
                    Button("Restart shared agent") { restart() }.disabled(model.legacyAgent == nil || model.busy || model.scanning)
                }.controlSize(.large).disabled(model.switchingAgent)
            } else {
                VStack(alignment: .leading, spacing: 17) {
                    row("Appearance", "circle.lefthalf.filled") {
                        Picker("Appearance", selection: $model.appearance) {
                            ForEach(AppAppearance.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 230)
                    }
                    Divider()
                    row("Lock after inactivity", "timer") {
                        Picker("Lock after inactivity", selection: $model.autoLockMinutes) {
                            ForEach(PrivacySettings.delays, id: \.self) { delay in
                                Text(delay == 1 ? "1 minute" : "\(delay) minutes").tag(delay)
                            }
                        }.labelsHidden().frame(width: 130)
                    }
                    note("Lock anytime with ⌘L. Keyfold also locks when this Mac sleeps. Copies made with Keyfold buttons expire after 60 seconds.")
                }.padding(18).background(Color.well, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 15) {
                    row("Sign outgoing messages", "signature") {
                        Toggle("Sign outgoing messages", isOn: $model.signOutgoing)
                            .toggleStyle(.switch).labelsHidden().disabled(model.busy)
                    }
                    note("Signing identifies your active profile’s key to the recipient. Keyfold checks incoming signatures automatically.")
                    Divider()
                    row(protected ? "Encrypted history" : "Temporary session", "lock.doc") {
                        if protected {
                            Button("Change password…") {
                                confirmation = nil
                                editing = true
                            }.controlSize(.large)
                        }
                    }
                    note(protected ? "Keyfold stores no keys. Locking clears drafts and pasted keys. Settings reset when you quit." :
                         "Locking or quitting discards all chats, drafts and pasted keys. GPG keeps its own keyring.")
                }.padding(18).background(Color.well, in: RoundedRectangle(cornerRadius: 14))
                if let legacy = model.legacyAgent {
                    HStack {
                        Label("Older GPG agent \(legacy)", systemImage: "exclamationmark.triangle").foregroundStyle(Color.warning)
                        Spacer()
                        Button("Review…") { issue = nil; confirmSwitch = true }.disabled(model.scanning || model.busy)
                    }.padding(.horizontal, 8)
                }
                if let confirmation { Text(confirmation).font(.system(size: 13)).foregroundStyle(Color.success) }
            }
        }.padding(26).frame(width: 534).foregroundStyle(Color.ink).background(Color.surface).tint(Color.blueFill).onDisappear { finish() }
    }
    private func row<Content: View>(_ name: String, _ icon: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.muted).frame(width: 18)
            Text(name).font(.system(size: 14, weight: .medium))
            Spacer()
            control()
        }
    }
    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.muted).font(.system(size: 13)).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var passwordEditor: some View {
        SecureField("Current history password", text: $current).textFieldStyle(.roundedBorder).controlSize(.large)
        VStack(spacing: 12) {
            SecureField("New password · 12 or more characters", text: $password)
            SecureField("Confirm new password", text: $repeatPassword)
        }.textFieldStyle(.roundedBorder).controlSize(.large)
        note("Use a unique password. Losing it makes your chats unrecoverable. Earlier copies keep their original protection. This does not change your GPG passphrase.")
        if let issue { Text(issue).font(.system(size: 13)).foregroundStyle(Color.danger).fixedSize(horizontal: false, vertical: true) }
        HStack {
            Spacer()
            Button("Cancel") { finish() }.keyboardShortcut(.cancelAction)
            Button("Save password") { updatePassword() }
                .keyboardShortcut(.defaultAction)
                .disabled(current.isEmpty || password.isEmpty || repeatPassword.isEmpty)
        }.controlSize(.large)
    }
    private func restart() {
        guard let old = model.legacyAgent, !model.busy, !model.locked, confirmSwitch else { return }
        let token = model.session, gpg = model.engine
        issue = nil
        model.switchingAgent = true
        Task {
            defer {
                model.switchingAgent = false
                model.refreshKeys()
            }
            do {
                let next = try await Task.detached { try gpg.restartLegacyAgent(confirmedVersion: old) }.value
                guard model.session == token else { return }
                model.agentVersion = next
                confirmSwitch = false
                confirmation = "GPG agent " + next + " is running."
            } catch { issue = error.localizedDescription }
        }
    }

    private func finish() {
        current = ""; password = ""; repeatPassword = ""; issue = nil; editing = false
    }
    private func updatePassword() {
        guard let store = model.history, !model.locked else { return }
        defer { current = ""; password = ""; repeatPassword = "" }
        guard password == repeatPassword else { issue = "The new passwords don’t match."; return }
        do {
            try store.rotatePassword(from: current, to: password)
            confirmation = "History password changed."
            finish()
        } catch { issue = error.localizedDescription }
    }
}
