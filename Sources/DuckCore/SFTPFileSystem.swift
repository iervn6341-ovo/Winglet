import Foundation
import Citadel
import Crypto
import NIOCore
import NIOSSH

/// Asks the user whether to trust a host key. `previous` is the stored fingerprint when the key changed.
public typealias HostKeyPrompt = @Sendable (_ host: String, _ port: Int, _ fingerprint: String, _ previous: String?) async -> Bool

/// SHA256 fingerprint in OpenSSH notation.
public func sshFingerprint(_ key: NIOSSHPublicKey) -> String {
    let openSSH = String(openSSHPublicKey: key)
    let parts = openSSH.split(separator: " ")
    let blob = parts.count > 1 ? Data(base64Encoded: String(parts[1])) ?? Data(openSSH.utf8) : Data(openSSH.utf8)
    let digest = Data(SHA256.hash(data: blob)).base64EncodedString()
    return "SHA256:" + digest.replacingOccurrences(of: "=", with: "")
}

/// Trust-on-first-use host key validation backed by `HostKeyStore`.
final class TOFUHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let host: String
    let port: Int
    let store: HostKeyStore
    let prompt: HostKeyPrompt
    let transcript: TranscriptSink?

    init(host: String, port: Int, store: HostKeyStore, prompt: @escaping HostKeyPrompt, transcript: TranscriptSink?) {
        self.host = host
        self.port = port
        self.store = store
        self.prompt = prompt
        self.transcript = transcript
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let fingerprint = sshFingerprint(hostKey)
        transcript?.log(.info, "主機金鑰 \(fingerprint)")
        let known = store.fingerprint(host: host, port: port)
        if known == fingerprint {
            validationCompletePromise.succeed(())
            return
        }
        let host = self.host, port = self.port, store = self.store, prompt = self.prompt
        Task {
            if await prompt(host, port, fingerprint, known) {
                store.trust(host: host, port: port, fingerprint: fingerprint)
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(DuckError.hostKeyRejected(fingerprint))
            }
        }
    }
}

public final class SFTPFileSystem: RemoteFileSystem {
    private let account: Account
    private let secrets: SecretStore
    private let hostKeys: HostKeyStore
    private let hostKeyPrompt: HostKeyPrompt
    private weak var transcript: TranscriptSink?
    private var client: SSHClient?
    private var sftp: SFTPClient?
    public private(set) var home = RemoteItem(id: "/", name: "/", isDirectory: true)

    static let chunkSize: UInt32 = 32 * 1024

    public init(account: Account, secrets: SecretStore, hostKeys: HostKeyStore,
                hostKeyPrompt: @escaping HostKeyPrompt, transcript: TranscriptSink?) {
        self.account = account
        self.secrets = secrets
        self.hostKeys = hostKeys
        self.hostKeyPrompt = hostKeyPrompt
        self.transcript = transcript
    }

    private func authenticationMethod() throws -> SSHAuthenticationMethod {
        switch account.sshAuthentication {
        case .password:
            return .passwordBased(username: account.username, password: secrets.password(for: account.id) ?? "")
        case .privateKey:
            guard let path = account.resolvedPrivateKeyPath() else {
                throw DuckError.authenticationFailed(
                    "找不到私密金鑰：未指定路徑，且 \(Account.defaultPrivateKeyPaths.joined(separator: "、")) 都不存在。")
            }
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
                throw DuckError.authenticationFailed("無法讀取私密金鑰 \(path)")
            }
            transcript?.log(.info, "使用私密金鑰 \((path as NSString).abbreviatingWithTildeInPath)")
            // The key's own passphrase, stored apart from the login password.
            let secret = secrets.secret(.passphrase, for: account.id) ?? ""
            let passphrase = secret.isEmpty ? nil : Data(secret.utf8)
            if let key = try? Curve25519.Signing.PrivateKey(sshEd25519: text, decryptionKey: passphrase) {
                return .ed25519(username: account.username, privateKey: key)
            }
            if let key = try? Insecure.RSA.PrivateKey(sshRsa: text, decryptionKey: passphrase) {
                return .rsa(username: account.username, privateKey: key)
            }
            // A key protected by a passphrase fails to load without the right one; asking again can help.
            throw DuckError.passphraseRequired(passphrase == nil
                ? "無法載入私密金鑰；如果金鑰有密語保護，請輸入金鑰密語（支援 OpenSSH 格式的 Ed25519 與 RSA）。"
                : "金鑰密語不正確，或私密金鑰格式不受支援（支援 OpenSSH 格式的 Ed25519 與 RSA）。")
        }
    }

    public func connect() async throws {
        transcript?.log(.info, "連線至 \(account.host):\(account.port)…")
        let validator = TOFUHostKeyValidator(host: account.host, port: account.port, store: hostKeys,
                                             prompt: hostKeyPrompt, transcript: transcript)
        let client: SSHClient
        do {
            client = try await SSHClient.connect(host: account.host, port: account.port,
                                                 authenticationMethod: try authenticationMethod(),
                                                 hostKeyValidator: .custom(validator),
                                                 reconnect: .never)
        } catch let error as DuckError {
            throw error
        } catch SSHClientError.allAuthenticationOptionsFailed {
            throw DuckError.authenticationFailed(account.sshAuthentication == .password
                ? "使用者名稱或密碼不正確。" : "伺服器不接受這把私密金鑰。")
        } catch {
            // Network and protocol failures are not login failures: no password prompt for these.
            throw DuckError.protocolError(String(describing: error))
        }
        self.client = client
        let sftp = try await client.openSFTP()
        self.sftp = sftp
        let start = account.initialPath.isEmpty ? "." : account.initialPath
        let path = (try? await sftp.getRealPath(atPath: start)) ?? "/"
        home = RemoteItem(id: path, name: RemotePath.lastComponent(path), isDirectory: true)
        transcript?.log(.info, "已登入，起始目錄 \(path)")
    }

    public func disconnect() async {
        try? await sftp?.close()
        try? await client?.close()
        sftp = nil
        client = nil
        transcript?.log(.info, "已中斷連線")
    }

    private func requireSFTP() throws -> SFTPClient {
        guard let sftp else { throw DuckError.notConnected }
        return sftp
    }

    public func list(_ directory: RemoteItem) async throws -> [RemoteItem] {
        let sftp = try requireSFTP()
        transcript?.log(.request, "READDIR \(directory.id)")
        let names = try await sftp.listDirectory(atPath: directory.id)
        var items: [RemoteItem] = []
        for component in names.flatMap(\.components) {
            if component.filename == "." || component.filename == ".." { continue }
            let path = RemotePath.join(directory.id, component.filename)
            var attributes = component.attributes
            let mode = attributes.permissions ?? 0
            var isDir = (mode & 0o170000) == 0o040000
            if (mode & 0o170000) == 0o120000, let target = try? await sftp.getAttributes(at: path) {
                // Follow symbolic links to decide whether they can be opened as folders.
                attributes = target
                isDir = ((target.permissions ?? 0) & 0o170000) == 0o040000
            }
            items.append(RemoteItem(id: path, name: component.filename, isDirectory: isDir,
                                    size: attributes.size.map { Int64($0) },
                                    modified: attributes.accessModificationTime?.modificationTime,
                                    permissions: attributes.permissions.map(Self.permissionString)))
        }
        transcript?.log(.response, "\(items.count) 個項目")
        return items
    }

    public func download(_ item: RemoteItem, to localURL: URL, progress: @escaping ProgressHandler) async throws {
        let sftp = try requireSFTP()
        transcript?.log(.request, "OPEN(read) \(item.id)")
        let file = try await sftp.openFile(filePath: item.id, flags: .read)
        FileManager.default.createFile(atPath: localURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }
        var offset: UInt64 = 0
        do {
            while true {
                try Task.checkCancellation()
                var buffer = try await file.read(from: offset, length: Self.chunkSize)
                guard buffer.readableBytes > 0, let bytes = buffer.readBytes(length: buffer.readableBytes) else { break }
                try handle.write(contentsOf: bytes)
                offset += UInt64(bytes.count)
                progress(Int64(offset))
            }
        } catch {
            try? await file.close()
            throw error
        }
        try await file.close()
    }

    public func upload(from localURL: URL, into directory: RemoteItem, progress: @escaping ProgressHandler) async throws {
        let sftp = try requireSFTP()
        let path = RemotePath.join(directory.id, localURL.lastPathComponent)
        transcript?.log(.request, "OPEN(write) \(path)")
        let file = try await sftp.openFile(filePath: path, flags: [.write, .create, .truncate])
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }
        var offset: UInt64 = 0
        do {
            while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                try await file.write(ByteBuffer(bytes: data), at: offset)
                offset += UInt64(data.count)
                progress(Int64(offset))
            }
        } catch {
            try? await file.close()
            throw error
        }
        try await file.close()
    }

    public func createDirectory(named name: String, in directory: RemoteItem) async throws {
        let path = RemotePath.join(directory.id, name)
        transcript?.log(.request, "MKDIR \(path)")
        try await requireSFTP().createDirectory(atPath: path)
    }

    public func delete(_ item: RemoteItem) async throws {
        let sftp = try requireSFTP()
        try await RecursiveDelete.run(item, list: { try await self.list($0) },
                                      deleteFile: { file in
                                          self.transcript?.log(.request, "REMOVE \(file.id)")
                                          try await sftp.remove(at: file.id)
                                      },
                                      deleteEmptyDirectory: { dir in
                                          self.transcript?.log(.request, "RMDIR \(dir.id)")
                                          try await sftp.rmdir(at: dir.id)
                                      })
    }

    public func rename(_ item: RemoteItem, in directory: RemoteItem, to newName: String) async throws {
        let target = RemotePath.join(RemotePath.parent(of: item.id), newName)
        transcript?.log(.request, "RENAME \(item.id) → \(target)")
        try await requireSFTP().rename(at: item.id, to: target)
    }

    static func permissionString(_ mode: UInt32) -> String {
        let type: Character
        switch mode & 0o170000 {
        case 0o040000: type = "d"
        case 0o120000: type = "l"
        default: type = "-"
        }
        let flags: [(UInt32, Character)] = [(0o400, "r"), (0o200, "w"), (0o100, "x"),
                                            (0o040, "r"), (0o020, "w"), (0o010, "x"),
                                            (0o004, "r"), (0o002, "w"), (0o001, "x")]
        return String(type) + String(flags.map { mode & $0.0 != 0 ? $0.1 : "-" })
    }
}
