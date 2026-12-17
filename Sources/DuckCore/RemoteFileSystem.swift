import Foundation

/// Progress callback: bytes transferred so far.
public typealias ProgressHandler = @Sendable (Int64) -> Void

/// Receives protocol transcript lines (commands / responses) for the log page.
public protocol TranscriptSink: AnyObject, Sendable {
    func log(_ direction: TranscriptDirection, _ line: String)
}

public enum TranscriptDirection: Sendable {
    case request, response, info
}

/// Common interface every protocol implements. Mirrors the Cyberduck "features"
/// (ListService, Read, Write, Directory, Delete, Move) in one small Swift protocol.
public protocol RemoteFileSystem: AnyObject {
    /// The folder shown after connecting.
    var home: RemoteItem { get }

    func connect() async throws
    func disconnect() async

    func list(_ directory: RemoteItem) async throws -> [RemoteItem]
    func download(_ item: RemoteItem, to localURL: URL, progress: @escaping ProgressHandler) async throws
    func upload(from localURL: URL, into directory: RemoteItem, progress: @escaping ProgressHandler) async throws
    func createDirectory(named name: String, in directory: RemoteItem) async throws
    func delete(_ item: RemoteItem) async throws
    func rename(_ item: RemoteItem, in directory: RemoteItem, to newName: String) async throws
    /// Moves `item` (now in `directory`) into `destination`, keeping its name.
    func move(_ item: RemoteItem, from directory: RemoteItem, to destination: RemoteItem) async throws
    /// Copies `item` into `destination` as `name` on the server. Returns false when the service has
    /// no server-side copy for this item; `RemoteCopy` then downloads and uploads it instead.
    func copyOnServer(_ item: RemoteItem, to destination: RemoteItem, as name: String) async throws -> Bool
    /// Name a downloaded file receives locally (Google Docs are exported with an extension).
    func localName(for item: RemoteItem) -> String
}

extension RemoteFileSystem {
    public func localName(for item: RemoteItem) -> String { item.name }
    public func copyOnServer(_ item: RemoteItem, to destination: RemoteItem, as name: String) async throws -> Bool { false }
}

/// Copying and moving between folders, on one connection or between two (tabs).
public enum RemoteCopy {
    /// Copies `item` from `source` into `destination` on `target` as `name`: server-side when the
    /// service can, otherwise through a temporary local file; folders are created and filled one item at a time.
    public static func copy(_ item: RemoteItem, from source: RemoteFileSystem, into destination: RemoteItem,
                            on target: RemoteFileSystem, as name: String,
                            progress: @escaping ProgressHandler = { _ in }) async throws {
        try Task.checkCancellation()
        if source === target, try await source.copyOnServer(item, to: destination, as: name) { return }
        if item.isDirectory {
            try await target.createDirectory(named: name, in: destination)
            guard let folder = try await target.list(destination).first(where: { $0.isDirectory && $0.name == name }) else {
                throw DuckError.protocolError("建立資料夾「\(name)」後找不到它")
            }
            for child in try await source.list(item) {
                try await copy(child, from: source, into: folder, on: target, as: child.name, progress: progress)
            }
            return
        }
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("Winglet Copy", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let local = staging.appendingPathComponent(name)
        try await source.download(item, to: local, progress: progress)
        try await target.upload(from: local, into: destination, progress: progress)
    }

    /// A name for a copy that does not clash with `existing`, the way Finder names copies:
    /// "report 拷貝.txt", then "report 拷貝 2.txt", ...
    public static func copyName(for name: String, isDirectory: Bool, existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        let ns = name as NSString
        let ext = isDirectory ? "" : ns.pathExtension
        let base = ext.isEmpty ? name : ns.deletingPathExtension
        func make(_ n: Int) -> String {
            let stem = n == 1 ? "\(base) 拷貝" : "\(base) 拷貝 \(n)"
            return ext.isEmpty ? stem : "\(stem).\(ext)"
        }
        var n = 1
        while existing.contains(make(n)) { n += 1 }
        return make(n)
    }
}

/// Cloud services report who is signed in.
public protocol CloudIdentityProviding {
    func identity() async throws -> String
}

extension GoogleDriveFileSystem: CloudIdentityProviding {}
extension DropboxFileSystem: CloudIdentityProviding {}
extension OneDriveFileSystem: CloudIdentityProviding {}

/// Builds the right implementation for an account.
public enum FileSystemFactory {
    public static func make(for account: Account,
                            secrets: SecretStore,
                            oauthConfig: OAuthAppConfigStore,
                            hostKeys: HostKeyStore,
                            hostKeyPrompt: @escaping HostKeyPrompt,
                            transcript: TranscriptSink?) throws -> RemoteFileSystem {
        switch account.kind {
        case .sftp:
            return SFTPFileSystem(account: account, secrets: secrets, hostKeys: hostKeys,
                                  hostKeyPrompt: hostKeyPrompt, transcript: transcript)
        case .ftp, .ftpsExplicit, .ftpsImplicit:
            return FTPFileSystem(account: account, password: secrets.password(for: account.id) ?? "",
                                 transcript: transcript)
        case .googleDrive, .dropbox, .oneDrive:
            guard let provider = account.kind.oauthProvider else { throw DuckError.unsupported(account.kind.rawValue) }
            let session = OAuthSession(provider: provider, accountID: account.id,
                                       config: oauthConfig.config(for: provider), secrets: secrets)
            let http = AuthorizedHTTP(session: session, transcript: transcript)
            switch account.kind {
            case .googleDrive: return GoogleDriveFileSystem(http: http)
            case .dropbox: return DropboxFileSystem(http: http)
            default: return OneDriveFileSystem(http: http)
            }
        }
    }
}

/// Recursively deletes a directory using only list/delete of files — for protocols
/// whose delete only removes empty folders.
enum RecursiveDelete {
    static func run(_ item: RemoteItem,
                    list: (RemoteItem) async throws -> [RemoteItem],
                    deleteFile: (RemoteItem) async throws -> Void,
                    deleteEmptyDirectory: (RemoteItem) async throws -> Void) async throws {
        if item.isDirectory {
            for child in try await list(item) {
                try Task.checkCancellation()
                try await run(child, list: list, deleteFile: deleteFile, deleteEmptyDirectory: deleteEmptyDirectory)
            }
            try await deleteEmptyDirectory(item)
        } else {
            try await deleteFile(item)
        }
    }
}
