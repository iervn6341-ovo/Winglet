import Foundation

/// OneDrive through Microsoft Graph. Items are addressed by drive item id; "root" is the drive root.
public final class OneDriveFileSystem: RemoteFileSystem {
    let http: AuthorizedHTTP
    public let home = RemoteItem(id: "root", name: "OneDrive", isDirectory: true)
    static let api = "https://graph.microsoft.com/v1.0/me/drive"
    static let simpleUploadLimit: Int64 = 4 * 1024 * 1024
    /// Must be a multiple of 320 KiB.
    static let chunkSize = 320 * 1024 * 32

    public init(http: AuthorizedHTTP) {
        self.http = http
    }

    struct Children: Decodable {
        let value: [DriveItem]
        let nextLink: String?
        enum CodingKeys: String, CodingKey { case value, nextLink = "@odata.nextLink" }
    }

    struct DriveItem: Decodable {
        struct Folder: Decodable { let childCount: Int? }
        let id: String
        let name: String
        let size: Int64?
        let lastModifiedDateTime: Date?
        let folder: Folder?
    }

    struct Me: Decodable {
        let userPrincipalName: String?
        let mail: String?
        let displayName: String?
    }

    struct UploadSession: Decodable { let uploadUrl: String }

    private func itemPath(_ id: String) -> String { id == "root" ? "/root" : "/items/\(id)" }

    private func request(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: URL(string: Self.api + path)!)
        r.httpMethod = method
        return r
    }

    public func connect() async throws {
        _ = try await identity()
    }

    public func identity() async throws -> String {
        let me = try await http.json(Me.self, URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me")!))
        return me.mail ?? me.userPrincipalName ?? me.displayName ?? "OneDrive"
    }

    public func disconnect() async {}

    public func list(_ directory: RemoteItem) async throws -> [RemoteItem] {
        var next: URL? = URL(string: Self.api + itemPath(directory.id) + "/children?$top=999&$select=id,name,size,lastModifiedDateTime,folder")
        var items: [RemoteItem] = []
        while let url = next {
            let page = try await http.json(Children.self, URLRequest(url: url))
            items += page.value.map {
                RemoteItem(id: $0.id, name: $0.name, isDirectory: $0.folder != nil,
                           size: $0.folder == nil ? $0.size : nil, modified: $0.lastModifiedDateTime)
            }
            next = page.nextLink.flatMap(URL.init(string:))
        }
        return items
    }

    public func download(_ item: RemoteItem, to localURL: URL, progress: @escaping ProgressHandler) async throws {
        try await http.download(request(itemPath(item.id) + "/content"), to: localURL, progress: progress)
    }

    private static func escapeSegment(_ name: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/:?#[]@!$&'()*+,;=%")
        return name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name
    }

    public func upload(from localURL: URL, into directory: RemoteItem, progress: @escaping ProgressHandler) async throws {
        let name = Self.escapeSegment(localURL.lastPathComponent)
        let size = Int64((try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        if size <= Self.simpleUploadLimit {
            var req = request(itemPath(directory.id) + ":/\(name):/content?@microsoft.graph.conflictBehavior=rename", method: "PUT")
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            try await http.send(req, body: .file(localURL), progress: progress)
            return
        }
        let create = request(itemPath(directory.id) + ":/\(name):/createUploadSession", method: "POST")
        let session = try await http.json(UploadSession.self, create,
                                          body: try jsonBody(["item": ["@microsoft.graph.conflictBehavior": "rename"]]))
        guard let uploadURL = URL(string: session.uploadUrl) else { throw DuckError.protocolError("無效的上傳位址") }
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }
        var offset: Int64 = 0
        while offset < size {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: Self.chunkSize) ?? Data()
            if chunk.isEmpty { break }
            var put = URLRequest(url: uploadURL)
            put.httpMethod = "PUT"
            put.setValue("bytes \(offset)-\(offset + Int64(chunk.count) - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            // The pre-authenticated upload URL must not receive the bearer token.
            try await http.send(put, body: .data(chunk, contentType: nil), authorize: false, progress: progress, progressBase: offset)
            offset += Int64(chunk.count)
        }
    }

    public func createDirectory(named name: String, in directory: RemoteItem) async throws {
        try await http.send(request(itemPath(directory.id) + "/children", method: "POST"),
                            body: try jsonBody(["name": name, "folder": [String: Any](), "@microsoft.graph.conflictBehavior": "fail"]))
    }

    /// Moves the item to the OneDrive recycle bin.
    public func delete(_ item: RemoteItem) async throws {
        try await http.send(request(itemPath(item.id), method: "DELETE"))
    }

    public func rename(_ item: RemoteItem, in directory: RemoteItem, to newName: String) async throws {
        try await http.send(request(itemPath(item.id), method: "PATCH"), body: try jsonBody(["name": newName]))
    }

    private func parentReference(_ folder: RemoteItem) -> [String: Any] {
        folder.id == "root" ? ["path": "/drive/root"] : ["id": folder.id]
    }

    public func move(_ item: RemoteItem, from directory: RemoteItem, to destination: RemoteItem) async throws {
        try await http.send(request(itemPath(item.id), method: "PATCH"),
                            body: try jsonBody(["parentReference": parentReference(destination)]))
    }

    /// OneDrive copies on its side, folders included; it answers at once and finishes in the background.
    public func copyOnServer(_ item: RemoteItem, to destination: RemoteItem, as name: String) async throws -> Bool {
        try await http.send(request(itemPath(item.id) + "/copy", method: "POST"),
                            body: try jsonBody(["parentReference": parentReference(destination), "name": name]))
        return true
    }
}
