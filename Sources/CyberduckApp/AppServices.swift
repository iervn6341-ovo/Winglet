import AppKit
import Combine
import DuckCore

/// Process-wide services shared by every window tab.
@MainActor
final class AppServices {
    static let shared = AppServices()

    let secrets: SecretStore = KeychainStore()
    let hostKeys = HostKeyStore()
    lazy var oauthConfig = OAuthAppConfigStore(secrets: secrets)
    let accounts: AccountsModel
    let preferences = Preferences()

    private init() {
        accounts = AccountsModel(repository: AccountRepository())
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

    init() {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        downloadFolder = defaults.string(forKey: "downloadFolder").map { URL(fileURLWithPath: $0) } ?? downloads
        openConnectionsInNewTab = defaults.object(forKey: "openConnectionsInNewTab") as? Bool ?? true
        showHiddenFiles = defaults.bool(forKey: "showHiddenFiles")
        let n = defaults.integer(forKey: "concurrentTransfers")
        concurrentTransfers = n == 0 ? 3 : n
    }
}
