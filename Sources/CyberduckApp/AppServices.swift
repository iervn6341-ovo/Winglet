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
    /// In display order: ungrouped accounts, then each group's, as arranged in the sidebar.
    @Published private(set) var accounts: [Account]
    @Published private(set) var layout: SidebarLayout
    @Published var lastError: String?
    private let repository: AccountRepository
    private let layoutURL: URL

    init(repository: AccountRepository,
         layoutURL: URL = AppPaths.supportDirectory.appendingPathComponent("sidebar.json")) {
        self.repository = repository
        self.layoutURL = layoutURL
        let loaded = (try? Data(contentsOf: layoutURL)).flatMap { try? JSONDecoder().decode(SidebarLayout.self, from: $0) }
        let layout = loaded ?? SidebarLayout()
        var list = repository.load()
        if loaded == nil {
            // Before the list could be arranged it was sorted by name; keep that as the starting order.
            list.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        }
        self.layout = layout
        self.accounts = SidebarOrdering.ordered(list, groups: layout.groups)
        if loaded == nil { persistLayout() }
    }

    var groups: [String] { layout.groups }

    func accounts(inGroup group: String) -> [Account] {
        let known = Set(layout.groups)
        return accounts.filter { group.isEmpty ? ($0.group.isEmpty || !known.contains($0.group)) : $0.group == group }
    }

    func isCollapsed(_ group: String) -> Bool { layout.collapsed.contains(group) }

    /// The accounts the sidebar shows, collapsed groups left out (for arrow-key selection).
    var visible: [Account] {
        accounts.filter { account in
            let group = layout.groups.contains(account.group) ? account.group : ""
            return group.isEmpty || !isCollapsed(group)
        }
    }

    // MARK: Groups and order

    func move(_ id: UUID, to target: SidebarOrdering.Target) {
        let moved = SidebarOrdering.move(id, to: target, in: accounts, groups: layout.groups)
        guard moved != accounts else { return }
        accounts = moved
        persist()
    }

    /// Moves `id` up or down one row within its section.
    func nudge(_ id: UUID, by delta: Int) {
        guard let account = account(id) else { return }
        let section = accounts(inGroup: layout.groups.contains(account.group) ? account.group : "")
        guard let index = section.firstIndex(where: { $0.id == id }),
              section.indices.contains(index + delta) else { return }
        let neighbour = section[index + delta]
        move(id, to: .account(neighbour.id))
    }

    @discardableResult
    func addGroup(named name: String) -> String {
        let unique = SidebarOrdering.uniqueName(name, in: layout.groups)
        layout.groups.append(unique)
        persistLayout()
        return unique
    }

    func renameGroup(_ old: String, to new: String) {
        let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = layout.groups.firstIndex(of: old), !trimmed.isEmpty, trimmed != old else { return }
        let name = SidebarOrdering.uniqueName(trimmed, in: layout.groups.filter { $0 != old })
        layout.groups[index] = name
        layout.collapsed = layout.collapsed.map { $0 == old ? name : $0 }
        for i in accounts.indices where accounts[i].group == old { accounts[i].group = name }
        persistLayout()
        persist()
    }

    /// Removes the group; its accounts stay, ungrouped.
    func removeGroup(_ name: String) {
        guard layout.groups.contains(name) else { return }
        let members = accounts(inGroup: name).map(\.id)
        for id in members { move(id, to: .groupEnd("")) }
        layout.groups.removeAll { $0 == name }
        layout.collapsed.removeAll { $0 == name }
        accounts = SidebarOrdering.ordered(accounts, groups: layout.groups)
        persistLayout()
        persist()
    }

    /// Puts group `name` before `other` (or last when `other` is nil).
    func moveGroup(_ name: String, before other: String?) {
        guard name != other, var groups = Optional(layout.groups), let from = groups.firstIndex(of: name) else { return }
        groups.remove(at: from)
        let to = other.flatMap { groups.firstIndex(of: $0) } ?? groups.count
        groups.insert(name, at: to)
        guard groups != layout.groups else { return }
        layout.groups = groups
        accounts = SidebarOrdering.ordered(accounts, groups: groups)
        persistLayout()
        persist()
    }

    func setCollapsed(_ group: String, _ collapsed: Bool) {
        layout.collapsed.removeAll { $0 == group }
        if collapsed { layout.collapsed.append(group) }
        persistLayout()
    }

    private func persistLayout() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(layout).write(to: layoutURL, options: .atomic)
        } catch {
            lastError = "無法儲存連線清單的排列：\(error.localizedDescription)"
        }
    }

    func account(_ id: UUID) -> Account? { accounts.first { $0.id == id } }

    func upsert(_ account: Account) {
        if let idx = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[idx] = account
        } else {
            accounts.append(account)
        }
        accounts = SidebarOrdering.ordered(accounts, groups: layout.groups)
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
