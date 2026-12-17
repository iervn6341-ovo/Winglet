import AppKit
import DuckCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static private(set) weak var shared: AppDelegate?
    private var settings: SettingsWindowController?
    private let quickConnectMenu = NSMenu(title: "快速連線")

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        NSWindow.allowsAutomaticWindowTabbing = true
        NSApp.mainMenu = buildMainMenu()
        BrowserWindowController.open()
        NSApp.activate()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { BrowserWindowController.open() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Quits right away unless transfers are running. There is intentionally no donation reminder.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let active = BrowserWindowController.all.reduce(0) { $0 + $1.model.transfers.activeCount }
        guard active > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "要結束 Winglet 嗎？"
        alert.informativeText = "還有 \(active) 個傳輸正在進行，結束後會被取消。"
        let quit = alert.addButton(withTitle: "結束")
        quit.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func showSettings(page: Int) {
        if settings == nil { settings = SettingsWindowController() }
        settings?.show(page: page)
    }

    @objc func showSettings(_ sender: Any?) { showSettings(page: 0) }

    @objc func toggleHiddenFiles(_ sender: Any?) {
        AppServices.shared.preferences.showHiddenFiles.toggle()
    }

    @objc func newBrowserWindow(_ sender: Any?) {
        BrowserWindowController.open()
    }

    /// File › New Tab: open in the key browser window's tab group, or a new window.
    @objc func newTab(_ sender: Any?) {
        let key = NSApp.keyWindow?.windowController as? BrowserWindowController
        BrowserWindowController.open(besides: key?.window ?? BrowserWindowController.all.last?.window)
    }

    @objc func quickConnect(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let account = AppServices.shared.accounts.account(id) else { return }
        if let key = NSApp.keyWindow?.windowController as? BrowserWindowController {
            key.connect(account, newTab: true)
        } else {
            BrowserWindowController.open(account: account, besides: BrowserWindowController.all.last?.window)
        }
    }

    // MARK: Quick connect menu (rebuilt on open from the saved accounts)

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === quickConnectMenu else { return }
        menu.removeAllItems()
        let accounts = AppServices.shared.accounts.accounts.sorted {
            ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast)
        }
        if accounts.isEmpty {
            menu.addItem(withTitle: "沒有已儲存的帳號", action: nil, keyEquivalent: "").isEnabled = false
        }
        for (index, account) in accounts.enumerated() {
            let item = NSMenuItem(title: account.displayName, action: #selector(quickConnect(_:)),
                                  keyEquivalent: index < 9 ? String(index + 1) : "")
            item.keyEquivalentModifierMask = [.command, .option]
            item.representedObject = account.id
            item.target = self
            item.image = NSImage(systemSymbolName: account.kind.symbolName, accessibilityDescription: nil)
            item.toolTip = account.subtitle
            menu.addItem(item)
        }
    }

    // MARK: Menus

    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "關於 Winglet", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "設定…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "服務", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(services)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隱藏 Winglet", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "隱藏其他", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "顯示全部", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "結束 Winglet", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu(appMenu, title: "Winglet"))

        let file = NSMenu(title: "檔案")
        file.addItem(withTitle: "新增分頁", action: #selector(newTab(_:)), keyEquivalent: "t")
        file.addItem(withTitle: "新增視窗", action: #selector(newBrowserWindow(_:)), keyEquivalent: "n")
        file.addItem(withTitle: "新增帳號…", action: #selector(BrowserWindowController.newAccount(_:)), keyEquivalent: "k")
        file.addItem(withTitle: "新增群組…", action: #selector(BrowserWindowController.newGroup(_:)), keyEquivalent: "")
        let quick = NSMenuItem(title: "快速連線", action: nil, keyEquivalent: "")
        quickConnectMenu.delegate = self
        quick.submenu = quickConnectMenu
        file.addItem(quick)
        file.addItem(.separator())
        file.addItem(withTitle: "新增資料夾…", action: #selector(BrowserWindowController.newFolder(_:)), keyEquivalent: "N")
        file.addItem(withTitle: "上傳…", action: #selector(BrowserWindowController.upload(_:)), keyEquivalent: "u")
        file.addItem(withTitle: "下載", action: #selector(BrowserWindowController.download(_:)), keyEquivalent: "d")
        file.addItem(withTitle: "快速查看", action: #selector(BrowserWindowController.quickLook(_:)), keyEquivalent: "y")
        file.addItem(withTitle: "重新命名", action: #selector(BrowserWindowController.renameSelection(_:)), keyEquivalent: "")
        file.addItem(withTitle: "複製至…", action: #selector(BrowserWindowController.copyTo(_:)), keyEquivalent: "")
        file.addItem(withTitle: "移動至…", action: #selector(BrowserWindowController.moveTo(_:)), keyEquivalent: "")
        let delete = file.addItem(withTitle: "刪除…", action: #selector(BrowserWindowController.deleteSelection(_:)), keyEquivalent: "\u{8}")
        delete.keyEquivalentModifierMask = [.command]
        file.addItem(.separator())
        file.addItem(withTitle: "中斷連線", action: #selector(BrowserWindowController.disconnect(_:)), keyEquivalent: "e")
        file.addItem(withTitle: "關閉分頁", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu(file, title: "檔案"))

        let edit = NSMenu(title: "編輯")
        edit.addItem(withTitle: "還原", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪下", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷貝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "貼上", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全選", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let copyPath = edit.addItem(withTitle: "拷貝路徑", action: #selector(BrowserWindowController.copyPath(_:)), keyEquivalent: "c")
        copyPath.keyEquivalentModifierMask = [.command, .option]
        main.addItem(submenu(edit, title: "編輯"))

        let view = NSMenu(title: "顯示方式")
        for page in ActivityPage.allCases {
            let item = view.addItem(withTitle: "顯示\(page.title)", action: #selector(BrowserWindowController.selectActivity(_:)),
                                    keyEquivalent: String(page.rawValue + 1))
            item.tag = page.rawValue
        }
        view.addItem(.separator())
        view.addItem(withTitle: "重新整理", action: #selector(BrowserWindowController.refresh(_:)), keyEquivalent: "r")
        view.addItem(withTitle: "上一層", action: #selector(BrowserWindowController.goUp(_:)), keyEquivalent: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)))
        view.addItem(.separator())
        // Same shortcut as Finder; the checkmark follows the setting (also in Settings › General).
        let hidden = view.addItem(withTitle: "顯示隱藏檔案", action: #selector(toggleHiddenFiles(_:)), keyEquivalent: ".")
        hidden.keyEquivalentModifierMask = [.command, .shift]
        view.addItem(.separator())
        let sidebar = view.addItem(withTitle: "顯示／隱藏側邊欄", action: #selector(NSSplitViewController.toggleSidebar(_:)), keyEquivalent: "s")
        sidebar.keyEquivalentModifierMask = [.command, .control]
        view.addItem(withTitle: "顯示分頁列", action: #selector(NSWindow.toggleTabBar(_:)), keyEquivalent: "")
        view.addItem(withTitle: "顯示所有分頁", action: #selector(NSWindow.toggleTabOverview(_:)), keyEquivalent: "\\")
        main.addItem(submenu(view, title: "顯示方式"))

        let window = NSMenu(title: "視窗")
        window.addItem(withTitle: "縮到最小", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "縮放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "顯示上一個分頁", action: #selector(NSWindow.selectPreviousTab(_:)), keyEquivalent: "\t")
            .keyEquivalentModifierMask = [.control, .shift]
        window.addItem(withTitle: "顯示下一個分頁", action: #selector(NSWindow.selectNextTab(_:)), keyEquivalent: "\t")
            .keyEquivalentModifierMask = [.control]
        window.addItem(withTitle: "將分頁移到新視窗", action: #selector(NSWindow.moveTabToNewWindow(_:)), keyEquivalent: "")
        window.addItem(withTitle: "合併所有視窗", action: #selector(NSWindow.mergeAllWindows(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "全部移至最前", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        main.addItem(submenu(window, title: "視窗"))
        NSApp.windowsMenu = window

        return main
    }

    private func submenu(_ menu: NSMenu, title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menu.title = title
        item.submenu = menu
        return item
    }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleHiddenFiles(_:)) {
            item.state = AppServices.shared.preferences.showHiddenFiles ? .on : .off
        }
        return true
    }
}
