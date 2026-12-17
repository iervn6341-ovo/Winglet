import Foundation

/// FTP / FTPS file system. Browsing shares one control connection on a serial queue;
/// every transfer opens its own connection so several can run in parallel with browsing.
public final class FTPFileSystem: RemoteFileSystem {
    private let account: Account
    private let password: String
    private weak var transcript: TranscriptSink?
    private let queue = DispatchQueue(label: "ftp.browse")
    private var browse: FTPConnection?
    public private(set) var home = RemoteItem(id: "/", name: "/", isDirectory: true)

    public init(account: Account, password: String, transcript: TranscriptSink?) {
        self.account = account
        self.password = password
        self.transcript = transcript
    }

    private var security: FTPSecurity {
        switch account.kind {
        case .ftpsExplicit: return .explicit
        case .ftpsImplicit: return .implicit
        default: return .none
        }
    }

    private func makeConnection(cancel: CancellationFlag) throws -> FTPConnection {
        let c = FTPConnection(host: account.host, port: account.port, security: security,
                              cancel: cancel, transcript: transcript)
        try c.connect(username: account.username, password: password)
        return c
    }

    /// Runs blocking work on `queue`, bridging Swift task cancellation into the socket loop.
    private func run<T>(on queue: DispatchQueue, _ work: @escaping (CancellationFlag) throws -> T) async throws -> T {
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
                queue.async {
                    cont.resume(with: Result { try work(flag) })
                }
            }
        } onCancel: {
            flag.cancel()
        }
    }

    /// Uses the browse connection, reconnecting once if the server dropped an idle session.
    private func withBrowse<T>(_ work: @escaping (FTPConnection) throws -> T) async throws -> T {
        try await run(on: queue) { flag in
            func connection() throws -> FTPConnection {
                if let b = self.browse, b.isOpen { return b }
                self.browse?.close()
                let c = try self.makeConnection(cancel: flag)
                self.browse = c
                return c
            }
            do {
                return try work(try connection())
            } catch DuckError.protocolError(let message) where message.contains("關閉") {
                self.browse = nil
                return try work(try connection())
            }
        }
    }

    public func connect() async throws {
        transcript?.log(.info, "連線至 \(account.host):\(account.port)…")
        let path = try await withBrowse { c -> String in
            if !self.account.initialPath.isEmpty {
                _ = try c.expect("CWD \(self.account.initialPath)")
            }
            return try c.pwd()
        }
        home = RemoteItem(id: path, name: RemotePath.lastComponent(path), isDirectory: true)
    }

    public func disconnect() async {
        try? await run(on: queue) { _ in
            self.browse?.close()
            self.browse = nil
        }
    }

    public func list(_ directory: RemoteItem) async throws -> [RemoteItem] {
        try await withBrowse { c in
            let (lines, machine) = try c.listLines(directory.id)
            var items = machine ? FTPListParser.parseMLSD(lines, in: directory.id)
                                : FTPListParser.parseLIST(lines, in: directory.id)
            // Resolve symbolic links: they are folders if we can change into them.
            for idx in items.indices where items[idx].isSymbolicLink {
                if let r = try? c.command("CWD \(items[idx].id)"), r.isPositiveCompletion {
                    items[idx].isDirectory = true
                    items[idx].size = nil
                }
            }
            return items
        }
    }

    public func download(_ item: RemoteItem, to localURL: URL, progress: @escaping ProgressHandler) async throws {
        try await run(on: DispatchQueue(label: "ftp.transfer")) { flag in
            let c = try self.makeConnection(cancel: flag)
            defer { c.close() }
            FileManager.default.createFile(atPath: localURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: localURL)
            defer { try? handle.close() }
            var total: Int64 = 0
            try c.transfer("RETR \(item.id)") { data in
                data.timeout = 60
                var chunk = [UInt8](repeating: 0, count: 256 * 1024)
                while true {
                    let n = try data.read(into: &chunk)
                    if n == 0 { break }
                    try handle.write(contentsOf: chunk[..<n])
                    total += Int64(n)
                    progress(total)
                }
            }
        }
    }

    public func upload(from localURL: URL, into directory: RemoteItem, progress: @escaping ProgressHandler) async throws {
        let target = RemotePath.join(directory.id, localURL.lastPathComponent)
        try await run(on: DispatchQueue(label: "ftp.transfer")) { flag in
            let c = try self.makeConnection(cancel: flag)
            defer { c.close() }
            let handle = try FileHandle(forReadingFrom: localURL)
            defer { try? handle.close() }
            var total: Int64 = 0
            try c.transfer("STOR \(target)") { data in
                data.timeout = 60
                while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
                    try data.write(chunk)
                    total += Int64(chunk.count)
                    progress(total)
                }
            }
        }
    }

    public func createDirectory(named name: String, in directory: RemoteItem) async throws {
        let path = RemotePath.join(directory.id, name)
        _ = try await withBrowse { try $0.expect("MKD \(path)") }
    }

    public func delete(_ item: RemoteItem) async throws {
        try await RecursiveDelete.run(item, list: { try await self.list($0) },
                                      deleteFile: { f in _ = try await self.withBrowse { try $0.expect("DELE \(f.id)") } },
                                      deleteEmptyDirectory: { d in _ = try await self.withBrowse { try $0.expect("RMD \(d.id)") } })
    }

    public func rename(_ item: RemoteItem, in directory: RemoteItem, to newName: String) async throws {
        let target = RemotePath.join(RemotePath.parent(of: item.id), newName)
        _ = try await withBrowse { c -> FTPReply in
            _ = try c.expect("RNFR \(item.id)", 300...399)
            return try c.expect("RNTO \(target)")
        }
    }

    public func move(_ item: RemoteItem, from directory: RemoteItem, to destination: RemoteItem) async throws {
        let target = RemotePath.join(destination.id, item.name)
        _ = try await withBrowse { c -> FTPReply in
            _ = try c.expect("RNFR \(item.id)", 300...399)
            return try c.expect("RNTO \(target)")
        }
    }
}
