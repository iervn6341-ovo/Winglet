import SwiftUI
import DuckCore

/// "複製至… / 移動至…": browse the server's folders and choose where the items go.
/// Starts in the current folder; the breadcrumbs and folder rows navigate, like the browser.
struct FolderPickerView: View {
    let title: String
    let action: String
    let fs: RemoteFileSystem
    /// Folders the chosen items cannot go into (themselves); shown but not enterable.
    let excluded: Set<RemoteItem.ID>
    let onFinish: (RemoteItem?) -> Void

    @State private var path: [RemoteItem]
    @State private var folders: [RemoteItem] = []
    @State private var loading = false
    @State private var error: String?

    init(title: String, action: String, fs: RemoteFileSystem, path: [RemoteItem],
         excluded: Set<RemoteItem.ID>, onFinish: @escaping (RemoteItem?) -> Void) {
        self.title = title
        self.action = action
        self.fs = fs
        self.excluded = excluded
        self.onFinish = onFinish
        _path = State(initialValue: path.isEmpty ? [fs.home] : path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(Typo.section)
            HStack(spacing: 8) {
                Button { go(to: path.count - 2) } label: { Image(systemName: "chevron.up").frame(width: 14, height: 14) }
                    .glassIconButton()
                    .disabled(path.count <= 1)
                    .help("上一層")
                    .accessibilityLabel("上一層")
                Text(path.map { $0.name.isEmpty ? "/" : $0.name }.joined(separator: " › "))
                    .font(Typo.body)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassCapsuleBackground()
            }
            List(folders) { folder in
                Button { if !excluded.contains(folder.id) { open(folder) } } label: {
                    Label(folder.name, systemImage: "folder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(excluded.contains(folder.id))
            }
            .overlay {
                if loading { ProgressView() }
                else if let error { Text(error).font(Typo.meta).foregroundStyle(.red).padding() }
                else if folders.isEmpty { Text("沒有子資料夾").font(Typo.meta).foregroundStyle(.secondary) }
            }
            .frame(minHeight: 240)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack(spacing: 10) {
                Spacer()
                Button("取消") { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
                    .glassCapsuleButton()
                Button("\(action)到「\(path.last?.name.isEmpty == false ? path.last!.name : "/")」") { onFinish(path.last) }
                    .keyboardShortcut(.defaultAction)
                    .glassCapsuleButton(prominent: true)
                    .disabled(path.last.map { excluded.contains($0.id) } ?? true)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task(id: path.last?.id) { await load() }
    }

    private func open(_ folder: RemoteItem) { path.append(folder) }

    private func go(to index: Int) {
        guard path.indices.contains(index) else { return }
        path.removeSubrange((index + 1)...)
    }

    private func load() async {
        guard let folder = path.last else { return }
        loading = true
        error = nil
        do {
            folders = try await fs.list(folder).filter(\.isDirectory)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            folders = []
            self.error = error.localizedDescription
        }
        loading = false
    }
}
