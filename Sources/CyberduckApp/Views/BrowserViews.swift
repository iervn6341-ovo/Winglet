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

/// Root of the content area: the file browser, with the transfers / log panel sliding out
/// from the trailing edge on top of it.
struct BrowserRootView: View {
    @ObservedObject var model: BrowserModel
    let commands: CommandsProxy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if let banner = model.banner {
                BannerView(text: banner) { model.banner = nil }
                    .padding([.horizontal, .top], 12)
                    .transition(.opacity)
            }
            FilesPage(model: model, commands: commands)
        }
        .overlay(alignment: .trailing) {
            if model.activity != nil {
                ActivityPanel(model: model, commands: commands)
                    .transition(reduceMotion ? .opacity
                                             : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.banner)
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : ActivityPanel.motion, value: model.activity)
        .frame(minWidth: 480, minHeight: 320)
    }
}

struct BannerView: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).font(Typo.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                .innerAction(circle: true)
                .help("關閉訊息")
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
                    .glassCapsuleButton(prominent: true, size: .large)
            }
        case .connecting:
            PlaceholderView(symbol: nil, title: "正在連線到 \(model.account?.displayName ?? "")…", message: model.account?.subtitle ?? "") {
                Button("取消") { Task { await model.disconnect() } }
                    .glassCapsuleButton(size: .large)
            }
        case .failed(let message):
            PlaceholderView(symbol: "exclamationmark.triangle", title: "無法連線", message: message) {
                HStack(spacing: 10) {
                    Button("編輯帳號…") { if let a = model.account { commands.target?.editAccount(a) } }
                        .glassCapsuleButton(size: .large)
                    Button("重試") { model.retry() }
                        .glassCapsuleButton(prominent: true, size: .large)
                }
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
    @State private var dropTargeted = false

    var body: some View {
        FileTableView(model: model, commands: commands, dropTargeted: $dropTargeted)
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
                        .font(Typo.meta)
                        .foregroundStyle(.secondary)
                        .allowsHitTesting(false)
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
