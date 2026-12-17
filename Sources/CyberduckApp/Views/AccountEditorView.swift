import SwiftUI
import DuckCore

/// Add / edit an account. Cloud accounts sign in through the browser (OAuth + PKCE).
struct AccountEditorView: View {
    let original: Account?
    let onFinish: (_ saved: Account?) -> Void
    let openSettings: () -> Void
    /// Tallest the sheet may be; the modules scroll beyond it.

    @State private var draft: Account
    /// The server login password and the private key passphrase are separate secrets, each
    /// stored on its own; switching the authentication method only switches which one is shown.
    @State private var password: String
    @State private var passphrase: String
    @State private var initialPassword: String
    @State private var initialPassphrase: String
    @State private var signingIn = false
    @State private var signInError: String?
    @State private var signedInNow = false
    @State private var confirmDiscard = false

    init(original: Account?, onFinish: @escaping (Account?) -> Void, openSettings: @escaping () -> Void) {
        self.original = original
        self.onFinish = onFinish
        self.openSettings = openSettings
        let account = original ?? Account()
        _draft = State(initialValue: account)
        // Shows the saved (or this session's) secrets; never read from the Keychain when it is disabled.
        let secrets = AppServices.shared.secrets
        let storedPassword = original.flatMap { secrets.secret(.password, for: $0.id) } ?? ""
        let storedPassphrase = original.flatMap { $0.kind == .sftp ? secrets.secret(.passphrase, for: $0.id) : nil } ?? ""
        _password = State(initialValue: storedPassword)
        _initialPassword = State(initialValue: storedPassword)
        _passphrase = State(initialValue: storedPassphrase)
        _initialPassphrase = State(initialValue: storedPassphrase)
    }

    private var isDirty: Bool {
        signedInNow || password != initialPassword || passphrase != initialPassphrase || draft != (original ?? Account(id: draft.id))
    }

    private var oauthConfigured: Bool {
        guard let provider = draft.kind.oauthProvider else { return true }
        return AppServices.shared.oauthConfig.config(for: provider).isConfigured
    }

    private var canSave: Bool {
        if draft.kind.isCloud { return !draft.cloudIdentity.isEmpty && !signingIn }
        return draft.validationMessage == nil
    }

    private static let kindOptions: [DropdownOption<ConnectionKind>] =
        [ConnectionKind.sftp, .ftp, .ftpsExplicit, .ftpsImplicit].map {
            DropdownOption(value: $0, title: $0.displayName, symbol: $0.symbolName, section: "伺服器")
        } + [ConnectionKind.googleDrive, .dropbox, .oneDrive].map {
            DropdownOption(value: $0, title: $0.displayName, symbol: $0.symbolName, section: "雲端硬碟")
        }

    private var authSelection: Binding<Int> {
        Binding(get: { draft.sshAuthentication == .password ? 0 : 1 },
                set: { draft.sshAuthentication = $0 == 0 ? .password : .privateKey })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(original == nil ? "新增帳號" : "編輯帳號")
                .font(Typo.pageTitle)
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 14)
            // No scroll view: the sheet is as tall as its content (the window grows to fit if needed).
            GlassGroup(spacing: 12) {
                VStack(spacing: 12) {
                    GlassModuleView(title: "帳號", symbol: "person.crop.circle") {
                        ModuleRow(label: "類型") {
                            GlassDropdown(label: "類型", selection: $draft.kind, options: Self.kindOptions)
                                .disabled(original != nil && original!.kind.isCloud)
                        }
                        ModuleRow(label: "顯示名稱") {
                            StableTextField(placeholder: "選填，例如「公司主機」", text: $draft.name)
                        }
                    }
                    // The type dropdown opens over the modules below it.
                    .zIndex(1)
                    if draft.kind.isCloud {
                        cloudModule
                    } else {
                        serverModules
                    }
                }
            }
            .padding(.horizontal, 20)
            // Room for the type dropdown, which opens over the modules below it.
            .padding(.bottom, 4)

            if let message = draft.kind.isCloud ? nil : draft.validationMessage, isDirty {
                Label(message, systemImage: "info.circle")
                    .font(Typo.meta)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
                    .padding(.top, 10)
            }
            actionRow
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: draft.kind) { old, new in
            if draft.port == old.defaultPort { draft.port = new.defaultPort }
            if old.isCloud != new.isCloud { draft.cloudIdentity = "" }
        }
        .overlay {
            if confirmDiscard { discardConfirmation }
        }
        .animation(.easeOut(duration: 0.15), value: confirmDiscard)
    }

    // MARK: Modules

    @ViewBuilder
    private var serverModules: some View {
        GlassModuleView(title: "伺服器", symbol: "server.rack") {
            ModuleRow(label: "位址") {
                StableTextField(placeholder: "sftp.example.com", text: $draft.host)
            }
            ModuleRow(label: "連接埠") {
                StableNumberField(placeholder: "\(draft.kind.defaultPort)", value: $draft.port)
            }
            ModuleRow(label: "起始路徑") {
                StableTextField(placeholder: "選填，例如 /var/www", text: $draft.initialPath)
            }
        }
        GlassModuleView(title: "登入", symbol: "key") {
            ModuleRow(label: "使用者名稱") {
                StableTextField(placeholder: draft.kind == .sftp ? "必填" : "留空則以匿名登入", text: $draft.username)
            }
            if draft.kind == .sftp {
                ModuleRow(label: "驗證方式") {
                    NativeSegmentedTabs(labels: ["密碼", "私密金鑰"], selection: authSelection,
                                        accessibilityLabel: "驗證方式")
                        .fixedSize()
                }
                if draft.sshAuthentication == .privateKey {
                    ModuleRow(label: "私密金鑰") {
                        HStack(spacing: 8) {
                            StableTextField(placeholder: "選填，預設 ~/.ssh/id_ed25519 或 id_rsa", text: $draft.privateKeyPath, monospaced: true)
                            Button("選擇…", action: choosePrivateKey).innerAction()
                        }
                    }
                }
            }
            if draft.needsPasswordToConnect || draft.kind == .sftp {
                ModuleRow(label: draft.secretLabel) {
                    StableTextField(placeholder: secretPlaceholder,
                                    text: draft.secretKind == .passphrase ? $passphrase : $password, secure: true)
                        .id(draft.secretKind)
                }
                keychainRow
            }
        }
    }

    private var keychainEnabled: Bool { AppServices.shared.preferences.useKeychain }

    private var secretPlaceholder: String {
        if keychainEnabled && draft.savePassword { return "儲存在「鑰匙圈」中" }
        return draft.kind == .sftp && draft.sshAuthentication == .privateKey
            ? "選填，連線時需要再詢問" : "選填，留空則連線時詢問"
    }

    /// "Add to Keychain", as in Cyberduck's login prompt. Off: kept only until the app quits.
    private var keychainRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("加入鑰匙圈").font(Typo.body)
                Text(keychainEnabled
                     ? (draft.savePassword ? "下次連線自動填入。" : "不儲存；只用到結束 App，之後連線時再詢問。")
                     : "已在「設定 › 一般」停用鑰匙圈，\(draft.secretLabel)只保留到結束 App。")
                    .font(Typo.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("加入鑰匙圈", isOn: Binding(get: { keychainEnabled && draft.savePassword },
                                              set: { draft.savePassword = $0 }))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.regular)
                .disabled(!keychainEnabled)
        }
    }

    private var cloudModule: some View {
        GlassModuleView(title: "登入 \(draft.kind.shortName)", symbol: draft.kind.symbolName) {
            if !oauthConfigured {
                VStack(alignment: .leading, spacing: 6) {
                    Label("尚未設定 \(draft.kind.shortName) 的 OAuth 用戶端 ID。", systemImage: "exclamationmark.triangle")
                        .font(Typo.body)
                    Text("雲端服務需要你自己註冊的應用程式用戶端 ID 才能登入。")
                        .font(Typo.meta).foregroundStyle(.secondary)
                    Button("開啟雲端服務設定…", action: openSettings)
                        .innerAction()
                        .padding(.top, 2)
                }
            }
            ModuleRow(label: "帳號") {
                if draft.cloudIdentity.isEmpty {
                    Text("尚未登入").font(Typo.body).foregroundStyle(.secondary)
                } else {
                    Text(draft.cloudIdentity).font(Typo.body).textSelection(.enabled).lineLimit(1)
                }
            }
            HStack(spacing: 10) {
                if signingIn {
                    ProgressView().controlSize(.small)
                    Text("請在瀏覽器中完成登入…").font(Typo.meta).foregroundStyle(.secondary)
                    Button("取消登入") { signInTask?.cancel() }.innerAction()
                }
                Spacer()
                Button(draft.cloudIdentity.isEmpty ? "以瀏覽器登入…" : "重新登入…", action: signIn)
                    .glassCapsuleButton(prominent: draft.cloudIdentity.isEmpty)
                    .disabled(signingIn || !oauthConfigured)
            }
            if let signInError {
                Text(signInError).font(Typo.meta).foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }

    // MARK: Actions (accepted Cancel / Save glass row)

    private var actionRow: some View {
        HStack(spacing: 8) {
            Spacer()
            Button("取消", action: cancel)
                .nativeConfirmButton(.neutral)
                .keyboardShortcut(.cancelAction)
            Button("儲存", action: save)
                .nativeConfirmButton(.prominent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
        .padding(20)
    }

    /// Unsaved-changes confirmation: Cancel / Don't Save / Save, trailing capsules.
    private var discardConfirmation: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                Text("要儲存對帳號的變更嗎？").font(Typo.section)
                Text("選「不儲存」會捨棄剛才的修改；選「取消」可以繼續編輯。")
                    .font(Typo.meta)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Spacer()
                    Button("取消") { confirmDiscard = false }
                        .nativeConfirmButton(.neutral)
                        .keyboardShortcut(.cancelAction)
                    Button("不儲存", role: .destructive) { discard() }
                        .nativeConfirmButton(.destructive)
                    Button("儲存") { confirmDiscard = false; save() }
                        .nativeConfirmButton(.prominent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
                .padding(.top, 6)
            }
            .padding(GlassTokens.moduleInset + 4)
            .frame(width: 400)
            .glassModule()
            .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
            .transition(.scale(scale: 0.94).combined(with: .opacity))
        }
    }

    private func cancel() {
        if isDirty { confirmDiscard = true } else { discard() }
    }

    private func discard() {
        // A new cloud account that signed in but was not saved must not leave its token behind.
        if original == nil, signedInNow { AppServices.shared.secrets.removeAll(for: draft.id) }
        signInTask?.cancel()
        onFinish(nil)
    }

    private func save() {
        guard canSave else { return }
        var account = draft
        account.host = account.host.trimmingCharacters(in: .whitespacesAndNewlines)
        account.username = account.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !account.kind.isCloud {
            let credentials = AppServices.shared.credentials
            var secrets: [(SecretKind, String)] = [(.password, password)]
            if account.kind == .sftp { secrets.append((.passphrase, passphrase)) }
            for (kind, value) in secrets {
                if keychainEnabled && account.savePassword {
                    credentials.setSecret(value, kind, for: account.id)
                } else {
                    // Not saved: drop any Keychain copy and use what was typed until the app quits.
                    credentials.rememberForSession(value, kind, for: account.id)
                }
            }
        }
        AppServices.shared.accounts.upsert(account)
        onFinish(account)
    }

    private func choosePrivateKey() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        if panel.runModal() == .OK, let url = panel.url {
            draft.privateKeyPath = (url.path as NSString).abbreviatingWithTildeInPath
        }
    }

    @State private var signInTask: Task<Void, Never>?

    private func signIn() {
        guard let provider = draft.kind.oauthProvider else { return }
        signingIn = true
        signInError = nil
        let services = AppServices.shared
        let account = draft
        signInTask = Task {
            defer { signingIn = false }
            do {
                try await OAuthFlow.authorize(provider: provider, config: services.oauthConfig.config(for: provider),
                                              accountID: account.id, secrets: services.secrets,
                                              openURL: { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } })
                let fs = try FileSystemFactory.make(for: account, secrets: services.secrets, oauthConfig: services.oauthConfig,
                                                    hostKeys: services.hostKeys, hostKeyPrompt: { _, _, _, _ in false },
                                                    transcript: nil)
                guard let cloud = fs as? CloudIdentityProviding else { return }
                draft.cloudIdentity = try await cloud.identity()
                signedInNow = true
                NSApp.activate()
            } catch is CancellationError {
                signInError = nil
            } catch DuckError.cancelled {
                signInError = nil
            } catch {
                signInError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}
