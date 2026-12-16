import Foundation
import Security

/// Stores secrets (passwords, passphrases, OAuth tokens) in the login Keychain.
public protocol SecretStore: AnyObject, Sendable {
    func read(_ key: String) -> Data?
    func write(_ key: String, _ data: Data?)
}

extension SecretStore {
    public func password(for account: UUID) -> String? {
        read("\(account.uuidString).password").flatMap { String(data: $0, encoding: .utf8) }
    }

    public func setPassword(_ password: String?, for account: UUID) {
        write("\(account.uuidString).password", password.flatMap { $0.isEmpty ? nil : Data($0.utf8) })
    }

    public func removeAll(for account: UUID) {
        write("\(account.uuidString).password", nil)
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
