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
    /// Name a downloaded file receives locally (Google Docs are exported with an extension).
    func localName(for item: RemoteItem) -> String
}

extension RemoteFileSystem {
    public func localName(for item: RemoteItem) -> String { item.name }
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
