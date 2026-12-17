import Foundation

/// Google Drive v3. Items are addressed by file id; "root" is My Drive.
public final class GoogleDriveFileSystem: RemoteFileSystem {
    let http: AuthorizedHTTP
    public let home = RemoteItem(id: "root", name: "我的雲端硬碟", isDirectory: true)
    static let api = "https://www.googleapis.com/drive/v3"
    static let folderType = "application/vnd.google-apps.folder"

    public init(http: AuthorizedHTTP) {
        self.http = http
    }

    struct FileList: Decodable {
        let nextPageToken: String?
        let files: [File]
    }

    struct File: Decodable {
        let id: String
        let name: String
        let mimeType: String
        let size: String?
        let modifiedTime: Date?
    }

    struct About: Decodable {
        struct User: Decodable { let emailAddress: String?; let displayName: String? }
        let user: User
    }

    /// Google Workspace documents have no binary content and are exported instead.
    static let exports: [String: (mime: String, ext: String)] = [
        "application/vnd.google-apps.document": ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx"),
        "application/vnd.google-apps.spreadsheet": ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx"),
        "application/vnd.google-apps.presentation": ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx"),
        "application/vnd.google-apps.drawing": ("image/png", "png"),
    ]

    private func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents(string: Self.api + path)!
        if !query.isEmpty { c.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) } }
        return c.url!
    }

    public func connect() async throws {
        _ = try await identity()
    }

    public func identity() async throws -> String {
        let about = try await http.json(About.self, URLRequest(url: url("/about", ["fields": "user(emailAddress,displayName)"])))
        return about.user.emailAddress ?? about.user.displayName ?? "Google"
    }

    public func disconnect() async {}

    public func list(_ directory: RemoteItem) async throws -> [RemoteItem] {
        var items: [RemoteItem] = []
        var pageToken: String?
        let escaped = directory.id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        repeat {
            var q = ["q": "'\(escaped)' in parents and trashed = false",
                     "fields": "nextPageToken,files(id,name,mimeType,size,modifiedTime)",
                     "pageSize": "1000",
                     "orderBy": "folder,name",
                     "supportsAllDrives": "true",
                     "includeItemsFromAllDrives": "true"]
            if let pageToken { q["pageToken"] = pageToken }
            let page = try await http.json(FileList.self, URLRequest(url: url("/files", q)))
            items += page.files.map { f in
                RemoteItem(id: f.id, name: f.name, isDirectory: f.mimeType == Self.folderType,
                           size: f.size.flatMap { Int64($0) }, modified: f.modifiedTime, contentType: f.mimeType)
            }
            pageToken = page.nextPageToken
        } while pageToken != nil
        return items
    }

    public func localName(for item: RemoteItem) -> String {
        if let type = item.contentType, let export = Self.exports[type] { return item.name + "." + export.ext }
        return item.name
    }

    public func download(_ item: RemoteItem, to localURL: URL, progress: @escaping ProgressHandler) async throws {
        if let type = item.contentType, type.hasPrefix("application/vnd.google-apps.") {
            let mime = Self.exports[type]?.mime ?? "application/pdf"
            try await http.download(URLRequest(url: url("/files/\(item.id)/export", ["mimeType": mime])), to: localURL, progress: progress)
        } else {
            try await http.download(URLRequest(url: url("/files/\(item.id)", ["alt": "media", "supportsAllDrives": "true"])),
                                    to: localURL, progress: progress)
        }
    }

    public func upload(from localURL: URL, into directory: RemoteItem, progress: @escaping ProgressHandler) async throws {
        // Resumable upload: create a session, then send the file in one PUT.
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&supportsAllDrives=true")!)
        start.httpMethod = "POST"
        let size = (try? localURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        start.setValue(String(size), forHTTPHeaderField: "X-Upload-Content-Length")
        let (_, response) = try await http.send(start, body: try jsonBody(["name": localURL.lastPathComponent, "parents": [directory.id]]))
        guard let location = response.value(forHTTPHeaderField: "Location"), let uploadURL = URL(string: location) else {
            throw DuckError.protocolError("Google Drive 沒有回傳上傳位址")
        }
        var put = URLRequest(url: uploadURL)
        put.httpMethod = "PUT"
        try await http.send(put, body: .file(localURL), progress: progress)
    }

    public func createDirectory(named name: String, in directory: RemoteItem) async throws {
        var req = URLRequest(url: url("/files", ["supportsAllDrives": "true"]))
        req.httpMethod = "POST"
        try await http.send(req, body: try jsonBody(["name": name, "mimeType": Self.folderType, "parents": [directory.id]]))
    }

    /// Moves the item to the trash (recoverable) instead of deleting permanently.
    public func delete(_ item: RemoteItem) async throws {
        var req = URLRequest(url: url("/files/\(item.id)", ["supportsAllDrives": "true"]))
        req.httpMethod = "PATCH"
        try await http.send(req, body: try jsonBody(["trashed": true]))
    }

    public func rename(_ item: RemoteItem, in directory: RemoteItem, to newName: String) async throws {
        var req = URLRequest(url: url("/files/\(item.id)", ["supportsAllDrives": "true"]))
        req.httpMethod = "PATCH"
        try await http.send(req, body: try jsonBody(["name": newName]))
    }

    public func move(_ item: RemoteItem, from directory: RemoteItem, to destination: RemoteItem) async throws {
        var req = URLRequest(url: url("/files/\(item.id)", ["supportsAllDrives": "true",
                                                              "addParents": destination.id, "removeParents": directory.id]))
        req.httpMethod = "PATCH"
        try await http.send(req, body: try jsonBody([String: Any]()))
    }

    /// Files (Google Docs included) are copied by Drive; folders cannot be, so they are rebuilt.
    public func copyOnServer(_ item: RemoteItem, to destination: RemoteItem, as name: String) async throws -> Bool {
        guard !item.isDirectory else { return false }
        var req = URLRequest(url: url("/files/\(item.id)/copy", ["supportsAllDrives": "true"]))
        req.httpMethod = "POST"
        try await http.send(req, body: try jsonBody(["name": name, "parents": [destination.id]]))
        return true
    }
}
