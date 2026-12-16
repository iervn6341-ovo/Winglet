import AppKit
import Combine
import DuckCore

/// Process-wide services shared by every window tab.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let preferences = Preferences()
    /// Passwords: session first, then the Keychain when "使用鑰匙圈" is on. OAuth tokens always use the Keychain.
    let credentials: CredentialStore
    var secrets: SecretStore { credentials }
    let hostKeys = HostKeyStore()
    lazy var oauthConfig = OAuthAppConfigStore(secrets: secrets)
    let accounts: AccountsModel
    private var cancellables = Set<AnyCancellable>()

    private init() {
        credentials = CredentialStore(keychain: KeychainStore(), useKeychain: preferences.useKeychain)
        accounts = AccountsModel(repository: AccountRepository())
        preferences.$useKeychain
            .sink { [credentials] in credentials.useKeychain = $0 }
            .store(in: &cancellables)
    }
}

/// The saved accounts ("bookmarks"), observed by every sidebar.
@MainActor
final class AccountsModel: ObservableObject {
    @Published private(set) var accounts: [Account]
    @Published var lastError: String?
    private let repository: AccountRepository

    init(repository: AccountRepository) {
        self.repository = repository
        self.accounts = repository.load()
    }

    var sorted: [Account] {
        accounts.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func account(_ id: UUID) -> Account? { accounts.first { $0.id == id } }

    func upsert(_ account: Account) {
        if let idx = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[idx] = account
        } else {
            accounts.append(account)
        }
        persist()
    }

    func remove(_ account: Account) {
        accounts.removeAll { $0.id == account.id }
        AppServices.shared.secrets.removeAll(for: account.id)
        persist()
    }

    func markUsed(_ id: UUID) {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[idx].lastUsed = Date()
        persist()
    }

    private func persist() {
        do {
            try repository.save(accounts)
        } catch {
            lastError = "無法儲存帳號清單：\(error.localizedDescription)"
        }
    }
}

/// User preferences (UserDefaults backed).
@MainActor
final class Preferences: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var downloadFolder: URL {
        didSet { defaults.set(downloadFolder.path, forKey: "downloadFolder") }
    }
    @Published var openConnectionsInNewTab: Bool {
        didSet { defaults.set(openConnectionsInNewTab, forKey: "openConnectionsInNewTab") }
    }
    @Published var showHiddenFiles: Bool {
        didSet { defaults.set(showHiddenFiles, forKey: "showHiddenFiles") }
    }
    @Published var concurrentTransfers: Int {
        didSet { defaults.set(concurrentTransfers, forKey: "concurrentTransfers") }
    }
    /// Cyberduck's `connection.login.keychain`: read and save login passwords in the Keychain.
    @Published var useKeychain: Bool {
        didSet { defaults.set(useKeychain, forKey: "useKeychain") }
    }

    init() {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        downloadFolder = defaults.string(forKey: "downloadFolder").map { URL(fileURLWithPath: $0) } ?? downloads
        openConnectionsInNewTab = defaults.object(forKey: "openConnectionsInNewTab") as? Bool ?? true
        showHiddenFiles = defaults.bool(forKey: "showHiddenFiles")
        let n = defaults.integer(forKey: "concurrentTransfers")
        concurrentTransfers = n == 0 ? 3 : n
        useKeychain = defaults.object(forKey: "useKeychain") as? Bool ?? true
    }
}
