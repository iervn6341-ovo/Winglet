import SwiftUI
import UniformTypeIdentifiers
import DuckCore

extension RemoteItem {
    var sortSize: Int64 { isDirectory ? -1 : (size ?? 0) }
    var sortDate: Date { modified ?? .distantPast }
}

enum Format {
    static let bytes: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    static let date: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}

/// Root of the content area: switches between the three pages chosen in the toolbar.
struct BrowserRootView: View {
    @ObservedObject var model: BrowserModel
    let commands: CommandsProxy

    var body: some View {
        VStack(spacing: 0) {
            if let banner = model.banner {
                BannerView(text: banner) { model.banner = nil }
                    .padding([.horizontal, .top], 12)
                    .transition(.opacity)
            }
            switch model.page {
            case .files: FilesPage(model: model, commands: commands)
            case .transfers: TransfersPage(transfers: model.transfers, commands: commands)
            case .log: LogPage(log: model.transcript)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.banner)
        .frame(minWidth: 480, minHeight: 320)
    }
}

struct BannerView: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("關閉訊息")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassModule(cornerRadius: 14)
    }
}

// MARK: Files

struct FilesPage: View {
    @ObservedObject var model: BrowserModel
    let commands: CommandsProxy

    var body: some View {
        switch model.state {
        case .idle:
            PlaceholderView(symbol: "network", title: "選擇一個帳號來連線",
                            message: "在左側帳號清單按兩下即可登入。每個分頁都是獨立連線，可用 ⌘T 開新分頁同時連到多台伺服器。") {
                Button("新增帳號…") { commands.target?.editAccount(nil) }
                    .glassCapsuleButton(prominent: true)
                    .controlSize(.large)
            }
        case .connecting:
            PlaceholderView(symbol: nil, title: "正在連線到 \(model.account?.displayName ?? "")…", message: model.account?.subtitle ?? "") {
                Button("取消") { Task { await model.disconnect() } }
                    .glassCapsuleButton()
                    .controlSize(.large)
            }
        case .failed(let message):
            PlaceholderView(symbol: "exclamationmark.triangle", title: "無法連線", message: message) {
                HStack(spacing: 10) {
                    Button("編輯帳號…") { if let a = model.account { commands.target?.editAccount(a) } }
                        .glassCapsuleButton()
                    Button("重試") { model.retry() }
                        .glassCapsuleButton(prominent: true)
                }
                .controlSize(.large)
            }
        case .connected:
            VStack(spacing: 0) {
                PathBar(model: model)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                FileTable(model: model, commands: commands)
            }
        }
    }
}

struct PlaceholderView<Actions: View>: View {
    let symbol: String?
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.large)
            }
            Text(title).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
            if !message.isEmpty {
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 440)
            }
            actions.padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Breadcrumbs in a glass capsule; each segment jumps to that folder.
struct PathBar: View {
    @ObservedObject var model: BrowserModel

    var body: some View {
        HStack(spacing: 8) {
            Button { model.goUp() } label: { Image(systemName: "chevron.up").frame(width: 14, height: 14) }
                .glassIconButton()
                .controlSize(.regular)
                .disabled(model.path.count <= 1)
                .help("上一層")
                .accessibilityLabel("上一層")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(model.path.enumerated()), id: \.offset) { index, item in
                        if index > 0 {
                            Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                        }
                        Button(item.name.isEmpty ? "/" : item.name) { model.go(to: index) }
                            .buttonStyle(.borderless)
                            .fontWeight(index == model.path.count - 1 ? .semibold : .regular)
                            .foregroundStyle(index == model.path.count - 1 ? .primary : .secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            .glassCapsuleBackground()
            if model.isLoading {
                ProgressView().controlSize(.small).padding(.leading, 2)
            }
        }
    }
}

struct FileTable: View {
    @ObservedObject var model: BrowserModel
    let commands: CommandsProxy
    @State private var sortOrder = [KeyPathComparator(\RemoteItem.name, comparator: .localizedStandard)]
    @State private var dropTargeted = false

    private var rows: [RemoteItem] {
        let sorted = model.visibleItems.sorted(using: sortOrder)
        // Folders stay on top, like Finder's "keep folders on top".
        return sorted.filter(\.isDirectory) + sorted.filter { !$0.isDirectory }
    }

    var body: some View {
        Table(rows, selection: $model.selection, sortOrder: $sortOrder) {
            TableColumn("名稱", value: \.name, comparator: .localizedStandard) { item in
                HStack(spacing: 6) {
                    Image(nsImage: FileIcon.icon(for: item)).resizable().frame(width: 16, height: 16)
                    Text(item.name).lineLimit(1)
                }
            }
            .width(min: 180, ideal: 320)
            TableColumn("大小", value: \.sortSize) { item in
                Text(item.isDirectory ? "—" : item.size.map { Format.bytes.string(fromByteCount: $0) } ?? "")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .width(min: 60, ideal: 90)
            TableColumn("修改日期", value: \.sortDate) { item in
                Text(item.modified.map { Format.date.string(from: $0) } ?? "")
                    .foregroundStyle(.secondary)
            }
            .width(min: 100, ideal: 160)
            TableColumn("權限") { item in
                Text(item.permissions ?? "")
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 100)
        }
        .contextMenu(forSelectionType: RemoteItem.ID.self) { ids in
            let targets = model.items.filter { ids.contains($0.id) }
            if targets.isEmpty {
                Button("新增資料夾…") { commands.target?.newFolder() }
                Button("上傳…") { commands.target?.chooseUpload() }
                Divider()
                Button("重新整理") { model.refresh() }
            } else {
                if targets.count == 1, let item = targets.first, item.isDirectory {
                    Button("開啟") { model.open(item) }
                }
                Button("下載") { model.download(targets) }
                if targets.count == 1, let item = targets.first {
                    Button("重新命名…") { commands.target?.rename(item) }
                }
                Divider()
                Button("刪除…", role: .destructive) { commands.target?.delete(targets) }
            }
        } primaryAction: { ids in
            let targets = model.items.filter { ids.contains($0.id) }
            if targets.count == 1, let item = targets.first { model.open(item) } else { model.download(targets) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = try? await provider.loadFileURL() { urls.append(url) }
                }
                model.upload(urls)
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if !model.isLoading && model.visibleItems.isEmpty {
                Text(model.filter.isEmpty ? "此資料夾是空的。可將檔案拖曳到這裡上傳。" : "沒有符合「\(model.filter)」的項目")
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension NSItemProvider {
    func loadFileURL() async throws -> URL? {
        try await withCheckedThrowingContinuation { cont in
            _ = loadObject(ofClass: URL.self) { url, error in
                if let error { cont.resume(throwing: error) } else { cont.resume(returning: url) }
            }
        }
    }
}

@MainActor
enum FileIcon {
    private static var cache: [String: NSImage] = [:]

    static func icon(for item: RemoteItem) -> NSImage {
        let key = item.isDirectory ? "/folder" : (item.name as NSString).pathExtension.lowercased()
        if let cached = cache[key] { return cached }
        let type: UTType = item.isDirectory ? .folder : (UTType(filenameExtension: key) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        cache[key] = image
        return image
    }
}

// MARK: Transfers

struct TransfersPage: View {
    @ObservedObject var transfers: TransferManager
    let commands: CommandsProxy

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(transfers.activeCount > 0 ? "\(transfers.activeCount) 個傳輸進行中" : "沒有進行中的傳輸")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("顯示下載資料夾") { commands.target?.revealDownloads() }
                    .glassCapsuleButton()
                Button("清除已完成") { transfers.clearFinished() }
                    .glassCapsuleButton()
                    .disabled(transfers.items.allSatisfy { $0.state.isActive })
            }
            .padding(12)
            if transfers.items.isEmpty {
                PlaceholderView(symbol: "arrow.up.arrow.down", title: "尚無傳輸",
                                message: "下載與上傳會列在這裡，可以隨時取消。") { EmptyView() }
            } else {
                List(transfers.items) { item in TransferRow(item: item) }
                    .listStyle(.inset)
            }
        }
    }
}

struct TransferRow: View {
    @ObservedObject var item: TransferItem

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.direction == .download ? "arrow.down.circle" : "arrow.up.circle")
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).lineLimit(1)
                if item.state == .running {
                    if let fraction = item.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
                }
                Text(statusText).font(.caption).foregroundStyle(statusColor).lineLimit(2)
            }
            Spacer()
            if item.state.isActive {
                Button { item.cancel() } label: { Image(systemName: "xmark") }
                    .glassIconButton()
                    .controlSize(.small)
                    .help("取消")
                    .accessibilityLabel("取消傳輸")
            } else if item.state == .finished {
                Button { NSWorkspace.shared.activateFileViewerSelecting([item.localURL]) } label: { Image(systemName: "magnifyingglass") }
                    .glassIconButton()
                    .controlSize(.small)
                    .help("在 Finder 中顯示")
                    .accessibilityLabel("在 Finder 中顯示")
            }
        }
        .padding(.vertical, 4)
    }

    private var statusText: String {
        let done = Format.bytes.string(fromByteCount: item.transferred)
        let total = item.totalBytes.map { Format.bytes.string(fromByteCount: $0) }
        switch item.state {
        case .queued: return "等待中"
        case .running: return total.map { "\(done) / \($0)" } ?? done
        case .finished: return item.direction == .download ? "已下載 · \(total ?? done)" : "已上傳 · \(total ?? done)"
        case .failed(let m): return "失敗：\(m)"
        case .cancelled: return "已取消"
        }
    }

    private var statusColor: Color {
        if case .failed = item.state { return .red }
        return .secondary
    }
}

// MARK: Log

struct LogPage: View {
    @ObservedObject var log: TranscriptLog

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("通訊紀錄（密碼不會記錄）").foregroundStyle(.secondary)
                Spacer()
                Button("拷貝全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.text, forType: .string)
                }
                .glassCapsuleButton()
                Button("清除") { log.clear() }
                    .glassCapsuleButton()
            }
            .padding(12)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(log.lines) { line in
                            Text(line.text)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(color(line.direction))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(line.id)
                        }
                    }
                    .padding(12)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: log.lines.count) { _, _ in
                    if let last = log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private func color(_ d: TranscriptDirection) -> Color {
        switch d {
        case .request: return .primary
        case .response: return .secondary
        case .info: return .blue
        }
    }
}
