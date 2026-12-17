import SwiftUI
import DuckCore

/// Transfers and protocol log in one floating glass panel that slides out from the trailing edge
/// of the browser (Control Center module look). It opens from a toolbar button, which lives in
/// AppKit's toolbar, so it slides in rather than morphing out of the button.
/// Page switching uses the native `role = .tabs` segmented control; dense content sits on a
/// stable reading surface inside the glass.
struct ActivityPanel: View {
    @ObservedObject var model: BrowserModel
    let commands: CommandsProxy

    static let motion = Animation.spring(response: 0.36, dampingFraction: 0.84)
    static let width: CGFloat = 400

    private var page: Binding<Int> {
        Binding(get: { (model.activity ?? model.lastActivity).rawValue },
                set: { value in if let p = ActivityPage(rawValue: value) { model.showActivity(p) } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                NativeSegmentedTabs(labels: ActivityPage.allCases.map(\.title), selection: page,
                                    accessibilityLabel: "傳輸與紀錄")
                    .fixedSize()
                Spacer(minLength: 8)
                Button { withAnimation(Self.motion) { model.showActivity(nil) } } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold))
                }
                .innerAction(circle: true)
                .keyboardShortcut(.cancelAction)
                .help("關閉（esc）")
                .accessibilityLabel("關閉傳輸與紀錄")
            }
            switch model.activity ?? model.lastActivity {
            case .transfers: TransfersPane(transfers: model.transfers, commands: commands)
            case .log: LogPane(log: model.transcript)
            }
        }
        .padding(GlassTokens.moduleInset)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .glassModule()
        .shadow(color: .black.opacity(0.16), radius: 18, x: 4, y: 6)
        .padding(10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("傳輸與紀錄")
    }
}

/// Readable surface for dense content inside a glass module (no glass on each row).
struct ReadingSurface<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GlassTokens.innerRadius, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(Color(nsColor: .textBackgroundColor).opacity(0.72)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .clipShape(shape)
    }
}

// MARK: Transfers

struct TransfersPane: View {
    @ObservedObject var transfers: TransferManager
    let commands: CommandsProxy

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(transfers.activeCount > 0 ? "\(transfers.activeCount) 個傳輸進行中" : "沒有進行中的傳輸")
                    .font(Typo.meta)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("下載資料夾") { commands.target?.revealDownloads() }
                    .innerAction()
                    .help("在 Finder 中開啟下載資料夾")
                Button("清除已完成") { transfers.clearFinished() }
                    .innerAction()
                    .disabled(transfers.items.allSatisfy { $0.state.isActive })
            }
            ReadingSurface {
                if transfers.items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(.secondary)
                        Text("尚無傳輸").font(Typo.section)
                        Text("下載與上傳會列在這裡，可以隨時取消。")
                            .font(Typo.meta)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(transfers.items) { item in
                                TransferRow(item: item)
                                if item.id != transfers.items.last?.id {
                                    Divider().padding(.leading, 44)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
    }
}

struct TransferRow: View {
    @ObservedObject var item: TransferItem

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: item.direction.symbolName)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(Typo.body).lineLimit(1).truncationMode(.middle)
                if item.state == .running {
                    if let fraction = item.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
                }
                Text(statusText).font(Typo.caption).foregroundStyle(statusColor).lineLimit(2).monospacedDigit()
            }
            Spacer(minLength: 4)
            if item.state.isActive {
                Button { item.cancel() } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                    .innerAction(circle: true)
                    .help("取消")
                    .accessibilityLabel("取消傳輸 \(item.name)")
            } else if item.state == .finished, let localURL = item.localURL {
                Button { NSWorkspace.shared.activateFileViewerSelecting([localURL]) } label: {
                    Image(systemName: "magnifyingglass").font(.caption.weight(.bold))
                }
                .innerAction(circle: true)
                .help("在 Finder 中顯示")
                .accessibilityLabel("在 Finder 中顯示 \(item.name)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var statusText: String {
        let done = Format.bytes.string(fromByteCount: item.transferred)
        let total = item.totalBytes.map { Format.bytes.string(fromByteCount: $0) }
        switch item.state {
        case .queued: return "等待中"
        case .running: return total.map { "\(done) / \($0)" } ?? done
        case .finished:
            switch item.direction {
            case .download: return "已下載 · \(total ?? done)"
            case .upload: return "已上傳 · \(total ?? done)"
            case .copy: return "已複製"
            case .move: return "已搬移"
            }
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

struct LogPane: View {
    @ObservedObject var log: TranscriptLog

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("通訊紀錄（不記錄密碼）").font(Typo.meta).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("拷貝全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.text, forType: .string)
                }
                .innerAction()
                .disabled(log.lines.isEmpty)
                Button("清除") { log.clear() }
                    .innerAction()
                    .disabled(log.lines.isEmpty)
            }
            ReadingSurface {
                if log.lines.isEmpty {
                    Text("連線後，與伺服器之間的指令與回應會顯示在這裡。")
                        .font(Typo.meta)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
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
                            .padding(10)
                        }
                        .onAppear { if let last = log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) } }
                        .onChange(of: log.lines.count) { _, _ in
                            if let last = log.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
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

extension TransferDirection {
    var symbolName: String {
        switch self {
        case .download: return "arrow.down.circle"
        case .upload: return "arrow.up.circle"
        case .copy: return "plus.square.on.square"
        case .move: return "arrow.right.square"
        }
    }
}
