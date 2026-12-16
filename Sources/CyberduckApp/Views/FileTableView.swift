import AppKit
import SwiftUI
import UniformTypeIdentifiers
import DuckCore

/// The remote file list: an AppKit `NSTableView`, because dragging to Finder needs real file
/// promises (`NSFilePromiseProvider`). SwiftUI's `TableRow.itemProvider` was never asked for data
/// when the drop target was Finder. Files are downloaded straight to the drop location when dropped.
/// Dropping Finder files on the table uploads them (handled here too: a SwiftUI `onDrop` around an
/// AppKit view saw the drag but never received the drop).
struct FileTableView: NSViewRepresentable {
    @ObservedObject var model: BrowserModel
    let commands: CommandsProxy
    @Binding var dropTargeted: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        let table = FileNSTableView()
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 6, height: 0)
        table.setAccessibilityLabel("檔案清單")

        for column in Column.allCases {
            let c = NSTableColumn(identifier: column.identifier)
            c.title = column.title
            c.minWidth = column.minWidth
            c.width = column.width
            if let key = column.sortKey {
                c.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true)
            }
            table.addTableColumn(c)
        }
        table.sortDescriptors = [NSSortDescriptor(key: Column.name.sortKey, ascending: true)]

        table.dataSource = coordinator
        table.delegate = coordinator
        table.target = coordinator
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        table.registerForDraggedTypes([.fileURL])
        table.draggingDestinationFeedbackStyle = .none
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.setDraggingSourceOperationMask([], forLocal: true)
        let menu = NSMenu()
        menu.delegate = coordinator
        table.menu = menu
        table.onReturn = { [weak coordinator] in coordinator?.openSelection() }
        table.onDelete = { [weak coordinator] in coordinator?.deleteSelection() }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        coordinator.table = table
        coordinator.update(from: self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.update(from: self)
    }

    // MARK: Columns

    enum Column: String, CaseIterable {
        case name, size, modified, permissions

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue) }
        var title: String {
            switch self {
            case .name: return "名稱"
            case .size: return "大小"
            case .modified: return "修改日期"
            case .permissions: return "權限"
            }
        }
        var sortKey: String? { self == .permissions ? nil : rawValue }
        var minWidth: CGFloat { self == .name ? 180 : 60 }
        var width: CGFloat {
            switch self {
            case .name: return 320
            case .size: return 90
            case .modified: return 170
            case .permissions: return 100
            }
        }
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSFilePromiseProviderDelegate {
        weak var table: NSTableView?
        private var parent: FileTableView?
        private(set) var rows: [RemoteItem] = []
        private var applyingSelection = false
        private let promiseQueue: OperationQueue = {
            let queue = OperationQueue()
            queue.qualityOfService = .userInitiated
            return queue
        }()

        private var model: BrowserModel? { parent?.model }

        func update(from parent: FileTableView) {
            self.parent = parent
            let newRows = sorted(parent.model.visibleItems)
            if newRows.map(\.id) != rows.map(\.id) || newRows != rows {
                rows = newRows
                table?.reloadData()
            }
            applySelection(parent.model.selection)
        }

        private func sorted(_ items: [RemoteItem]) -> [RemoteItem] {
            let descriptor = table?.sortDescriptors.first
            let ascending = descriptor?.ascending ?? true
            let key = descriptor?.key ?? Column.name.rawValue
            let ordered = items.sorted { a, b in
                let result: ComparisonResult
                switch key {
                case Column.size.rawValue:
                    result = a.sortSize == b.sortSize ? .orderedSame : (a.sortSize < b.sortSize ? .orderedAscending : .orderedDescending)
                case Column.modified.rawValue:
                    result = a.sortDate.compare(b.sortDate)
                default:
                    result = a.name.localizedStandardCompare(b.name)
                }
                if result == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
                return ascending ? result == .orderedAscending : result == .orderedDescending
            }
            // Folders stay on top, like Finder's "keep folders on top".
            return ordered.filter(\.isDirectory) + ordered.filter { !$0.isDirectory }
        }

        private func applySelection(_ ids: Set<RemoteItem.ID>) {
            guard let table else { return }
            let indexes = IndexSet(rows.indices.filter { ids.contains(rows[$0].id) })
            guard indexes != table.selectedRowIndexes else { return }
            applyingSelection = true
            table.selectRowIndexes(indexes, byExtendingSelection: false)
            applyingSelection = false
        }

        private var selectedItems: [RemoteItem] {
            guard let table else { return [] }
            return table.selectedRowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil }
        }

        /// The rows a context-menu command applies to: the selection if the clicked row is in it.
        private var targetItems: [RemoteItem] {
            guard let table else { return [] }
            let clicked = table.clickedRow
            if clicked >= 0, clicked < rows.count {
                return table.selectedRowIndexes.contains(clicked) ? selectedItems : [rows[clicked]]
            }
            return selectedItems
        }

        // MARK: Data source

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            rows = sorted(rows)
            tableView.reloadData()
            if let model { applySelection(model.selection) }
        }

        // MARK: Cells

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let tableColumn, row < rows.count, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
            let item = rows[row]
            let id = NSUserInterfaceItemIdentifier("cell-\(column.rawValue)")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? makeCell(id, column: column)
            switch column {
            case .name:
                cell.textField?.stringValue = item.name
                cell.imageView?.image = FileIcon.icon(for: item)
            case .size:
                cell.textField?.stringValue = item.isDirectory ? "—" : item.size.map { Format.bytes.string(fromByteCount: $0) } ?? ""
            case .modified:
                cell.textField?.stringValue = item.modified.map { Format.date.string(from: $0) } ?? ""
            case .permissions:
                cell.textField?.stringValue = item.permissions ?? ""
            }
            return cell
        }

        private func makeCell(_ id: NSUserInterfaceItemIdentifier, column: Column) -> NSTableCellView {
            let cell = NSTableCellView()
            cell.identifier = id
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = column == .name ? .byTruncatingMiddle : .byTruncatingTail
            text.translatesAutoresizingMaskIntoConstraints = false
            switch column {
            case .name:
                text.font = .systemFont(ofSize: NSFont.systemFontSize)
            case .size:
                text.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                text.textColor = .secondaryLabelColor
                text.alignment = .right
            case .modified:
                text.textColor = .secondaryLabelColor
            case .permissions:
                text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
                text.textColor = .secondaryLabelColor
            }
            cell.addSubview(text)
            cell.textField = text
            var constraints = [
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            ]
            if column == .name {
                let image = NSImageView()
                image.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(image)
                cell.imageView = image
                constraints += [
                    image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                    image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    image.widthAnchor.constraint(equalToConstant: 16),
                    image.heightAnchor.constraint(equalToConstant: 16),
                    text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                ]
            } else {
                constraints.append(text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
            }
            NSLayoutConstraint.activate(constraints)
            return cell
        }

        // MARK: Selection and activation

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !applyingSelection, let model else { return }
            let ids = Set(selectedItems.map(\.id))
            if ids != model.selection { model.selection = ids }
        }

        @objc func doubleClicked(_ sender: NSTableView) {
            guard sender.clickedRow >= 0 else { return }
            openSelection()
        }

        func openSelection() {
            guard let model else { return }
            let targets = selectedItems
            if targets.count == 1, let item = targets.first { model.open(item) } else { model.download(targets) }
        }

        func deleteSelection() {
            let targets = selectedItems
            if !targets.isEmpty { parent?.commands.target?.delete(targets) }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let targets = targetItems
            if targets.isEmpty {
                menu.addItem(item("新增資料夾…") { [weak self] in self?.parent?.commands.target?.newFolder() })
                menu.addItem(item("上傳…") { [weak self] in self?.parent?.commands.target?.chooseUpload() })
                menu.addItem(.separator())
                menu.addItem(item("重新整理") { [weak self] in self?.model?.refresh() })
                return
            }
            if targets.count == 1, let folder = targets.first, folder.isDirectory {
                menu.addItem(item("開啟") { [weak self] in self?.model?.open(folder) })
            }
            menu.addItem(item("下載") { [weak self] in self?.model?.download(targets) })
            if targets.count == 1, let single = targets.first {
                menu.addItem(item("重新命名…") { [weak self] in self?.parent?.commands.target?.rename(single) })
            }
            menu.addItem(.separator())
            menu.addItem(item("刪除…") { [weak self] in self?.parent?.commands.target?.delete(targets) })
        }

        private func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
            let menuItem = NSMenuItem(title: title, action: #selector(ClosureMenuTarget.invoke(_:)), keyEquivalent: "")
            let target = ClosureMenuTarget(action)
            menuItem.target = target
            menuItem.representedObject = target  // keeps the target alive with the item
            return menuItem
        }

        // MARK: Drag out (file promises)

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard row < rows.count, model?.isConnected == true else { return nil }
            let item = rows[row]
            let type: UTType = item.isDirectory
                ? .folder
                : (UTType(filenameExtension: (item.name as NSString).pathExtension) ?? .data)
            let provider = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
            provider.userInfo = item
            return provider
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            MainActor.assumeIsolated {
                guard let item = provider.userInfo as? RemoteItem else { return "file" }
                return model?.promisedName(for: item) ?? item.name
            }
        }

        nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue {
            MainActor.assumeIsolated { promiseQueue }
        }

        /// Called on `promiseQueue` once the drop target has chosen `url`. Blocks that queue until the
        /// download ends so the destination sees the file only when it is complete.
        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                             completionHandler: @escaping (Error?) -> Void) {
            let item = provider.userInfo as? RemoteItem
            let done = DispatchSemaphore(value: 0)
            let box = ErrorBox()
            Task { @MainActor [weak self] in
                defer { done.signal() }
                guard let item, let model = self?.model else {
                    box.error = DuckError.notConnected
                    return
                }
                do {
                    try await model.fulfilPromise(item, at: url)
                } catch {
                    model.transcript.log(.info, "拖曳「\(item.name)」到 Finder 失敗：\(error.localizedDescription)")
                    box.error = error
                }
            }
            done.wait()
            completionHandler(box.error)
        }

        // MARK: Drop in (upload)

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int,
                       proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            // The table's own rows carry file promises; they are not uploads.
            if info.draggingSource as? NSTableView === tableView { return [] }
            guard model?.isConnected == true,
                  info.draggingPasteboard.canReadObject(forClasses: [NSURL.self],
                                                        options: [.urlReadingFileURLsOnly: true]) else { return [] }
            tableView.setDropRow(-1, dropOperation: .on)
            setDropTargeted(true)
            return .copy
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int,
                       dropOperation: NSTableView.DropOperation) -> Bool {
            setDropTargeted(false)
            let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                           options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !urls.isEmpty, let model else { return false }
            model.upload(urls)
            return true
        }

        func draggingEnded() { setDropTargeted(false) }

        private func setDropTargeted(_ value: Bool) {
            if parent?.dropTargeted != value { parent?.dropTargeted = value }
        }
    }
}

/// Table with keyboard shortcuts: Return opens, ⌘⌫ deletes.
final class FileNSTableView: NSTableView {
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        (delegate as? FileTableView.Coordinator)?.draggingEnded()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        super.draggingEnded(sender)
        (delegate as? FileTableView.Coordinator)?.draggingEnded()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onReturn?()  // Return, Enter
        case 51 where event.modifierFlags.contains(.command): onDelete?()
        default: super.keyDown(with: event)
        }
    }
}

private final class ClosureMenuTarget: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke(_ sender: Any?) { action() }
}

private final class ErrorBox: @unchecked Sendable {
    var error: Error?
}

