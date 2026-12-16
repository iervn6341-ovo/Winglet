import AppKit
import SwiftUI
import DuckCore

/// Settings window with a native `role = .tabs` toolbar page switcher.
@MainActor
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
    static let pagesID = NSToolbarItem.Identifier("settingsPages")
    private let titles = ["一般", "雲端服務"]
    private var group: NSToolbarItemGroup?
    private let state = SettingsState()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 520),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "設定"
        window.tabbingMode = .disallowed
        super.init(window: window)
        let host = NSHostingController(rootView: SettingsRootView(state: state))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 600, height: 520))
        window.titleVisibility = .hidden
        let toolbar = NSToolbar(identifier: "SettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [Self.pagesID]
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(page: Int) {
        state.page = page
        group?.selectedIndex = page
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func pick(_ sender: NSToolbarItemGroup) {
        state.page = sender.selectedIndex
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.pagesID, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.pagesID else { return nil }
        let group = NSToolbarItemGroup(itemIdentifier: id, titles: titles, selectionMode: .selectOne,
                                       labels: titles, target: self, action: #selector(pick(_:)))
        group.controlRepresentation = .expanded
        if #available(macOS 27.0, *) { group.role = .tabs }
        group.selectedIndex = state.page
        self.group = group
        return group
    }
}

@MainActor
final class SettingsState: ObservableObject {
    @Published var page = 0
}

struct SettingsRootView: View {
    @ObservedObject var state: SettingsState

    var body: some View {
        Group {
            if state.page == 0 { GeneralSettingsView(preferences: AppServices.shared.preferences) }
            else { CloudSettingsView() }
        }
        .frame(width: 600)
        .frame(minHeight: 440)
        .animation(.easeOut(duration: 0.15), value: state.page)
    }
}

struct GeneralSettingsView: View {
    @ObservedObject var preferences: Preferences

    var body: some View {
        Form {
            Section("連線") {
                Toggle("從帳號清單連線時開啟新分頁", isOn: $preferences.openConnectionsInNewTab)
                Text("目前分頁沒有連線時，一律在目前分頁開啟。")
                    .font(.callout).foregroundStyle(.secondary)
                Toggle("顯示隱藏檔案", isOn: $preferences.showHiddenFiles)
            }
            Section("傳輸") {
                LabeledContent("下載位置") {
                    HStack {
                        Text((preferences.downloadFolder.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                        Button("選擇…", action: chooseFolder)
                    }
                }
                Stepper("同時傳輸數量：\(preferences.concurrentTransfers)",
                        value: $preferences.concurrentTransfers, in: 1...8)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = preferences.downloadFolder
        if panel.runModal() == .OK, let url = panel.url { preferences.downloadFolder = url }
    }
}

struct CloudSettingsView: View {
    @State private var provider: OAuthProvider = .google
    @State private var config = OAuthAppConfig()
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                Picker("服務", selection: $provider) {
                    ForEach(OAuthProvider.allCases) { Text($0.displayName).tag($0) }
                }
                Text("Google Drive、Dropbox 與 OneDrive 需要你在各家開發者後台註冊的應用程式用戶端 ID。設定一次後，就能在帳號清單中新增多個雲端帳號並一鍵登入。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("\(provider.displayName) 應用程式") {
                TextField("用戶端 ID", text: $config.clientID)
                SecureField("用戶端密鑰", text: $config.clientSecret, prompt: Text(provider == .google ? "Google 必填" : "選填"))
                TextField("重新導向連接埠", value: $config.redirectPort, format: .number.grouping(.never))
                LabeledContent("重新導向 URI") {
                    HStack {
                        Text(config.redirectURI).textSelection(.enabled).font(.system(.body, design: .monospaced))
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(config.redirectURI, forType: .string)
                        } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless)
                        .help("拷貝")
                        .accessibilityLabel("拷貝重新導向 URI")
                    }
                }
                Text(provider.setupHint).font(.callout).foregroundStyle(.secondary)
                Link("開啟 \(provider.displayName) 開發者後台", destination: provider.developerConsoleURL)
            }
            HStack {
                if saved { Label("已儲存", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                Spacer()
                Button("儲存") {
                    AppServices.shared.oauthConfig.save(config, for: provider)
                    saved = true
                }
                .glassCapsuleButton(prominent: true)
                .controlSize(.large)
                .disabled(!(1024...65535).contains(config.redirectPort))
            }
        }
        .formStyle(.grouped)
        .onAppear { load() }
        .onChange(of: provider) { _, _ in load() }
        .onChange(of: config) { _, _ in saved = false }
    }

    private func load() {
        config = AppServices.shared.oauthConfig.config(for: provider)
        DispatchQueue.main.async { saved = false }
    }
}
