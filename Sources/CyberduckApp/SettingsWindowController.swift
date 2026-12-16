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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "設定"
        window.tabbingMode = .disallowed
        super.init(window: window)
        let host = NSHostingController(rootView: SettingsRootView(state: state))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 600, height: 600))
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
        .padding(20)
        .frame(width: 600, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.easeOut(duration: 0.15), value: state.page)
    }
}

struct GeneralSettingsView: View {
    @ObservedObject var preferences: Preferences

    var body: some View {
        GlassGroup(spacing: 12) {
            VStack(spacing: 12) {
                GlassModuleView(title: "連線", symbol: "network") {
                    SettingsToggleRow(title: "從帳號清單連線時開啟新分頁",
                                      detail: "目前分頁沒有連線時，一律在目前分頁開啟。",
                                      isOn: $preferences.openConnectionsInNewTab)
                    Divider()
                    SettingsToggleRow(title: "顯示隱藏檔案", detail: nil, isOn: $preferences.showHiddenFiles)
                }
                GlassModuleView(title: "密碼", symbol: "key") {
                    SettingsToggleRow(title: "使用鑰匙圈儲存密碼",
                                      detail: preferences.useKeychain
                                        ? "連線時從「鑰匙圈」讀取已儲存的密碼；登入時可選擇是否加入鑰匙圈。"
                                        : "不讀取也不儲存密碼，連線時詢問，只保留到結束 App。雲端硬碟的登入權杖仍存在鑰匙圈。",
                                      isOn: $preferences.useKeychain)
                }
                GlassModuleView(title: "傳輸", symbol: "arrow.up.arrow.down") {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("下載位置").font(Typo.body)
                            Text((preferences.downloadFolder.path as NSString).abbreviatingWithTildeInPath)
                                .font(Typo.meta)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 12)
                        Button("選擇…", action: chooseFolder).innerAction()
                    }
                    Divider()
                    HStack(spacing: 12) {
                        Text("同時傳輸數量").font(Typo.body)
                        Spacer(minLength: 12)
                        Text("\(preferences.concurrentTransfers)")
                            .font(Typo.body)
                            .monospacedDigit()
                            .frame(minWidth: 20, alignment: .trailing)
                        Stepper("同時傳輸數量", value: $preferences.concurrentTransfers, in: 1...8)
                            .labelsHidden()
                            .controlSize(.regular)
                    }
                }
            }
        }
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

/// Native regular switch beside its label (switches guidance: regular size for forms).
struct SettingsToggleRow: View {
    let title: String
    let detail: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Typo.body)
                if let detail { Text(detail).font(Typo.meta).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.regular)
        }
    }
}

struct CloudSettingsView: View {
    @State private var provider: OAuthProvider = .google
    @State private var config = OAuthAppConfig()
    @State private var saved = false
    @State private var secret = ""

    private var options: [DropdownOption<OAuthProvider>] {
        OAuthProvider.allCases.map { DropdownOption(value: $0, title: $0.displayName, symbol: $0.symbolName) }
    }

    private var portText: Binding<Int> {
        Binding(get: { config.redirectPort }, set: { config.redirectPort = $0 })
    }

    var body: some View {
        GlassGroup(spacing: 12) {
            VStack(spacing: 12) {
                GlassModuleView(title: "雲端服務", symbol: "cloud") {
                    ModuleRow(label: "服務") {
                        GlassDropdown(label: "服務", selection: $provider, options: options)
                    }
                    Text("Google Drive、Dropbox 與 OneDrive 需要你在各家開發者後台註冊的應用程式用戶端 ID。設定一次後，就能在帳號清單中新增多個雲端帳號並一鍵登入。")
                        .font(Typo.meta)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .zIndex(1)
                GlassModuleView(title: "\(provider.displayName) 應用程式", symbol: "app.badge.checkmark") {
                    ModuleRow(label: "用戶端 ID") {
                        StableTextField(placeholder: "必填", text: $config.clientID, monospaced: true)
                    }
                    ModuleRow(label: "用戶端密鑰") {
                        StableTextField(placeholder: provider == .google ? "Google 必填" : "選填",
                                        text: $config.clientSecret, secure: true)
                    }
                    ModuleRow(label: "導向連接埠") {
                        StableNumberField(placeholder: "8239", value: portText)
                    }
                    ModuleRow(label: "導向 URI") {
                        HStack(spacing: 8) {
                            Text(config.redirectURI)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(config.redirectURI, forType: .string)
                            } label: { Image(systemName: "doc.on.doc").font(.caption.weight(.semibold)) }
                            .innerAction(circle: true)
                            .help("拷貝")
                            .accessibilityLabel("拷貝重新導向 URI")
                        }
                    }
                    Text(provider.setupHint)
                        .font(Typo.meta)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("開啟 \(provider.displayName) 開發者後台", destination: provider.developerConsoleURL)
                        .font(Typo.meta)
                }
                HStack(spacing: 8) {
                    if saved {
                        Label("已儲存", systemImage: "checkmark.circle.fill")
                            .font(Typo.meta)
                            .foregroundStyle(.green)
                            .transition(.opacity)
                    }
                    Spacer()
                    Button("儲存") {
                        AppServices.shared.oauthConfig.save(config, for: provider)
                        withAnimation(.easeOut(duration: 0.15)) { saved = true }
                    }
                    .nativeConfirmButton(.prominent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!(1024...65535).contains(config.redirectPort) || config.clientID.isEmpty)
                }
                .padding(.top, 4)
            }
        }
        .onAppear { load() }
        .onChange(of: provider) { _, _ in load() }
        .onChange(of: config) { _, _ in saved = false }
    }

    private func load() {
        config = AppServices.shared.oauthConfig.config(for: provider)
        DispatchQueue.main.async { saved = false }
    }
}

extension OAuthProvider {
    /// Same symbol as the matching account type in the sidebar.
    var symbolName: String {
        switch self {
        case .google: return ConnectionKind.googleDrive.symbolName
        case .dropbox: return ConnectionKind.dropbox.symbolName
        case .microsoft: return ConnectionKind.oneDrive.symbolName
        }
    }
}
