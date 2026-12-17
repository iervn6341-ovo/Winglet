import Foundation

/// The kind of remote service an account connects to.
public enum ConnectionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case sftp
    case ftp
    case ftpsExplicit
    case ftpsImplicit
    case googleDrive
    case dropbox
    case oneDrive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sftp: return "SFTP（SSH 檔案傳輸）"
        case .ftp: return "FTP"
        case .ftpsExplicit: return "FTPS（明確 TLS）"
        case .ftpsImplicit: return "FTPS（隱含 TLS）"
        case .googleDrive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .oneDrive: return "OneDrive"
        }
    }

    public var shortName: String {
        switch self {
        case .sftp: return "SFTP"
        case .ftp: return "FTP"
        case .ftpsExplicit, .ftpsImplicit: return "FTPS"
        case .googleDrive: return "Google Drive"
        case .dropbox: return "Dropbox"
        case .oneDrive: return "OneDrive"
        }
    }

    public var symbolName: String {
        switch self {
        case .sftp: return "terminal"
        case .ftp, .ftpsExplicit, .ftpsImplicit: return "server.rack"
        case .googleDrive: return "externaldrive.connected.to.line.below"
        case .dropbox: return "shippingbox"
        case .oneDrive: return "cloud"
        }
    }

    public var isCloud: Bool {
        switch self {
        case .googleDrive, .dropbox, .oneDrive: return true
        default: return false
        }
    }

    public var defaultPort: Int {
        switch self {
        case .sftp: return 22
        case .ftp, .ftpsExplicit: return 21
        case .ftpsImplicit: return 990
        default: return 443
        }
    }

    public var oauthProvider: OAuthProvider? {
        switch self {
        case .googleDrive: return .google
        case .dropbox: return .dropbox
        case .oneDrive: return .microsoft
        default: return nil
        }
    }
}

public enum SSHAuthentication: String, Codable, CaseIterable, Sendable {
    case password
    case privateKey
}

/// A saved connection ("bookmark" in Cyberduck terms). Secrets are never stored here;
/// passwords live in the Keychain (or only in memory) keyed by the account id.
public struct Account: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: ConnectionKind
    public var host: String
    public var port: Int
    public var username: String
    public var sshAuthentication: SSHAuthentication
    public var privateKeyPath: String
    public var initialPath: String
    /// The signed-in identity for cloud accounts (usually an e-mail address).
    public var cloudIdentity: String
    public var lastUsed: Date?
    /// Save the login password in the Keychain ("Add to Keychain"). When off, the password is asked
    /// for on connect and kept only until the app quits.
    public var savePassword: Bool
    /// The sidebar group the account is listed in; empty when it is in no group.
    public var group: String

    public init(id: UUID = UUID(),
                name: String = "",
                kind: ConnectionKind = .sftp,
                host: String = "",
                port: Int? = nil,
                username: String = "",
                sshAuthentication: SSHAuthentication = .password,
                privateKeyPath: String = "",
                initialPath: String = "",
                cloudIdentity: String = "",
                lastUsed: Date? = nil,
                savePassword: Bool = true,
                group: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port ?? kind.defaultPort
        self.username = username
        self.sshAuthentication = sshAuthentication
        self.privateKeyPath = privateKeyPath
        self.initialPath = initialPath
        self.cloudIdentity = cloudIdentity
        self.lastUsed = lastUsed
        self.savePassword = savePassword
        self.group = group
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, host, port, username, sshAuthentication, privateKeyPath, initialPath,
             cloudIdentity, lastUsed, savePassword, group
    }

    /// Accounts saved before `savePassword` existed load with the old behaviour (saved).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(ConnectionKind.self, forKey: .kind)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(Int.self, forKey: .port)
        username = try c.decode(String.self, forKey: .username)
        sshAuthentication = try c.decode(SSHAuthentication.self, forKey: .sshAuthentication)
        privateKeyPath = try c.decode(String.self, forKey: .privateKeyPath)
        initialPath = try c.decode(String.self, forKey: .initialPath)
        cloudIdentity = try c.decode(String.self, forKey: .cloudIdentity)
        lastUsed = try c.decodeIfPresent(Date.self, forKey: .lastUsed)
        savePassword = try c.decodeIfPresent(Bool.self, forKey: .savePassword) ?? true
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
    }

    /// The account logs in with a password that must be known before connecting
    /// (anonymous FTP and private keys without a passphrase need none).
    public var needsPasswordToConnect: Bool {
        switch kind {
        case .sftp: return sshAuthentication == .password
        case .ftp, .ftpsExplicit, .ftpsImplicit: return !username.isEmpty
        case .googleDrive, .dropbox, .oneDrive: return false
        }
    }

    /// Whether asking for the password (or key passphrase) again can fix `error`.
    public func shouldPromptForPassword(after error: Error) -> Bool {
        switch error as? DuckError {
        case .passphraseRequired?:
            return kind == .sftp && sshAuthentication == .privateKey
        case .authenticationFailed?:
            switch kind {
            case .sftp: return sshAuthentication == .password
            case .ftp, .ftpsExplicit, .ftpsImplicit: return !username.isEmpty
            case .googleDrive, .dropbox, .oneDrive: return false
            }
        default:
            return false
        }
    }

    /// The secret this account logs in with: the server password, or the private key's passphrase.
    public var secretKind: SecretKind {
        kind == .sftp && sshAuthentication == .privateKey ? .passphrase : .password
    }

    /// Label for the secret: password, or the private key's passphrase.
    public var secretLabel: String {
        secretKind == .passphrase ? "金鑰密語" : "密碼"
    }

    /// Name shown in the sidebar and the window tab.
    public var displayName: String {
        if !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        if kind.isCloud {
            return cloudIdentity.isEmpty ? kind.shortName : "\(kind.shortName) – \(cloudIdentity)"
        }
        if username.isEmpty { return host }
        return "\(username)@\(host)"
    }

    public var subtitle: String {
        if kind.isCloud { return cloudIdentity.isEmpty ? "尚未登入" : cloudIdentity }
        let defaultPort = port == kind.defaultPort
        return defaultPort ? "\(kind.shortName) · \(host)" : "\(kind.shortName) · \(host):\(port)"
    }

    /// Validation used by the editor before saving.
    public var validationMessage: String? {
        if kind.isCloud { return nil }
        if host.trimmingCharacters(in: .whitespaces).isEmpty { return "請輸入伺服器位址。" }
        if !(1...65535).contains(port) { return "連接埠必須介於 1 到 65535。" }
        if kind == .sftp && username.isEmpty { return "SFTP 需要使用者名稱。" }
        return nil
    }

    /// Keys tried when no private key is chosen, in OpenSSH's order.
    public static let defaultPrivateKeyPaths = ["~/.ssh/id_ed25519", "~/.ssh/id_rsa"]

    /// The private key file to use: the chosen one, otherwise the first default key that exists.
    public func resolvedPrivateKeyPath(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        let chosen = privateKeyPath.trimmingCharacters(in: .whitespaces)
        if !chosen.isEmpty { return (chosen as NSString).expandingTildeInPath }
        return Self.defaultPrivateKeyPaths.map { ($0 as NSString).expandingTildeInPath }.first(where: fileExists)
    }
}

/// A file or folder on the remote side.
public struct RemoteItem: Identifiable, Hashable, Sendable {
    /// Provider-specific identifier: the absolute path for SFTP/FTP/Dropbox,
    /// the file id for Google Drive and OneDrive.
    public var id: String
    public var name: String
    public var isDirectory: Bool
    public var size: Int64?
    public var modified: Date?
    public var permissions: String?
    /// Provider specific type information (e.g. Google Docs mime type).
    public var contentType: String?

    /// `contentType` of a symbolic link (SFTP, FTP). `isDirectory` then says whether it opens like a folder.
    public static let symlinkContentType = "symlink"
    public var isSymbolicLink: Bool { contentType == Self.symlinkContentType }

    public init(id: String, name: String, isDirectory: Bool, size: Int64? = nil,
                modified: Date? = nil, permissions: String? = nil, contentType: String? = nil) {
        self.id = id
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.permissions = permissions
        self.contentType = contentType
    }
}

public enum DuckError: LocalizedError, Equatable {
    case notConnected
    case authenticationFailed(String)
    /// The private key could not be loaded without (the right) passphrase.
    case passphraseRequired(String)
    case protocolError(String)
    /// Could not connect or log in for a reason the app cannot pin down: check the connection details.
    case connectionFailed(String)
    case server(code: Int, message: String)
    case hostKeyRejected(String)
    case missingConfiguration(String)
    case cancelled
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "尚未連線。"
        case .authenticationFailed(let m): return "登入失敗：\(m)"
        case .passphraseRequired(let m): return "登入失敗：\(m)"
        case .protocolError(let m): return "通訊協定錯誤：\(m)"
        case .connectionFailed(let m): return "連線失敗：\(m)"
        case .server(let code, let message): return "伺服器回應錯誤（\(code)）：\(message)"
        case .hostKeyRejected(let m): return "主機金鑰未被信任：\(m)"
        case .missingConfiguration(let m): return m
        case .cancelled: return "已取消。"
        case .unsupported(let m): return "不支援：\(m)"
        }
    }
}

/// Join helpers for POSIX-style remote paths.
public enum RemotePath {
    public static func join(_ parent: String, _ name: String) -> String {
        if parent.isEmpty || parent == "/" { return "/" + name }
        return parent.hasSuffix("/") ? parent + name : parent + "/" + name
    }

    /// "/home/ubuntu" → the folders "/", "/home" and "/home/ubuntu", for breadcrumbs from the root.
    public static func ancestry(of folder: RemoteItem) -> [RemoteItem] {
        guard folder.id.hasPrefix("/") else { return [folder] }
        var result = [RemoteItem(id: "/", name: "/", isDirectory: true)]
        var current = ""
        for part in folder.id.split(separator: "/") {
            current += "/" + part
            result.append(RemoteItem(id: current, name: String(part), isDirectory: true))
        }
        if result.count > 1 { result[result.count - 1] = folder }
        return result
    }

    public static func parent(of path: String) -> String {
        guard path != "/", !path.isEmpty else { return "/" }
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let idx = trimmed.lastIndex(of: "/") else { return "/" }
        let p = String(trimmed[..<idx])
        return p.isEmpty ? "/" : p
    }

    public static func lastComponent(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed.split(separator: "/").last.map(String.init) ?? "/"
    }

    /// Rejects names that would escape the current directory.
    public static func isValidName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespaces)
        return !n.isEmpty && n != "." && n != ".." && !n.contains("/") && !n.contains("\0")
    }
}

/// How the sidebar's connection list is arranged: the groups in order and which are collapsed.
/// The accounts' own order is the order they are saved in.
public struct SidebarLayout: Codable, Equatable, Sendable {
    public var groups: [String]
    public var collapsed: [String]

    public init(groups: [String] = [], collapsed: [String] = []) {
        self.groups = groups
        self.collapsed = collapsed
    }
}

/// Reordering and grouping of the connection list, kept apart from the UI so it can be tested.
public enum SidebarOrdering {
    /// Accounts in display order: ungrouped first, then each group in `groups` order.
    /// An account naming a group that no longer exists is shown as ungrouped.
    public static func ordered(_ accounts: [Account], groups: [String]) -> [Account] {
        let known = Set(groups)
        var result = accounts.filter { $0.group.isEmpty || !known.contains($0.group) }
        for group in groups { result += accounts.filter { $0.group == group } }
        return result
    }

    public enum Target: Equatable, Sendable {
        /// Next to another account: before it, or after it when dragged from above.
        case account(UUID)
        /// To the top of a group ("" is the ungrouped section).
        case groupStart(String)
        /// To the end of a group.
        case groupEnd(String)
    }

    /// `accounts` with `id` moved to `target`, already in display order.
    public static func move(_ id: UUID, to target: Target, in accounts: [Account], groups: [String]) -> [Account] {
        var list = ordered(accounts, groups: groups)
        guard let from = list.firstIndex(where: { $0.id == id }) else { return list }
        if case .account(let other) = target, other == id { return list }
        var moving = list.remove(at: from)
        let known = Set(groups)
        func normalized(_ group: String) -> String { known.contains(group) ? group : "" }
        let index: Int
        switch target {
        case .account(let other):
            guard let to = list.firstIndex(where: { $0.id == other }) else { return ordered(accounts, groups: groups) }
            moving.group = normalized(list[to].group)
            // Dragged downwards past a row in the same group: it goes after that row.
            let sameGroup = normalized(accounts.first { $0.id == id }?.group ?? "") == moving.group
            index = sameGroup && from <= to ? to + 1 : to
        case .groupStart(let group):
            moving.group = normalized(group)
            index = list.firstIndex { normalized($0.group) == moving.group } ?? insertionPoint(for: moving.group, in: list, groups: groups)
        case .groupEnd(let group):
            moving.group = normalized(group)
            index = (list.lastIndex { normalized($0.group) == moving.group }).map { $0 + 1 }
                ?? insertionPoint(for: moving.group, in: list, groups: groups)
        }
        list.insert(moving, at: min(max(index, 0), list.count))
        return ordered(list, groups: groups)
    }

    /// Where an empty group's first account goes: after every earlier section.
    private static func insertionPoint(for group: String, in list: [Account], groups: [String]) -> Int {
        guard let position = groups.firstIndex(of: group) else { return 0 }
        let earlier = Set(groups.prefix(position))
        let known = Set(groups)
        return list.filter { $0.group.isEmpty || !known.contains($0.group) || earlier.contains($0.group) }.count
    }

    /// A group name not yet in `groups`: "新群組", "新群組 2", ...
    public static func uniqueName(_ base: String, in groups: [String]) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "新群組" : trimmed
        guard groups.contains(name) else { return name }
        var n = 2
        while groups.contains("\(name) \(n)") { n += 1 }
        return "\(name) \(n)"
    }
}

/// A short reason for a network failure, instead of a raw system or NIO error dump.
public enum NetworkErrorText {
    public static func describe(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == kCFErrorDomainCFNetwork as String {
            switch ns.code {
            case 2: return "找不到主機"                       // kCFHostErrorUnknown: the name did not resolve
            case -2102, -1001: return "連線逾時"
            default: break
            }
        }
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case ECONNREFUSED: return "連線被拒絕"
            case ETIMEDOUT: return "連線逾時"
            case EHOSTUNREACH, ENETUNREACH: return "網路無法連到主機"
            case ECONNRESET: return "伺服器關閉了連線"
            default: break
            }
        }
        let text = String(describing: error).lowercased()
        if text.contains("refused") { return "連線被拒絕" }
        if text.contains("timeout") || text.contains("timed out") { return "連線逾時" }
        if text.contains("unknown host") || text.contains("nodename nor servname") || text.contains("resolve") {
            return "找不到主機"
        }
        if text.contains("unreachable") { return "網路無法連到主機" }
        if text.contains("closed") || text.contains("eof") { return "伺服器關閉了連線" }
        let raw = ns.localizedDescription
        return raw.count > 120 ? String(raw.prefix(120)) + "…" : raw
    }
}
