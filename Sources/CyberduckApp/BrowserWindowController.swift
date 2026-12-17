import AppKit
import Combine
import SwiftUI
import DuckCore

extension NSToolbarItem.Identifier {
    static let activity = NSToolbarItem.Identifier("activity")
    static let refresh = NSToolbarItem.Identifier("refresh")
    static let newFolder = NSToolbarItem.Identifier("newFolder")
    static let upload = NSToolbarItem.Identifier("upload")
    static let download = NSToolbarItem.Identifier("download")
    static let delete = NSToolbarItem.Identifier("delete")
    static let disconnect = NSToolbarItem.Identifier("disconnect")
    static let search = NSToolbarItem.Identifier("search")
}

/// One window = one browser tab = one connection. Windows join a native macOS tab group,
/// so ⌘T, the tab bar's + button and "Merge All Windows" all work as in Finder or Safari.
@MainActor
final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate, NSToolbarItemValidation, NSMenuItemValidation, BrowserCommands {
    static let tabbingIdentifier = "CyberduckSwift.browser"
    private(set) static var all: [BrowserWindowController] = []

    let model = BrowserModel()
    private let commands = CommandsProxy()
    private weak var activityItem: NSToolbarItem?
    private var cancellables = Set<AnyCancellable>()
    private var closingConfirmed = false

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.tabbingMode = .preferred
        window.tabbingIdentifier = Self.tabbingIdentifier
        window.titleVisibility = .visible
        window.minSize = NSSize(width: 760, height: 420)
        super.init(window: window)
        window.delegate = self
        commands.target = self
        model.window = window

        let split = NSSplitViewController()
        let sidebarHost = NSHostingController(
            rootView: SidebarView(accounts: AppServices.shared.accounts, model: model, commands: commands))
        let contentHost = NSHostingController(rootView: BrowserRootView(model: model, commands: commands))
        // Keep SwiftUI from resizing the window to its ideal size; the window frame is ours.
        sidebarHost.sizingOptions = []
        contentHost.sizingOptions = []
        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebar.minimumThickness = 220
        sidebar.maximumThickness = 360
        sidebar.canCollapse = true
        let content = NSSplitViewItem(viewController: contentHost)
        content.titlebarSeparatorStyle = .automatic
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1040, height: 640))
        window.setFrameAutosaveName("BrowserWindow")

        let toolbar = NSToolbar(identifier: "BrowserToolbar")
        toolbar.delegate = self
        // Native "Icon and Text": each toolbar button shows its name underneath.
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        model.onChange = { [weak self] in self?.updateTitle() }
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.syncActivityItem()
                self?.window?.toolbar?.validateVisibleItems()
            }
            .store(in: &cancellables)
        // Transfer progress lives on its own object; keep the toolbar badge current with it.
        model.transfers.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.syncActivityItem() }
            .store(in: &cancellables)
        updateTitle()
        Self.all.append(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Tabs

    /// Opens a new browser window as a tab of `sibling` (or as a new window).
    @discardableResult
    static func open(account: Account? = nil, besides sibling: NSWindow? = nil) -> BrowserWindowController {
        let controller = BrowserWindowController()
        if let sibling, let window = controller.window {
            sibling.addTabbedWindow(window, ordered: .above)
            window.makeKeyAndOrderFront(nil)
        } else {
            controller.showWindow(nil)
            controller.window?.center()
        }
        if let account { controller.model.connect(account) }
        return controller
    }

    /// Target of the tab bar's "+" button and of File › New Tab.
    override func newWindowForTab(_ sender: Any?) {
        Self.open(besides: window)
    }

    private func updateTitle() {
        window?.title = model.title
        window?.subtitle = model.subtitle
        window?.tab.title = model.title
        window?.tab.toolTip = model.account.map { "\($0.displayName)\n\($0.subtitle)" }
    }

    /// Makes the window tall enough for a sheet of `sheetHeight` (plus room for the rows the
    /// editor can add, such as the private key), growing downwards and staying on its screen.
    /// Returns a closure that puts the window back if the user has not resized it meanwhile.
    private func growToFit(sheetHeight: CGFloat) -> (() -> Void)? {
        guard let window, let screen = window.screen ?? NSScreen.main else { return nil }
        let needed = sheetHeight + 120
        let current = window.contentLayoutRect.height
        guard needed > current else { return nil }
        let original = window.frame
        var frame = original
        let visible = screen.visibleFrame
        let extra = min(needed - current, visible.height - frame.height)
        guard extra > 0 else { return nil }
        frame.size.height += extra
        frame.origin.y = max(visible.minY, frame.origin.y - extra)
        window.setFrame(frame, display: true, animate: true)
        return { [weak window] in
            guard let window, window.frame == frame else { return }
            window.setFrame(original, display: true, animate: true)
        }
    }

    // MARK: Window delegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closingConfirmed || model.transfers.activeCount == 0 { return true }
        Task {
            let ok = await Alerts.confirm(window: window, title: "要關閉這個分頁嗎？",
                                          message: "還有 \(model.transfers.activeCount) 個傳輸正在進行，關閉後會被取消。",
                                          action: "關閉分頁", destructive: true)
            if ok {
                closingConfirmed = true
                window?.performClose(nil)
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        let model = self.model
        Task { await model.disconnect() }
        Self.all.removeAll { $0 === self }
    }

    // MARK: BrowserCommands

    func connect(_ account: Account, newTab: Bool) {
        // Reuse this tab when it is idle; otherwise keep the existing connection and open a new tab.
        if !newTab || model.state == .idle || model.account == nil {
            model.connect(account)
        } else if model.account?.id == account.id && model.state == .connected {
            model.refresh()
        } else {
            Self.open(account: account, besides: window)
        }
    }

    func editAccount(_ account: Account?) {
        guard let content = window?.contentViewController else { return }
        var host: NSViewController?
        var restore: (() -> Void)?
        let editor = AccountEditorView(original: account, onFinish: { [weak self] saved in
            if let host { content.dismiss(host) }
            restore?()
            if let saved, let self, self.model.account?.id == saved.id, self.model.state != .connected {
                self.model.connect(saved)
            }
        }, openSettings: {
            if let host { content.dismiss(host) }
            restore?()
            AppDelegate.shared?.showSettings(page: 1)
        })
        let controller = NSHostingController(rootView: editor)
        controller.title = account == nil ? "新增帳號" : "編輯帳號"
        // The sheet is exactly as tall as its content; it follows the content as rows appear or go.
        controller.sizingOptions = [.preferredContentSize]
        host = controller
        restore = growToFit(sheetHeight: controller.view.fittingSize.height)
        content.presentAsSheet(controller)
    }

    /// "複製至… / 移動至…": picks a folder on this connection, then copies or moves `items` there.
    func chooseDestination(for items: [RemoteItem], move: Bool) {
        guard let content = window?.contentViewController, let fs = model.fs,
              let directory = model.currentDirectory, !items.isEmpty else { return }
        var host: NSViewController?
        let picker = FolderPickerView(title: move ? "將 \(items.count) 個項目移動至" : "將 \(items.count) 個項目複製至",
                                      action: move ? "移動" : "複製", fs: fs, path: model.path,
                                      excluded: Set(items.filter(\.isDirectory).map(\.id))) { [weak self] destination in
            if let host { content.dismiss(host) }
            guard let self, let destination else { return }
            self.model.transfer(items, in: directory, of: self.model, into: destination, move: move)
        }
        let controller = NSHostingController(rootView: picker)
        controller.sizingOptions = [.preferredContentSize]
        host = controller
        content.presentAsSheet(controller)
    }

    /// ⌘C: remembers the selection for ⌘V (here or in another tab).
    func copyItems(_ items: [RemoteItem]) {
        guard model.isConnected, let directory = model.currentDirectory, !items.isEmpty else { return }
        RemoteClipboard.shared.copy(items, in: directory, from: model)
    }

    /// ⌘V: copies what ⌘C remembered into the current folder; files copied in Finder are uploaded.
    func pasteItems() {
        guard model.isConnected, let destination = model.currentDirectory else { return }
        if let entry = RemoteClipboard.shared.current, let source = entry.source {
            model.transfer(entry.items, in: entry.directory, of: source, into: destination, move: false)
        } else if let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self],
                                                               options: [.urlReadingFileURLsOnly: true]) as? [URL],
                  !urls.isEmpty {
            model.upload(urls)
        }
    }

    func deleteAccount(_ account: Account) {
        Task {
            let ok = await Alerts.confirm(window: window, title: "要刪除帳號「\(account.displayName)」嗎？",
                                          message: "帳號設定與儲存在鑰匙圈中的密碼或登入權杖會一併移除，伺服器上的檔案不受影響。",
                                          action: "刪除帳號", destructive: true)
            if ok { AppServices.shared.accounts.remove(account) }
        }
    }

    func newFolder() {
        Task {
            if let name = await Alerts.prompt(window: window, title: "新增資料夾", message: "輸入資料夾名稱：",
                                              initial: "未命名資料夾", action: "建立") {
                model.createFolder(named: name)
            }
        }
    }

    /// Renames in place in the file list, like Finder (also Return, or a slow second click).
    func rename(_ item: RemoteItem) {
        model.pendingRename = item.id
    }

    /// ⌥⌘C: the selected items' paths, one per line, or the current folder's when nothing is selected.
    func copyPaths(_ items: [RemoteItem]) {
        guard model.isConnected else { return }
        let text = items.isEmpty ? model.displayPath(of: nil)
                                 : items.map { model.displayPath(of: $0) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func delete(_ items: [RemoteItem]) {
        guard !items.isEmpty else { return }
        Task {
            if await Alerts.confirmDelete(window: window, names: items.map(\.name), permanent: model.deleteIsPermanent) {
                model.delete(items)
            }
        }
    }

    func chooseUpload() {
        guard let window, model.isConnected else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "上傳"
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK { self?.model.upload(panel.urls) }
        }
    }

    func revealDownloads() {
        NSWorkspace.shared.open(AppServices.shared.preferences.downloadFolder)
    }

    func openSettings(page: Int) {
        AppDelegate.shared?.showSettings(page: page)
    }

    // MARK: Menu / toolbar actions

    @objc func refresh(_ sender: Any?) { model.refresh() }
    @objc func newFolder(_ sender: Any?) { newFolder() }
    @objc func upload(_ sender: Any?) { chooseUpload() }
    @objc func download(_ sender: Any?) { model.download(model.selectedItems) }
    @objc func deleteSelection(_ sender: Any?) { delete(model.selectedItems) }
    @objc func renameSelection(_ sender: Any?) { if let item = model.selectedItems.first { rename(item) } }
    @objc func goUp(_ sender: Any?) { model.goUp() }
    @objc func copyPath(_ sender: Any?) { copyPaths(model.selectedItems) }
    /// ⌘Y, like Finder; space does the same in the file list.
    @objc func quickLook(_ sender: Any?) {
        guard let table = window?.contentView.flatMap(Self.fileTable(in:)) else { return }
        window?.makeFirstResponder(table)  // Quick Look finds its data source through the responder chain
        table.onSpace?()
    }

    private static func fileTable(in view: NSView) -> FileNSTableView? {
        if let table = view as? FileNSTableView { return table }
        for sub in view.subviews { if let found = fileTable(in: sub) { return found } }
        return nil
    }
    @objc func copy(_ sender: Any?) { copyItems(model.selectedItems) }
    @objc func paste(_ sender: Any?) { pasteItems() }
    @objc func copyTo(_ sender: Any?) { chooseDestination(for: model.selectedItems, move: false) }
    @objc func moveTo(_ sender: Any?) { chooseDestination(for: model.selectedItems, move: true) }
    @objc func disconnect(_ sender: Any?) { Task { await model.disconnect() } }
    @objc func newAccount(_ sender: Any?) { editAccount(nil) }
    @objc func newGroup(_ sender: Any?) {
        Task {
            let accounts = AppServices.shared.accounts
            if let name = await Alerts.prompt(window: window, title: "新增群組", message: "輸入群組名稱：",
                                              initial: SidebarOrdering.uniqueName("新群組", in: accounts.groups),
                                              action: "建立") {
                accounts.addGroup(named: name)
            }
        }
    }

    /// Toolbar button: opens the activity panel on its last page, or closes it.
    @objc func toggleActivity(_ sender: Any?) { animateActivity { $0.toggleActivity() } }

    /// View menu: shows the tagged page, or closes the panel when it is already showing.
    @objc func selectActivity(_ sender: Any?) {
        guard let item = sender as? NSMenuItem, let page = ActivityPage(rawValue: item.tag) else { return }
        animateActivity { $0.toggleActivity(page) }
    }

    private func animateActivity(_ change: (BrowserModel) -> Void) {
        withAnimation(ActivityPanel.motion) { change(model) }
    }

    /// Mirrors panel state on the toolbar button and shows the number of running transfers as a badge.
    private func syncActivityItem() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let item = self.activityItem else { return }
            let open = self.model.activity != nil
            let symbol = open ? "sidebar.right" : "arrow.up.arrow.down"
            if item.image?.accessibilityDescription != (open ? "關閉傳輸與紀錄" : "傳輸與紀錄") {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: open ? "關閉傳輸與紀錄" : "傳輸與紀錄")
            }
            let active = self.model.transfers.activeCount
            item.badge = active > 0 ? .count(active) : nil
            item.toolTip = active > 0 ? "傳輸與紀錄（\(active) 個進行中）" : "傳輸與紀錄"
        }
    }

    private func isEnabled(_ action: Selector?) -> Bool {
        switch action {
        case #selector(refresh(_:)), #selector(newFolder(_:)), #selector(upload(_:)), #selector(disconnect(_:)):
            return model.isConnected || (action == #selector(disconnect(_:)) && model.isBusy)
        case #selector(download(_:)), #selector(deleteSelection(_:)), #selector(copy(_:)), #selector(quickLook(_:)),
             #selector(copyTo(_:)), #selector(moveTo(_:)):
            return model.isConnected && !model.selection.isEmpty
        case #selector(copyPath(_:)):
            return model.isConnected
        case #selector(paste(_:)):
            return model.isConnected && (RemoteClipboard.shared.current != nil
                || NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]))
        case #selector(renameSelection(_:)):
            return model.isConnected && model.selection.count == 1
        case #selector(goUp(_:)):
            return model.isConnected && model.path.count > 1
        default:
            return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isEnabled(item.action) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(selectActivity(_:)) {
            item.state = item.tag == model.activity?.rawValue ? .on : .off
            return true
        }
        return isEnabled(item.action)
    }

    // MARK: Search (filter)

    func controlTextDidChange(_ obj: Notification) {
        if let field = obj.object as? NSSearchField { model.filter = field.stringValue }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace,
         .refresh, .newFolder, .upload, .download, .delete, .disconnect, .search, .activity]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .activity:
            // Opens the transfers / log panel that slides out from the trailing edge of the content.
            let item = button(id, "傳輸與紀錄", "arrow.up.arrow.down", #selector(toggleActivity(_:)))
            activityItem = item
            return item
        case .refresh: return button(id, "重新整理", "arrow.clockwise", #selector(refresh(_:)))
        case .newFolder: return button(id, "新增資料夾", "folder.badge.plus", #selector(newFolder(_:)))
        case .upload: return button(id, "上傳", "square.and.arrow.up", #selector(upload(_:)))
        case .download: return button(id, "下載", "square.and.arrow.down", #selector(download(_:)))
        case .delete: return button(id, "刪除", "trash", #selector(deleteSelection(_:)))
        case .disconnect: return button(id, "中斷連線", "eject", #selector(disconnect(_:)))
        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.placeholderString = "篩選此資料夾"
            item.searchField.delegate = self
            item.label = "篩選"
            return item
        default:
            return nil
        }
    }

    private func button(_ id: NSToolbarItem.Identifier, _ label: String, _ symbol: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.target = self
        item.action = action
        item.isBordered = true
        return item
    }
}
