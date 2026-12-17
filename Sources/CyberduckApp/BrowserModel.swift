import AppKit
import Combine
import DuckCore
import UniformTypeIdentifiers

/// Pages of the activity panel that slides out from the leading edge of the browser.
enum ActivityPage: Int, CaseIterable, Identifiable {
    case transfers, log

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .transfers: return "傳輸"
        case .log: return "紀錄"
        }
    }
}

enum ConnectionState: Equatable {
    case idle, connecting, connected, failed(String)
}

struct TranscriptLine: Identifiable {
    let id = UUID()
    let date: Date
    let direction: TranscriptDirection
    let text: String
}

/// Protocol transcript shown on the activity panel's "紀錄" page.
final class TranscriptLog: ObservableObject, TranscriptSink, @unchecked Sendable {
    @MainActor @Published private(set) var lines: [TranscriptLine] = []
    static let limit = 3000

    nonisolated func log(_ direction: TranscriptDirection, _ line: String) {
        let entry = TranscriptLine(date: Date(), direction: direction, text: line)
        Task { @MainActor in
            self.lines.append(entry)
            if self.lines.count > Self.limit { self.lines.removeFirst(self.lines.count - Self.limit) }
        }
    }

    @MainActor func clear() { lines.removeAll() }

    @MainActor var text: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return lines.map { line in
            let arrow: String
            switch line.direction {
            case .request: arrow = ">"
            case .response: arrow = "<"
            case .info: arrow = "·"
            }
            return "\(f.string(from: line.date)) \(arrow) \(line.text)"
        }.joined(separator: "\n")
    }
}

/// State of one browser tab: one connection, its folder, transfers and transcript.
@MainActor
final class BrowserModel: ObservableObject {
    @Published private(set) var account: Account?
    @Published private(set) var state: ConnectionState = .idle
    @Published private(set) var path: [RemoteItem] = []
    @Published private(set) var items: [RemoteItem] = []
    /// Set to an item's id to start renaming it in place in the file list (menus, context menu).
    @Published var pendingRename: RemoteItem.ID?
    /// The last listing of each folder visited on this connection. Going into a folder shows it
    /// at once while the fresh listing loads, instead of an empty list for a full round trip.
    private var listingCache: [String: [RemoteItem]] = [:]
    @Published private(set) var isLoading = false
    @Published var selection = Set<RemoteItem.ID>()
    @Published var filter = ""
    /// The open activity panel page, or nil when the panel is closed.
    @Published var activity: ActivityPage?
    /// Last page shown in the activity panel; reopening the panel returns to it.
    var lastActivity: ActivityPage = .transfers

    func showActivity(_ page: ActivityPage?) {
        if let page { lastActivity = page }
        activity = page
    }

    /// Without a page: opens the last page or closes the panel.
    /// With a page: shows it, or closes the panel when that page is already showing.
    func toggleActivity(_ page: ActivityPage? = nil) {
        if let page {
            showActivity(activity == page ? nil : page)
        } else {
            showActivity(activity == nil ? lastActivity : nil)
        }
    }
    @Published var banner: String?

    let transfers = TransferManager()
    let transcript = TranscriptLog()
    weak var window: NSWindow?
    var onChange: (() -> Void)?

    private(set) var fs: RemoteFileSystem?
    private var connectTask: Task<Void, Never>?
    private var listTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    init() {
        transfers.onFinished = { [weak self] item in self?.transferFinished(item) }
        // Re-publish nested changes so toolbar validation follows transfers.
        transfers.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &cancellables)
        // Showing hidden files (⌘⇧. or Settings) redraws the list at once, without listing again.
        AppServices.shared.preferences.$showHiddenFiles.dropFirst().removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    var currentDirectory: RemoteItem? { path.last }
    var isConnected: Bool { state == .connected }
    var isBusy: Bool { state == .connecting }

    var visibleItems: [RemoteItem] {
        let showHidden = AppServices.shared.preferences.showHiddenFiles
        let query = filter.trimmingCharacters(in: .whitespaces)
        return items.filter { item in
            (showHidden || !item.name.hasPrefix(".")) &&
            (query.isEmpty || item.name.localizedCaseInsensitiveContains(query))
        }
    }

    var selectedItems: [RemoteItem] { items.filter { selection.contains($0.id) } }

    var title: String { account?.displayName ?? "新分頁" }

    var subtitle: String {
        switch state {
        case .idle: return "尚未連線"
        case .connecting: return "連線中…"
        case .failed: return "連線失敗"
        case .connected:
            if usesPathIDs { return displayPath(of: nil) }
            let names = path.map(\.name)
            return names.count <= 1 ? (names.first ?? "") : names.joined(separator: " › ")
        }
    }

    // MARK: Connection

    func connect(_ account: Account) {
        connectTask?.cancel()
        connectTask = Task { await self.performConnect(account) }
    }

    private func performConnect(_ account: Account) async {
        if fs != nil { await disconnect() }
        self.account = account
        state = .connecting
        banner = nil
        onChange?()
        let services = AppServices.shared
        let credentials = services.credentials
        let window = self.window
        var account = account
        // A password typed into the login prompt; applied (saved or kept for the session) once it works.
        var typed: (secret: String, save: Bool)?
        // The login password, or the private key's passphrase; each is stored on its own.
        let kind = account.secretKind
        if account.needsPasswordToConnect && credentials.secret(kind, for: account.id) == nil {
            guard let answer = await askForPassword(account, retry: nil) else { return }
            typed = answer
        }
        do {
            var fs: RemoteFileSystem
            while true {
                if let typed { credentials.useForSession(typed.secret, kind, for: account.id) }
                fs = try FileSystemFactory.make(
                    for: account, secrets: services.secrets, oauthConfig: services.oauthConfig,
                    hostKeys: services.hostKeys,
                    hostKeyPrompt: { host, port, fingerprint, previous in
                        await Alerts.confirmHostKey(window: window, host: host, port: port,
                                                    fingerprint: fingerprint, previous: previous)
                    },
                    transcript: transcript)
                do {
                    try await fs.connect()
                    break
                } catch where !Task.isCancelled && account.shouldPromptForPassword(after: error) {
                    // Wrong or missing password: ask again, like Cyberduck's login prompt.
                    transcript.log(.info, "錯誤：\(error.localizedDescription)")
                    await fs.disconnect()
                    guard let answer = await askForPassword(account, retry: error.localizedDescription) else {
                        // Forget the rejected attempt; a saved Keychain copy is left as it was.
                        if typed != nil { credentials.forgetSession(kind, for: account.id) }
                        return
                    }
                    typed = answer
                }
            }
            if Task.isCancelled { await fs.disconnect(); return }
            if let typed {
                if typed.save {
                    credentials.setSecret(typed.secret, kind, for: account.id)
                } else {
                    credentials.rememberForSession(typed.secret, kind, for: account.id)
                }
                if credentials.useKeychain && account.savePassword != typed.save {
                    account.savePassword = typed.save
                    services.accounts.upsert(account)
                    self.account = account
                }
            }
            self.fs = fs
            if let cloud = fs as? CloudIdentityProviding, let identity = try? await cloud.identity(),
               identity != account.cloudIdentity {
                var updated = account
                updated.cloudIdentity = identity
                services.accounts.upsert(updated)
                self.account = updated
            }
            services.accounts.markUsed(account.id)
            state = .connected
            path = usesPathIDs ? RemotePath.ancestry(of: fs.home) : [fs.home]
            onChange?()
            await reload()
        } catch {
            if Task.isCancelled { return }
            transcript.log(.info, "錯誤：\(error.localizedDescription)")
            state = .failed(error.localizedDescription)
            onChange?()
        }
    }

    /// Shows the login prompt. Cancelling leaves the tab idle (not failed).
    private func askForPassword(_ account: Account, retry: String?) async -> (secret: String, save: Bool)? {
        let answer = await Alerts.login(window: window, account: account, retry: retry,
                                        keychainEnabled: AppServices.shared.credentials.useKeychain)
        if answer == nil {
            transcript.log(.info, "已取消登入。")
            state = .idle
            onChange?()
        }
        return answer
    }

    func disconnect() async {
        connectTask?.cancel()
        listTask?.cancel()
        transfers.cancelAll()
        let fs = self.fs
        self.fs = nil
        items = []
        listingCache = [:]
        path = []
        selection = []
        state = .idle
        onChange?()
        await fs?.disconnect()
    }

    func retry() {
        if let account { connect(account) }
    }

    // MARK: Navigation

    func reload() async {
        guard let fs, let dir = currentDirectory else { return }
        listTask?.cancel()
        isLoading = true
        let task = Task {
            do {
                let listing = try await fs.list(dir)
                guard !Task.isCancelled, self.currentDirectory?.id == dir.id else { return }
                self.items = listing
                self.listingCache[dir.id] = listing
                self.selection = self.selection.intersection(Set(listing.map(\.id)))
                self.banner = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.showError(error)
            }
            self.isLoading = false
        }
        listTask = task
        await task.value
    }

    func refresh() { Task { await reload() } }

    func open(_ item: RemoteItem) {
        if item.isDirectory {
            path.append(item)
            items = listingCache[item.id] ?? []
            selection = []
            onChange?()
            refresh()
        } else {
            download([item])
        }
    }

    func goUp() {
        guard path.count > 1 else { return }
        go(to: path.count - 2)
    }

    func go(to index: Int) {
        guard path.indices.contains(index), index != path.count - 1 else { return }
        path.removeSubrange((index + 1)...)
        items = path.last.flatMap { listingCache[$0.id] } ?? []
        selection = []
        onChange?()
        refresh()
    }

    // MARK: File operations

    func showError(_ error: Error) {
        banner = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    func createFolder(named name: String) {
        guard let fs, let dir = currentDirectory else { return }
        guard RemotePath.isValidName(name) else { banner = "名稱無效：「\(name)」"; return }
        Task {
            do {
                try await fs.createDirectory(named: name, in: dir)
                await reload()
            } catch { showError(error) }
        }
    }

    func rename(_ item: RemoteItem, to newName: String) {
        guard let fs, let dir = currentDirectory, newName != item.name else { return }
        guard RemotePath.isValidName(newName) else { banner = "名稱無效：「\(newName)」"; return }
        Task {
            do {
                try await fs.rename(item, in: dir, to: newName)
                await reload()
                // Like Finder, the renamed item stays selected under its new name.
                if let renamed = items.first(where: { $0.name == newName }) { selection = [renamed.id] }
            } catch { showError(error) }
        }
    }

    func delete(_ targets: [RemoteItem]) {
        guard let fs, !targets.isEmpty else { return }
        Task {
            for item in targets {
                do { try await fs.delete(item) } catch { showError(error); break }
            }
            await reload()
        }
    }

    /// Cloud services move deleted items to their trash; SFTP/FTP delete permanently.
    var deleteIsPermanent: Bool { !(account?.kind.isCloud ?? false) }

    func download(_ targets: [RemoteItem]) {
        guard let fs, !targets.isEmpty else { return }
        let folder = AppServices.shared.preferences.downloadFolder
        if !(targets.count == 1 && !targets[0].isDirectory) { showActivity(.transfers) }
        Task {
            for item in targets { await enqueueDownload(item, into: folder, fs: fs) }
        }
    }

    private func enqueueDownload(_ item: RemoteItem, into folder: URL, fs: RemoteFileSystem) async {
        if item.isDirectory {
            let local = Self.uniqueURL(in: folder, name: item.name)
            do {
                try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
                for child in try await fs.list(item) {
                    await enqueueDownload(child, into: local, fs: fs)
                }
            } catch { showError(error) }
            return
        }
        let local = Self.uniqueURL(in: folder, name: fs.localName(for: item))
        // Reserve the name so queued downloads with the same name do not collide.
        FileManager.default.createFile(atPath: local.path, contents: nil)
        let transfer = TransferItem(name: local.lastPathComponent, direction: .download, totalBytes: item.size, localURL: local)
        let progress = transfer.progressHandler()
        transfers.enqueue(transfer) {
            try await fs.download(item, to: local, progress: progress)
        }
    }

    func upload(_ urls: [URL]) {
        guard let fs, let dir = currentDirectory, !urls.isEmpty else { return }
        showActivity(.transfers)
        Task {
            for url in urls { await enqueueUpload(url, into: dir, fs: fs) }
        }
    }

    private func enqueueUpload(_ url: URL, into dir: RemoteItem, fs: RemoteFileSystem) async {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true {
            do {
                let existing = try await fs.list(dir)
                if !existing.contains(where: { $0.isDirectory && $0.name == url.lastPathComponent }) {
                    try await fs.createDirectory(named: url.lastPathComponent, in: dir)
                }
                // Look the folder up again: id-based services (Drive, OneDrive) assign their own ids.
                guard let remote = try await fs.list(dir).first(where: { $0.isDirectory && $0.name == url.lastPathComponent }) else {
                    throw DuckError.protocolError("找不到剛建立的資料夾 \(url.lastPathComponent)")
                }
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey])
                for child in children { await enqueueUpload(child, into: remote, fs: fs) }
                if dir.id == currentDirectory?.id { await reload() }
            } catch { showError(error) }
            return
        }
        let transfer = TransferItem(name: url.lastPathComponent, direction: .upload,
                                    totalBytes: values?.fileSize.map { Int64($0) }, localURL: url)
        transfer.uploadTargetID = dir.id
        let progress = transfer.progressHandler()
        transfers.enqueue(transfer) {
            try await fs.upload(from: url, into: dir, progress: progress)
        }
    }

    private func transferFinished(_ item: TransferItem) {
        if case .failed(let message) = item.state { banner = "「\(item.name)」傳輸失敗：\(message)" }
        if item.direction == .upload, item.uploadTargetID == currentDirectory?.id, item.state == .finished {
            scheduleReload()
        }
    }

    private var reloadDebounce: Task<Void, Never>?
    private func scheduleReload() {
        reloadDebounce?.cancel()
        reloadDebounce = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    static func uniqueURL(in folder: URL, name: String) -> URL {
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var candidate = folder.appendingPathComponent(safe)
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}

// MARK: Drag out to Finder

extension BrowserModel {
    /// File name a dragged item gets in the drop destination.
    func promisedName(for item: RemoteItem) -> String {
        let name = fs?.localName(for: item) ?? item.name
        return name.replacingOccurrences(of: "/", with: "-")
    }

    /// Fulfils a file promise from a drag to Finder: downloads `item` (recursively for folders)
    /// straight to `url`, the location the drop target chose. Each file shows in the transfers panel.
    func fulfilPromise(_ item: RemoteItem, at url: URL) async throws {
        guard let fs else { throw DuckError.notConnected }
        try await write(item, to: url, fs: fs)
    }

    private func write(_ item: RemoteItem, to local: URL, fs: RemoteFileSystem) async throws {
        if item.isDirectory {
            try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
            for child in try await fs.list(item) {
                try Task.checkCancellation()
                let name = fs.localName(for: child).replacingOccurrences(of: "/", with: "-")
                try await write(child, to: local.appendingPathComponent(name, isDirectory: child.isDirectory), fs: fs)
            }
            return
        }
        let transfer = TransferItem(name: local.lastPathComponent, direction: .download, totalBytes: item.size, localURL: local)
        let progress = transfer.progressHandler()
        try await transfers.run(transfer) {
            try await fs.download(item, to: local, progress: progress)
        }
    }
}

// MARK: Paths and Quick Look

extension BrowserModel {
    /// The path people see for `item` (or the current folder): the server path for SFTP, FTP and
    /// Dropbox, the folder names from the breadcrumbs for Google Drive and OneDrive, whose ids are not paths.
    /// SFTP and FTP name folders by their full path, so the breadcrumbs can start at "/".
    var usesPathIDs: Bool {
        switch account?.kind {
        case .sftp?, .ftp?, .ftpsExplicit?, .ftpsImplicit?: return true
        default: return false
        }
    }

    func displayPath(of item: RemoteItem?) -> String {
        let usesIDs = account.map { $0.kind == .googleDrive || $0.kind == .oneDrive } ?? false
        if !usesIDs, let target = item ?? currentDirectory {
            return target.id.isEmpty ? "/" : target.id
        }
        var names = path.dropFirst().map(\.name)
        if let item { names.append(item.name) }
        return "/" + names.joined(separator: "/")
    }

    /// A local copy of `item` for Quick Look, downloaded once per version and kept until the app quits.
    func previewCopy(of item: RemoteItem) async throws -> URL {
        guard let fs else { throw DuckError.notConnected }
        let key = [item.id, item.size.map(String.init) ?? "", item.modified.map { "\($0.timeIntervalSince1970)" } ?? ""]
            .joined(separator: "|")
        if let cached = QuickLookCache.shared.url(for: key) { return cached }
        let folder = QuickLookCache.shared.newFolder()
        let local = folder.appendingPathComponent(promisedName(for: item))
        transcript.log(.info, "快速預覽：下載「\(item.name)」")
        try await fs.download(item, to: local, progress: { _ in })
        QuickLookCache.shared.store(local, for: key)
        return local
    }
}

/// Downloaded Quick Look copies, in a temporary folder emptied at launch.
@MainActor
final class QuickLookCache {
    static let shared = QuickLookCache()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("Winglet Quick Look", isDirectory: true)
    private var urls: [String: URL] = [:]

    private init() { try? FileManager.default.removeItem(at: root) }

    func url(for key: String) -> URL? {
        guard let url = urls[key], FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func store(_ url: URL, for key: String) { urls[key] = url }

    func newFolder() -> URL {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

// MARK: Copy and move

extension BrowserModel {
    /// Copies or moves `items`, which are in `directory` on `source`'s connection, into `destination`
    /// on this one. Same connection: moves are renames and copies are server-side where the service
    /// can; between connections (tabs) the files go through this Mac. Copies that would clash get
    /// Finder-style names ("名稱 拷貝"); moves onto an existing name are skipped and reported.
    func transfer(_ items: [RemoteItem], in directory: RemoteItem, of source: BrowserModel,
                  into destination: RemoteItem, move: Bool) {
        guard let target = fs, let origin = source.fs, !items.isEmpty else { return }
        let sameConnection = origin === target
        var targets = items
        if sameConnection {
            if move && directory.id == destination.id { return }  // dropped back where they are
            targets = items.filter { !Self.contains($0, destination) }
            if targets.count < items.count { banner = "無法把資料夾\(move ? "搬移" : "複製")到它自己裡面。" }
        }
        guard !targets.isEmpty else { return }
        showActivity(.transfers)
        Task {
            let listing = destination.id == currentDirectory?.id ? self.items : ((try? await target.list(destination)) ?? [])
            var existing = Set(listing.map(\.name))
            var skipped: [String] = []
            for item in targets {
                let name: String
                if move {
                    guard !existing.contains(item.name) else { skipped.append(item.name); continue }
                    name = item.name
                } else {
                    name = RemoteCopy.copyName(for: item.name, isDirectory: item.isDirectory, existing: existing)
                }
                existing.insert(name)
                let transfer = TransferItem(name: name, direction: move ? .move : .copy,
                                            totalBytes: item.isDirectory ? nil : item.size, localURL: nil)
                let progress = transfer.progressHandler()
                try? await transfers.run(transfer) {
                    if move && sameConnection {
                        try await origin.move(item, from: directory, to: destination)
                    } else {
                        try await RemoteCopy.copy(item, from: origin, into: destination, on: target, as: name, progress: progress)
                        if move { try await origin.delete(item) }
                    }
                }
            }
            if !skipped.isEmpty { banner = "目的地已有同名項目，未搬移：\(skipped.joined(separator: "、"))" }
            await reload()
            if source !== self { await source.reload() }
        }
    }

    /// Whether `folder` is `item` or inside it (path ids; cloud services refuse such moves themselves).
    private static func contains(_ item: RemoteItem, _ folder: RemoteItem) -> Bool {
        guard item.isDirectory else { return false }
        if item.id == folder.id { return true }
        let prefix = item.id.hasSuffix("/") ? item.id : item.id + "/"
        return item.id.hasPrefix("/") && folder.id.hasPrefix(prefix)
    }
}

/// ⌘C / ⌘V between folders and tabs. The copied items' paths also go on the system pasteboard as
/// text; once anything else is copied there, ⌘V pastes that instead (Finder files are uploaded).
@MainActor
final class RemoteClipboard {
    static let shared = RemoteClipboard()

    struct Entry {
        weak var source: BrowserModel?
        let directory: RemoteItem
        let items: [RemoteItem]
        let changeCount: Int
    }

    private var entry: Entry?

    func copy(_ items: [RemoteItem], in directory: RemoteItem, from source: BrowserModel) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(items.map { source.displayPath(of: $0) }.joined(separator: "\n"), forType: .string)
        entry = Entry(source: source, directory: directory, items: items, changeCount: pasteboard.changeCount)
    }

    /// The copied items, unless the system pasteboard changed since or their connection closed.
    var current: Entry? {
        guard let entry, entry.changeCount == NSPasteboard.general.changeCount,
              entry.source?.isConnected == true else { return nil }
        return entry
    }
}
