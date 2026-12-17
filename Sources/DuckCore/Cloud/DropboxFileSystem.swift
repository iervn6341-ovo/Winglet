import Foundation

/// Dropbox API v2. Items are addressed by their display path; the root is "".
public final class DropboxFileSystem: RemoteFileSystem {
    let http: AuthorizedHTTP
    public let home = RemoteItem(id: "", name: "Dropbox", isDirectory: true)
    static let api = "https://api.dropboxapi.com/2"
    static let content = "https://content.dropboxapi.com/2"
    /// Files up to this size use a single request; larger ones an upload session.
    static let singleUploadLimit: Int64 = 150 * 1024 * 1024
    static let chunkSize = 32 * 1024 * 1024

    public init(http: AuthorizedHTTP) {
        self.http = http
    }

    struct ListResult: Decodable {
        let entries: [Entry]
        let cursor: String
        let has_more: Bool
    }

    struct Entry: Decodable {
        let tag: String
        let name: String
        let path_display: String?
        let size: Int64?
        let server_modified: Date?

        enum CodingKeys: String, CodingKey {
            case tag = ".tag", name, path_display, size, server_modified
        }
    }

    struct Account: Decodable {
        struct Name: Decodable { let display_name: String }
        let email: String?
        let name: Name
    }

    struct SessionStart: Decodable { let session_id: String }

    private func rpc(_ endpoint: String) -> URLRequest {
        var r = URLRequest(url: URL(string: Self.api + endpoint)!)
        r.httpMethod = "POST"
        return r
    }

    private func contentRequest(_ endpoint: String, arg: [String: Any]) throws -> URLRequest {
        var r = URLRequest(url: URL(string: Self.content + endpoint)!)
        r.httpMethod = "POST"
        r.setValue(try asciiJSON(arg), forHTTPHeaderField: "Dropbox-API-Arg")
        return r
    }

    public func connect() async throws {
        _ = try await identity()
    }

    public func identity() async throws -> String {
        let account = try await http.json(Account.self, rpc("/users/get_current_account"))
        return account.email ?? account.name.display_name
    }

    public func disconnect() async {}

    public func list(_ directory: RemoteItem) async throws -> [RemoteItem] {
        var result = try await http.json(ListResult.self, rpc("/files/list_folder"),
                                         body: try jsonBody(["path": directory.id, "limit": 2000]))
        var entries = result.entries
        while result.has_more {
            result = try await http.json(ListResult.self, rpc("/files/list_folder/continue"),
                                         body: try jsonBody(["cursor": result.cursor]))
            entries += result.entries
        }
        return entries.compactMap { e in
            guard e.tag == "file" || e.tag == "folder" else { return nil }
            let path = e.path_display ?? RemotePath.join(directory.id.isEmpty ? "/" : directory.id, e.name)
            return RemoteItem(id: path, name: e.name, isDirectory: e.tag == "folder", size: e.size, modified: e.server_modified)
        }
    }

    public func download(_ item: RemoteItem, to localURL: URL, progress: @escaping ProgressHandler) async throws {
        try await http.download(try contentRequest("/files/download", arg: ["path": item.id]), to: localURL, progress: progress)
    }

    public func upload(from localURL: URL, into directory: RemoteItem, progress: @escaping ProgressHandler) async throws {
        let target = RemotePath.join(directory.id.isEmpty ? "/" : directory.id, localURL.lastPathComponent)
        let size = Int64((try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let commit: [String: Any] = ["path": target, "mode": "add", "autorename": true]
        let octet = "application/octet-stream"
        if size <= Self.singleUploadLimit {
            var req = try contentRequest("/files/upload", arg: commit)
            req.setValue(octet, forHTTPHeaderField: "Content-Type")
            try await http.send(req, body: .file(localURL), progress: progress)
            return
        }
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var startReq = try contentRequest("/files/upload_session/start", arg: ["close": false])
        startReq.setValue(octet, forHTTPHeaderField: "Content-Type")
        let first = try handle.read(upToCount: Self.chunkSize) ?? Data()
        let (startData, _) = try await http.send(startReq, body: .data(first, contentType: octet), progress: progress)
        let sessionID = try JSONDecoder().decode(SessionStart.self, from: startData).session_id
        offset += Int64(first.count)
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: Self.chunkSize) ?? Data()
            let cursor: [String: Any] = ["session_id": sessionID, "offset": offset]
            if chunk.isEmpty || offset + Int64(chunk.count) >= size {
                var finish = try contentRequest("/files/upload_session/finish", arg: ["cursor": cursor, "commit": commit])
                finish.setValue(octet, forHTTPHeaderField: "Content-Type")
                try await http.send(finish, body: .data(chunk, contentType: octet), progress: progress, progressBase: offset)
                return
            }
            var append = try contentRequest("/files/upload_session/append_v2", arg: ["cursor": cursor, "close": false])
            append.setValue(octet, forHTTPHeaderField: "Content-Type")
            try await http.send(append, body: .data(chunk, contentType: octet), progress: progress, progressBase: offset)
            offset += Int64(chunk.count)
        }
    }

    public func createDirectory(named name: String, in directory: RemoteItem) async throws {
        let path = RemotePath.join(directory.id.isEmpty ? "/" : directory.id, name)
        try await http.send(rpc("/files/create_folder_v2"), body: try jsonBody(["path": path, "autorename": false]))
    }

    public func delete(_ item: RemoteItem) async throws {
        try await http.send(rpc("/files/delete_v2"), body: try jsonBody(["path": item.id]))
    }

    public func rename(_ item: RemoteItem, in directory: RemoteItem, to newName: String) async throws {
        let target = RemotePath.join(RemotePath.parent(of: item.id), newName)
        try await http.send(rpc("/files/move_v2"), body: try jsonBody(["from_path": item.id, "to_path": target]))
    }

    public func move(_ item: RemoteItem, from directory: RemoteItem, to destination: RemoteItem) async throws {
        let target = RemotePath.join(destination.id, item.name)
        try await http.send(rpc("/files/move_v2"), body: try jsonBody(["from_path": item.id, "to_path": target]))
    }

    public func copyOnServer(_ item: RemoteItem, to destination: RemoteItem, as name: String) async throws -> Bool {
        let target = RemotePath.join(destination.id, name)
        try await http.send(rpc("/files/copy_v2"), body: try jsonBody(["from_path": item.id, "to_path": target]))
        return true
    }
}
