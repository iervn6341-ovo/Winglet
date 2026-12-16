import SwiftUI
import DuckCore

/// Add / edit an account. Cloud accounts sign in through the browser (OAuth + PKCE).
struct AccountEditorView: View {
    let original: Account?
    let onFinish: (_ saved: Account?) -> Void
    let openSettings: () -> Void

    @State private var draft: Account
    @State private var secret: String
    @State private var initialSecret: String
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
        let stored = original.flatMap { AppServices.shared.secrets.password(for: $0.id) } ?? ""
        _secret = State(initialValue: stored)
        _initialSecret = State(initialValue: stored)
    }

    private var isDirty: Bool {
        signedInNow || secret != initialSecret || draft != (original ?? Account(id: draft.id))
    }

    private var oauthConfigured: Bool {
        guard let provider = draft.kind.oauthProvider else { return true }
        return AppServices.shared.oauthConfig.config(for: provider).isConfigured
    }

    private var canSave: Bool {
        if draft.kind.isCloud { return !draft.cloudIdentity.isEmpty && !signingIn }
        return draft.validationMessage == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("類型", selection: $draft.kind) {
                        Section("伺服器") {
                            ForEach([ConnectionKind.sftp, .ftp, .ftpsExplicit, .ftpsImplicit]) { Text($0.displayName).tag($0) }
                        }
                        Section("雲端硬碟") {
                            ForEach([ConnectionKind.googleDrive, .dropbox, .oneDrive]) { Text($0.displayName).tag($0) }
                        }
                    }
                    .disabled(original != nil && original!.kind.isCloud)
                    TextField("顯示名稱", text: $draft.name, prompt: Text("選填，例如「公司主機」"))
                }
                if draft.kind.isCloud {
                    cloudSection
                } else {
                    serverSection
                }
            }
            .formStyle(.grouped)

            if let message = draft.kind.isCloud ? nil : draft.validationMessage, isDirty {
                Text(message).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20)
            }
            actionRow
        }
        .frame(width: 520)
        .frame(minHeight: 420)
        .onChange(of: draft.kind) { old, new in
            if draft.port == old.defaultPort { draft.port = new.defaultPort }
            if old.isCloud != new.isCloud { draft.cloudIdentity = "" }
        }
        .overlay {
            if confirmDiscard { discardConfirmation }
        }
    }

    // MARK: Sections

    private var serverSection: some View {
        Group {
            Section("伺服器") {
                TextField("位址", text: $draft.host, prompt: Text("sftp.example.com"))
                    .textContentType(.URL)
                TextField("連接埠", value: $draft.port, format: .number.grouping(.never))
                TextField("起始路徑", text: $draft.initialPath, prompt: Text("選填，例如 /var/www"))
            }
            Section("登入") {
                TextField("使用者名稱", text: $draft.username,
                          prompt: Text(draft.kind == .sftp ? "必填" : "留空則以匿名登入"))
                    .textContentType(.username)
                if draft.kind == .sftp {
                    Picker("驗證方式", selection: $draft.sshAuthentication) {
                        Text("密碼").tag(SSHAuthentication.password)
                        Text("私密金鑰").tag(SSHAuthentication.privateKey)
                    }
                    .pickerStyle(.segmented)
                    if draft.sshAuthentication == .privateKey {
                        HStack {
                            TextField("私密金鑰", text: $draft.privateKeyPath, prompt: Text("~/.ssh/id_ed25519"))
                            Button("選擇…", action: choosePrivateKey)
                        }
                    }
                }
                SecureField(draft.kind == .sftp && draft.sshAuthentication == .privateKey ? "金鑰密語" : "密碼",
                            text: $secret, prompt: Text("儲存在「鑰匙圈」中"))
                    .textContentType(.password)
            }
        }
    }

    private var cloudSection: some View {
        Section("登入 \(draft.kind.shortName)") {
            if !oauthConfigured {
                VStack(alignment: .leading, spacing: 8) {
                    Label("尚未設定 \(draft.kind.shortName) 的 OAuth 用戶端 ID。", systemImage: "exclamationmark.triangle")
                    Text("雲端服務需要你自己註冊的應用程式用戶端 ID 才能登入。")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("開啟雲端服務設定…", action: openSettings)
                        .glassCapsuleButton()
                }
            }
            LabeledContent("帳號") {
                if draft.cloudIdentity.isEmpty {
                    Text("尚未登入").foregroundStyle(.secondary)
                } else {
                    Text(draft.cloudIdentity).textSelection(.enabled)
                }
            }
            HStack {
                Button(draft.cloudIdentity.isEmpty ? "以瀏覽器登入…" : "重新登入…", action: signIn)
                    .glassCapsuleButton(prominent: draft.cloudIdentity.isEmpty)
                    .disabled(signingIn || !oauthConfigured)
                if signingIn {
                    ProgressView().controlSize(.small)
                    Text("請在瀏覽器中完成登入…").foregroundStyle(.secondary)
                    Button("取消") { signInTask?.cancel() }.buttonStyle(.borderless)
                }
            }
            if let signInError {
                Text(signInError).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }

    // MARK: Actions (Cancel / Save, per the accepted glass action row)

    private var actionRow: some View {
        HStack(spacing: 8) {
            Spacer()
            Button("取消", action: cancel)
                .glassCapsuleButton()
                .keyboardShortcut(.cancelAction)
            Button("儲存", action: save)
                .glassCapsuleButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
        .controlSize(.large)
        .padding(16)
    }

    /// Unsaved-changes confirmation: Cancel / Don't Save / Save.
    private var discardConfirmation: some View {
        ZStack {
            Color.black.opacity(0.15).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("要儲存對帳號的變更嗎？").font(.headline)
                Text("如果不儲存，剛才的修改會被捨棄。").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Spacer()
                    Button("取消") { confirmDiscard = false }
                        .glassCapsuleButton()
                        .keyboardShortcut(.cancelAction)
                    Button("不儲存", role: .destructive) { discard() }
                        .glassCapsuleButton()
                        .foregroundStyle(.red)
                    Button("儲存") { confirmDiscard = false; save() }
                        .glassCapsuleButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
                .controlSize(.large)
            }
            .padding(20)
            .frame(width: 380)
            .glassModule(cornerRadius: 20)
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
        if !account.kind.isCloud { AppServices.shared.secrets.setPassword(secret, for: account.id) }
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
