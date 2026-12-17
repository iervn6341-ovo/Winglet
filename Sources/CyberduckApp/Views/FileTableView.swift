import AppKit
import Quartz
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
        // Inside the app rows can be dropped on folders (or another tab) to move or copy them.
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        let menu = NSMenu()
        menu.delegate = coordinator
        table.menu = menu
        table.onOpen = { [weak coordinator] in coordinator?.openSelection() }
        table.onReturn = { [weak coordinator] in coordinator?.renameSelection() }
        table.onSpace = { [weak coordinator] in coordinator?.toggleQuickLook() }
        table.onSlowClick = { [weak coordinator] row in coordinator?.beginRename(row: row) }
        table.onDelete = { [weak coordinator] in coordinator?.deleteSelection() }
        table.previewSource = coordinator.preview
        coordinator.preview.table = table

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
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
                             NSFilePromiseProviderDelegate, NSTextFieldDelegate {
        weak var table: NSTableView?
        let preview = QuickLookSource()
        private var previewToken = 0
        /// The item being renamed in place and its name field. Reloads wait until it ends.
        private var renaming: (item: RemoteItem, field: NSTextField)?
        private var reloadPending = false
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
                if renaming != nil {
                    reloadPending = true
                } else {
                    rows = newRows
                    table?.reloadData()
                }
            }
            applySelection(parent.model.selection)
            if let id = parent.model.pendingRename {
                // Menus ask for a rename through the model; start it once this update is done.
                DispatchQueue.main.async { [weak self] in
                    guard let self, let model = self.model, model.pendingRename == id else { return }
                    model.pendingRename = nil
                    if let row = self.rows.firstIndex(where: { $0.id == id }) { self.beginRename(row: row) }
                }
            }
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
            // Frame-based cells: column widths change on every frame of a sidebar or window resize,
            // and laying out Auto Layout constraints in every visible cell made those frames miss.
            let cell = FileCellView()
            cell.identifier = id
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = column == .name ? .byTruncatingMiddle : .byTruncatingTail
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
            if column == .name {
                let image = NSImageView()
                cell.addSubview(image)
                cell.imageView = image
            }
            return cell
        }

        // MARK: Selection and activation

        func tableViewSelectionDidChange(_ notification: Notification) {
            (table as? FileNSTableView)?.cancelSlowClick()
            if preview.isShowing { loadPreview() }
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

        // MARK: Quick Look (space)

        /// Space shows the selection in Quick Look, or closes it. Files are downloaded to a
        /// temporary folder first (each version once); the panel shows their names meanwhile.
        func toggleQuickLook() {
            guard let panel = QLPreviewPanel.shared() else { return }
            if preview.isShowing { panel.orderOut(nil); return }
            guard !selectedItems.isEmpty else { NSSound.beep(); return }
            loadPreview()
            panel.makeKeyAndOrderFront(nil)
        }

        func loadPreview() {
            guard let model else { return }
            let targets = selectedItems
            previewToken += 1
            let token = previewToken
            preview.items = targets.map { PreviewItem(url: nil, title: $0.name) }
            preview.reload()
            for (index, item) in targets.enumerated() where !item.isDirectory {
                Task { [weak self] in
                    do {
                        let url = try await model.previewCopy(of: item)
                        guard let self, self.previewToken == token, index < self.preview.items.count else { return }
                        self.preview.items[index] = PreviewItem(url: url, title: item.name)
                        self.preview.reload()
                    } catch {
                        model.transcript.log(.info, "快速預覽「\(item.name)」失敗：\(error.localizedDescription)")
                    }
                }
            }
        }

        // MARK: Rename in place (Return, slow second click)

        func renameSelection() {
            guard let table, table.selectedRowIndexes.count == 1, let row = table.selectedRowIndexes.first else {
                NSSound.beep()
                return
            }
            beginRename(row: row)
        }

        func beginRename(row: Int) {
            guard let table, renaming == nil, row >= 0, row < rows.count, model?.isConnected == true else { return }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
            guard let name = Column.allCases.firstIndex(of: .name),
                  let cell = table.view(atColumn: name, row: row, makeIfNecessary: true) as? NSTableCellView,
                  let field = cell.textField else { return }
            let item = rows[row]
            renaming = (item, field)
            field.isEditable = true
            field.isSelectable = true
            field.drawsBackground = true
            field.backgroundColor = .textBackgroundColor
            field.textColor = .labelColor
            field.lineBreakMode = .byClipping
            field.delegate = self
            table.window?.makeFirstResponder(field)
            // Like Finder: the name is selected without its extension.
            let stem = item.isDirectory ? item.name : (item.name as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem.isEmpty ? item.name : stem).utf16.count)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let renaming, notification.object as? NSTextField === renaming.field else { return }
            finishRename(commit: true)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard renaming != nil, selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            finishRename(commit: false)  // Esc keeps the old name
            return true
        }

        private func finishRename(commit: Bool) {
            guard let (item, field) = renaming else { return }
            let typed = ((field.currentEditor() as? NSTextView)?.string ?? field.stringValue)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            renaming = nil
            field.abortEditing()
            field.delegate = nil
            field.isEditable = false
            field.isSelectable = false
            field.drawsBackground = false
            field.textColor = nil
            field.lineBreakMode = .byTruncatingMiddle
            if commit, !typed.isEmpty, typed != item.name {
                field.stringValue = typed
                model?.rename(item, to: typed)
            } else {
                field.stringValue = item.name
            }
            table?.window?.makeFirstResponder(table)
            if reloadPending, let parent {
                reloadPending = false
                update(from: parent)
            }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            let targets = targetItems
            let commands = parent?.commands
            if targets.isEmpty {
                menu.addItem(item("新增資料夾…") { commands?.target?.newFolder() })
                menu.addItem(item("上傳…") { commands?.target?.chooseUpload() })
                menu.addItem(.separator())
                let paste = item("貼上") { commands?.target?.pasteItems() }
                paste.isEnabled = RemoteClipboard.shared.current != nil
                    || NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
                menu.addItem(paste)
                menu.addItem(item("拷貝路徑") { commands?.target?.copyPaths([]) })
                menu.addItem(.separator())
                menu.addItem(item("重新整理") { [weak self] in self?.model?.refresh() })
                return
            }
            if targets.count == 1, let folder = targets.first, folder.isDirectory {
                menu.addItem(item("開啟") { [weak self] in self?.model?.open(folder) })
            }
            menu.addItem(item("下載") { [weak self] in self?.model?.download(targets) })
            menu.addItem(.separator())
            menu.addItem(item("拷貝") { commands?.target?.copyItems(targets) })
            menu.addItem(item("拷貝路徑") { commands?.target?.copyPaths(targets) })
            menu.addItem(item("複製至…") { commands?.target?.chooseDestination(for: targets, move: false) })
            menu.addItem(item("移動至…") { commands?.target?.chooseDestination(for: targets, move: true) })
            if targets.count == 1, let single = targets.first, let row = rows.firstIndex(of: single) {
                menu.addItem(.separator())
                menu.addItem(item("重新命名") { [weak self] in self?.beginRename(row: row) })
            }
            menu.addItem(.separator())
            menu.addItem(item("刪除…") { commands?.target?.delete(targets) })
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

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            guard let model, let directory = model.currentDirectory else { return }
            InternalDrag.current = InternalDrag(model: model, directory: directory,
                                                items: rowIndexes.compactMap { $0 < rows.count ? rows[$0] : nil })
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                       endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            InternalDrag.current = nil
        }

        /// Where rows dragged inside the app would go: the folder row under the pointer, else this
        /// tab's current folder (only when they come from another folder or tab).
        private func internalDestination(_ drag: InternalDrag, row: Int, operation: NSTableView.DropOperation) -> (RemoteItem, Int)? {
            if operation == .on, row >= 0, row < rows.count, rows[row].isDirectory,
               !drag.items.contains(where: { $0.id == rows[row].id }) {
                return (rows[row], row)
            }
            guard let current = model?.currentDirectory,
                  !(drag.model === model && drag.directory.id == current.id) else { return nil }
            return (current, -1)
        }

        /// Same connection: move (⌥ copies), like Finder on one disk. Another tab: copy.
        private func internalOperation(_ drag: InternalDrag) -> NSDragOperation {
            drag.model === model && !NSEvent.modifierFlags.contains(.option) ? .move : .copy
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
            if let drag = InternalDrag.current, info.draggingSource is FileNSTableView {
                guard model?.isConnected == true, let (_, target) = internalDestination(drag, row: row, operation: dropOperation) else { return [] }
                tableView.setDropRow(target, dropOperation: .on)
                return internalOperation(drag)
            }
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
            if let drag = InternalDrag.current, info.draggingSource is FileNSTableView {
                guard let model, let (destination, _) = internalDestination(drag, row: row, operation: dropOperation),
                      let source = drag.model else { return false }
                model.transfer(drag.items, in: drag.directory, of: source, into: destination,
                               move: internalOperation(drag) == .move)
                return true
            }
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

/// Table with Finder's keys: Return renames, ⌘↓ / ⌘O open, space toggles Quick Look, ⌘⌫ deletes;
/// a second, slow click on a selected name renames it.
final class FileNSTableView: NSTableView {
    var onOpen: (() -> Void)?
    var onReturn: (() -> Void)?
    var onSpace: (() -> Void)?
    var onDelete: (() -> Void)?
    var onSlowClick: ((Int) -> Void)?
    var previewSource: QuickLookSource?
    private var slowClick: DispatchWorkItem?

    func cancelSlowClick() {
        slowClick?.cancel()
        slowClick = nil
    }

    override func mouseDown(with event: NSEvent) {
        cancelSlowClick()
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        let onName = column(at: point) == tableColumns.firstIndex { $0.identifier.rawValue == FileTableView.Column.name.rawValue }
        // Armed only by a plain single click on the name of the row that is already the only selection.
        let armed = event.clickCount == 1 && onName && row >= 0 && selectedRowIndexes == IndexSet(integer: row)
            && window?.firstResponder === self && event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        super.mouseDown(with: event)  // returns after the mouse goes up, or after a drag
        guard armed, let window else { return }
        let up = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard hypot(up.x - point.x, up.y - point.y) < 4 else { return }
        let work = DispatchWorkItem { [weak self] in self?.onSlowClick?(row) }
        slowClick = work
        // Waits out the double-click interval so a double click still opens instead.
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewSource != nil }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = previewSource
        panel.delegate = previewSource
        previewSource?.isControlling = true
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        previewSource?.isControlling = false
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        (delegate as? FileTableView.Coordinator)?.draggingEnded()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        super.draggingEnded(sender)
        (delegate as? FileTableView.Coordinator)?.draggingEnded()
    }

    override func keyDown(with event: NSEvent) {
        cancelSlowClick()
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 36, 76: onReturn?()                       // Return, Enter
        case 125 where command, 31 where command: onOpen?()  // ⌘↓, ⌘O
        case 49 where !command: onSpace?()             // space
        case 51 where command: onDelete?()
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

/// A table cell laid out with frames: icon (name column only) and one line of text,
/// vertically centred. Cheaper than constraints when column widths animate.
final class FileCellView: NSTableCellView {
    override func layout() {
        super.layout()
        let b = bounds
        var x: CGFloat = 2
        if let image = imageView {
            image.frame = NSRect(x: x, y: ((b.height - 16) / 2).rounded(), width: 16, height: 16)
            x = image.frame.maxX + 6
        }
        if let text = textField {
            let h = ceil(text.intrinsicContentSize.height)
            text.frame = NSRect(x: x, y: ((b.height - h) / 2).rounded(), width: max(0, b.width - x - 2), height: h)
        }
    }
}

/// Rows dragged from a file list, for drops on folders or other tabs inside the app.
@MainActor
struct InternalDrag {
    static var current: InternalDrag?
    weak var model: BrowserModel?
    let directory: RemoteItem
    let items: [RemoteItem]

    init(model: BrowserModel, directory: RemoteItem, items: [RemoteItem]) {
        self.model = model
        self.directory = directory
        self.items = items
    }
}

/// Feeds the system Quick Look panel from the file list.
@MainActor
final class QuickLookSource: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var items: [PreviewItem] = []
    weak var table: NSTableView?
    var isControlling = false

    var isShowing: Bool {
        isControlling && QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func reload() {
        guard isControlling else { return }
        QLPreviewPanel.shared().reloadData()
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { items.count }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { index < items.count ? items[index] : nil }
    }

    /// Arrow keys in the panel move the selection in the list, as in Finder.
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            guard event.type == .keyDown, let table, [123, 124, 125, 126].contains(event.keyCode) else { return false }
            table.keyDown(with: event)
            return true
        }
    }
}

final class PreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL?, title: String) {
        previewItemURL = url
        previewItemTitle = title
    }
}
