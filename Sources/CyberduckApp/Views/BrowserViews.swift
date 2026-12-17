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
    @State private var position = ScrollPosition(edge: .trailing)
    @State private var offset: CGFloat = 0
    @State private var maxOffset: CGFloat = 0
    @State private var width: CGFloat = 0
    /// Points per second the path scrolls while the pointer rests near an edge (negative: left).
    @State private var edgeSpeed: CGFloat = 0

    /// How close to an edge the pointer has to be to scroll, and the top speed right at the edge.
    private static let edgeZone: CGFloat = 56
    private static let topSpeed: CGFloat = 320

    var body: some View {
        HStack(spacing: 8) {
            Button { model.goUp() } label: { Image(systemName: "chevron.up").frame(width: 14, height: 14) }
                .glassIconButton()
                .disabled(model.path.count <= 1)
                .help("上一層")
                .accessibilityLabel("上一層")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(model.path.enumerated()), id: \.offset) { index, item in
                        if index > 0 {
                            Image(systemName: "chevron.compact.right")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 3)
                                .accessibilityHidden(true)
                        }
                        Button(item.name.isEmpty ? "/" : item.name) { model.go(to: index) }
                            .buttonStyle(PathSegmentStyle(isCurrent: index == model.path.count - 1))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.x }) { _, x in offset = x }
            .onScrollGeometryChange(for: CGFloat.self, of: { max(0, $0.contentSize.width - $0.containerSize.width) }) { _, m in
                maxOffset = m
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): edgeSpeed = speed(at: point.x)
                case .ended: edgeSpeed = 0
                }
            }
            // A soft fade shows that more of the path is hidden on that side.
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: offset > 1 ? 18 : 0)
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: offset < maxOffset - 1 ? 18 : 0)
                }
            }
            .glassCapsuleBackground()
            .task(id: edgeSpeed) { await scrollWhileAtEdge() }
            .onChange(of: model.path.map(\.id)) {
                withAnimation(.easeOut(duration: 0.2)) { position.scrollTo(edge: .trailing) }
            }
            if model.isLoading {
                ProgressView().controlSize(.small).padding(.leading, 2)
            }
        }
    }

    /// Faster the closer the pointer is to the edge; nothing in the middle or when the path fits.
    private func speed(at x: CGFloat) -> CGFloat {
        guard maxOffset > 0, width > 0 else { return 0 }
        let zone = min(Self.edgeZone, width / 4)
        if x > width - zone, offset < maxOffset {
            return Self.topSpeed * max(0.15, (x - (width - zone)) / zone)
        }
        if x < zone, offset > 0 {
            return -Self.topSpeed * max(0.15, (zone - x) / zone)
        }
        return 0
    }

    private func scrollWhileAtEdge() async {
        guard edgeSpeed != 0 else { return }
        var last = ContinuousClock.now
        while !Task.isCancelled, edgeSpeed != 0 {
            try? await Task.sleep(for: .milliseconds(8))
            let now = ContinuousClock.now
            let elapsed = CGFloat((now - last) / .seconds(1))
            last = now
            let next = min(max(0, offset + edgeSpeed * elapsed), maxOffset)
            if next == offset { break }
            offset = next
            position.scrollTo(x: next)
        }
    }
}

/// A path segment: plain text with a light hover capsule, a little stronger while pressed.
private struct PathSegmentStyle: ButtonStyle {
    let isCurrent: Bool

    func makeBody(configuration: Configuration) -> some View {
        Segment(configuration: configuration, isCurrent: isCurrent)
    }

    private struct Segment: View {
        let configuration: ButtonStyleConfiguration
        let isCurrent: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .lineLimit(1)
                .fontWeight(isCurrent ? .semibold : .regular)
                .foregroundStyle(isCurrent || hovering ? .primary : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background {
                    Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.14 : hovering ? 0.08 : 0))
                }
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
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
        let ext = item.isDirectory ? "/folder" : (item.name as NSString).pathExtension.lowercased()
        let key = item.isSymbolicLink ? ext + "@link" : ext
        if let cached = cache[key] { return cached }
        let type: UTType = item.isDirectory ? .folder : (UTType(filenameExtension: ext) ?? .data)
        var image = NSWorkspace.shared.icon(for: type)
        if item.isSymbolicLink, let badge = aliasBadge { image = badged(image, with: badge) }
        cache[key] = image
        return image
    }

    /// The arrow Finder draws on aliases and symbolic links.
    private static let aliasBadge = NSImage(contentsOfFile:
        "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/AliasBadgeIcon.icns")

    private static func badged(_ icon: NSImage, with badge: NSImage) -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            icon.draw(in: rect)
            badge.draw(in: rect)
            return true
        }
    }
}
