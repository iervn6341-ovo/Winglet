import Foundation
import Security

/// Stores secrets (passwords, passphrases, OAuth tokens) in the login Keychain.
public protocol SecretStore: AnyObject, Sendable {
    func read(_ key: String) -> Data?
    func write(_ key: String, _ data: Data?)
}

/// What a login secret unlocks. Kept apart, as Cyberduck does: the server's login password,
/// and the passphrase that decrypts a private key file on this Mac (never sent to the server).
public enum SecretKind: String, Sendable, CaseIterable {
    case password
    case passphrase

    func key(for account: UUID) -> String { "\(account.uuidString).\(rawValue)" }

    static func isLoginSecret(_ key: String) -> Bool {
        allCases.contains { key.hasSuffix(".\($0.rawValue)") }
    }
}

extension SecretStore {
    public func secret(_ kind: SecretKind, for account: UUID) -> String? {
        read(kind.key(for: account)).flatMap { String(data: $0, encoding: .utf8) }
    }

    public func setSecret(_ secret: String?, _ kind: SecretKind, for account: UUID) {
        write(kind.key(for: account), secret.flatMap { $0.isEmpty ? nil : Data($0.utf8) })
    }

    public func password(for account: UUID) -> String? { secret(.password, for: account) }

    public func setPassword(_ password: String?, for account: UUID) { setSecret(password, .password, for: account) }

    public func removeAll(for account: UUID) {
        for kind in SecretKind.allCases { write(kind.key(for: account), nil) }
        write("\(account.uuidString).oauth", nil)
    }
}

public final class KeychainStore: SecretStore, @unchecked Sendable {
    private let service: String

    public init(service: String = "CyberduckSwift") {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func read(_ key: String) -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    public func write(_ key: String, _ data: Data?) {
        let q = query(key)
        guard let data else {
            SecItemDelete(q as CFDictionary)
            return
        }
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Cyberduck Swift (\(key))"
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

/// Login secrets (passwords and key passphrases) handled the way Cyberduck does (`connection.login.keychain`, "Add to Keychain"):
/// a password entered for the running session is used first, then the Keychain if it is enabled.
/// Passwords written while the Keychain is disabled stay in memory until the app quits.
/// Other secrets (OAuth tokens, OAuth client secrets) always use the Keychain.
public final class CredentialStore: SecretStore, @unchecked Sendable {
    private let keychain: SecretStore
    private let lock = NSLock()
    private var session: [String: Data] = [:]
    private var keychainEnabled: Bool

    public init(keychain: SecretStore, useKeychain: Bool = true) {
        self.keychain = keychain
        self.keychainEnabled = useKeychain
    }

    /// Whether login passwords are read from and saved to the Keychain.
    public var useKeychain: Bool {
        get { lock.lock(); defer { lock.unlock() }; return keychainEnabled }
        set { lock.lock(); keychainEnabled = newValue; lock.unlock() }
    }

    private static func isPassword(_ key: String) -> Bool { SecretKind.isLoginSecret(key) }

    public func read(_ key: String) -> Data? {
        guard Self.isPassword(key) else { return keychain.read(key) }
        lock.lock()
        let remembered = session[key]
        let enabled = keychainEnabled
        lock.unlock()
        return remembered ?? (enabled ? keychain.read(key) : nil)
    }

    /// Saving a password goes to the Keychain when enabled, otherwise to the session.
    /// Writing nil forgets the password everywhere.
    public func write(_ key: String, _ data: Data?) {
        guard Self.isPassword(key) else { keychain.write(key, data); return }
        lock.lock()
        session[key] = nil
        let enabled = keychainEnabled
        if data != nil && !enabled { session[key] = data }
        lock.unlock()
        if data == nil || enabled { keychain.write(key, data) }
    }

    /// Tries `password` for this session without touching the Keychain (used while logging in;
    /// a saved copy stays until the login succeeds and the user's choice is applied).
    public func useForSession(_ password: String, _ kind: SecretKind = .password, for account: UUID) {
        lock.lock()
        session[kind.key(for: account)] = Data(password.utf8)
        lock.unlock()
    }

    /// Drops the password tried for this session (the Keychain is not touched).
    public func forgetSession(_ kind: SecretKind = .password, for account: UUID) {
        lock.lock()
        session[kind.key(for: account)] = nil
        lock.unlock()
    }

    /// Uses `password` until the app quits without saving it, and removes any saved copy.
    public func rememberForSession(_ password: String?, _ kind: SecretKind = .password, for account: UUID) {
        let key = kind.key(for: account)
        keychain.write(key, nil)
        lock.lock()
        session[key] = password.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
        lock.unlock()
    }

    /// Whether a password for `account` is saved in the Keychain (regardless of the session copy).
    public func hasSavedPassword(_ kind: SecretKind = .password, for account: UUID) -> Bool {
        useKeychain && keychain.read(kind.key(for: account)) != nil
    }
}

/// In-memory store used by tests.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()
    public init() {}
    public func read(_ key: String) -> Data? { lock.lock(); defer { lock.unlock() }; return values[key] }
    public func write(_ key: String, _ data: Data?) { lock.lock(); values[key] = data; lock.unlock() }
}

/// Application Support folder for the Swift app.
public enum AppPaths {
    /// `CYBERDUCK_SWIFT_SUPPORT_DIR` points a development or review build at its own data folder.
    public static var supportDirectory: URL {
        let dir: URL
        if let custom = ProcessInfo.processInfo.environment["CYBERDUCK_SWIFT_SUPPORT_DIR"], !custom.isEmpty {
            dir = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            dir = base.appendingPathComponent("Cyberduck Swift", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Persists the list of accounts as JSON. Contains no secrets.
public final class AccountRepository {
    private let url: URL

    public init(url: URL = AppPaths.supportDirectory.appendingPathComponent("accounts.json")) {
        self.url = url
    }

    public func load() -> [Account] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([Account].self, from: data)) ?? []
    }

    public func save(_ accounts: [Account]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(accounts).write(to: url, options: .atomic)
    }
}

/// Trust-on-first-use store of SSH host key fingerprints ("host:port" -> "SHA256:...").
public final class HostKeyStore: @unchecked Sendable {
    private let url: URL
    private var entries: [String: String]
    private let lock = NSLock()

    public init(url: URL = AppPaths.supportDirectory.appendingPathComponent("known_hosts.json")) {
        self.url = url
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    public func fingerprint(host: String, port: Int) -> String? {
        lock.lock(); defer { lock.unlock() }
        return entries["\(host.lowercased()):\(port)"]
    }

    public func trust(host: String, port: Int, fingerprint: String) {
        lock.lock()
        entries["\(host.lowercased()):\(port)"] = fingerprint
        let snapshot = entries
        lock.unlock()
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
