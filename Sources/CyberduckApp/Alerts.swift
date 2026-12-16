import AppKit
import DuckCore

/// Native sheets for confirmations and short text input.
@MainActor
enum Alerts {
    private static func run(_ alert: NSAlert, window: NSWindow?) async -> NSApplication.ModalResponse {
        if let window, window.isVisible {
            return await withCheckedContinuation { cont in
                alert.beginSheetModal(for: window) { cont.resume(returning: $0) }
            }
        }
        return alert.runModal()
    }

    static func confirmHostKey(window: NSWindow?, host: String, port: Int, fingerprint: String, previous: String?) async -> Bool {
        let alert = NSAlert()
        if let previous {
            alert.alertStyle = .critical
            alert.messageText = "\(host) 的主機金鑰已變更"
            alert.informativeText = "這可能代表有人正在攔截連線，也可能是伺服器重新安裝過。\n\n先前：\(previous)\n現在：\(fingerprint)\n\n除非你確認變更是正常的，否則請不要連線。"
            alert.addButton(withTitle: "取消")
            let accept = alert.addButton(withTitle: "信任新金鑰並連線")
            accept.hasDestructiveAction = true
            return await run(alert, window: window) == .alertSecondButtonReturn
        }
        alert.messageText = "第一次連線到 \(host):\(port)"
        alert.informativeText = "無法確認這部主機的身分。主機金鑰指紋：\n\(fingerprint)\n\n請與伺服器管理者核對指紋後再信任。"
        alert.addButton(withTitle: "信任並連線")
        alert.addButton(withTitle: "取消")
        return await run(alert, window: window) == .alertFirstButtonReturn
    }

    static func confirmDelete(window: NSWindow?, names: [String], permanent: Bool) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = names.count == 1 ? "要刪除「\(names[0])」嗎？" : "要刪除 \(names.count) 個項目嗎？"
        alert.informativeText = permanent
            ? "資料夾會連同其中的所有內容一起刪除。這個動作無法復原。"
            : "項目會移到雲端服務的垃圾桶，之後仍可在網頁版還原。"
        let delete = alert.addButton(withTitle: "刪除")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "取消")
        return await run(alert, window: window) == .alertFirstButtonReturn
    }

    static func confirm(window: NSWindow?, title: String, message: String, action: String, destructive: Bool = false) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let button = alert.addButton(withTitle: action)
        button.hasDestructiveAction = destructive
        alert.addButton(withTitle: "取消")
        return await run(alert, window: window) == .alertFirstButtonReturn
    }

    /// Cyberduck's login prompt: the password (or key passphrase) plus "加入鑰匙圈".
    /// Returns nil when cancelled.
    static func login(window: NSWindow?, account: Account, retry: String?, keychainEnabled: Bool) async -> (secret: String, save: Bool)? {
        let alert = NSAlert()
        let label = account.secretLabel
        let who = account.username.isEmpty ? account.host : "\(account.username)@\(account.host)"
        alert.messageText = retry == nil ? "登入 \(account.displayName)" : "無法登入 \(account.displayName)"
        var info = "請輸入 \(who) 的\(label)。"
        if let retry { info = "\(retry)\n\n" + info }
        if !keychainEnabled { info += "\n\n鑰匙圈已在「設定 › 一般」停用，\(label)只會保留到結束 App。" }
        alert.informativeText = info
        alert.addButton(withTitle: "登入")
        alert.addButton(withTitle: "取消")
        let field = NSSecureTextField(string: "")
        field.placeholderString = label
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if keychainEnabled {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "加入鑰匙圈"
            alert.suppressionButton?.state = account.savePassword ? .on : .off
        }
        let response = await run(alert, window: window)
        guard response == .alertFirstButtonReturn else { return nil }
        let save = keychainEnabled && alert.suppressionButton?.state == .on
        return (field.stringValue, save)
    }

    static func prompt(window: NSWindow?, title: String, message: String, initial: String, action: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: "取消")
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let response = await run(alert, window: window)
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        return response == .alertFirstButtonReturn && !text.isEmpty ? text : nil
    }
}
