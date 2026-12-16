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
/// they live in the Keychain keyed by the account id.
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
                lastUsed: Date? = nil) {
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
        if kind == .sftp && sshAuthentication == .privateKey && privateKeyPath.isEmpty { return "請選擇私密金鑰檔案。" }
        return nil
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
    case protocolError(String)
    case server(code: Int, message: String)
    case hostKeyRejected(String)
    case missingConfiguration(String)
    case cancelled
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected: return "尚未連線。"
        case .authenticationFailed(let m): return "登入失敗：\(m)"
        case .protocolError(let m): return "通訊協定錯誤：\(m)"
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
