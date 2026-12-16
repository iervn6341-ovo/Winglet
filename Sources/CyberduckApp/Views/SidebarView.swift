import SwiftUI
import DuckCore

/// Commands the SwiftUI views send to their window controller (weakly held to avoid cycles).
@MainActor
protocol BrowserCommands: AnyObject {
    func connect(_ account: Account, newTab: Bool)
    func editAccount(_ account: Account?)
    func deleteAccount(_ account: Account)
    func newFolder()
    func rename(_ item: RemoteItem)
    func delete(_ items: [RemoteItem])
    func chooseUpload()
    func revealDownloads()
    func openSettings(page: Int)
}

@MainActor
final class CommandsProxy {
    weak var target: BrowserCommands?
}

struct SidebarView: View {
    @ObservedObject var accounts: AccountsModel
    @ObservedObject var model: BrowserModel
    let commands: CommandsProxy
    @State private var selection: UUID?

    private var selectedAccount: Account? { selection.flatMap(accounts.account) }

    var body: some View {
        VStack(spacing: 0) {
            if accounts.accounts.isEmpty {
                emptyState
            } else {
                List(selection: $selection) {
                    Section("帳號") {
                        ForEach(accounts.sorted) { account in
                            AccountRow(account: account,
                                       isActive: model.account?.id == account.id && model.state != .idle)
                                .tag(account.id)
                        }
                    }
                }
                .listStyle(.sidebar)
                .contextMenu(forSelectionType: UUID.self) { ids in
                    if let id = ids.first, let account = accounts.account(id) {
                        Button("在此分頁連線") { commands.target?.connect(account, newTab: false) }
                        Button("在新分頁連線") { commands.target?.connect(account, newTab: true) }
                        Divider()
                        Button("編輯…") { commands.target?.editAccount(account) }
                        Button("刪除…", role: .destructive) { commands.target?.deleteAccount(account) }
                    } else {
                        Button("新增帳號…") { commands.target?.editAccount(nil) }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let account = accounts.account(id) {
                        commands.target?.connect(account, newTab: AppServices.shared.preferences.openConnectionsInNewTab)
                    }
                }
            }
            actionStrip
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("還沒有帳號").font(.headline)
            Text("新增 SFTP、FTP 伺服器或雲端硬碟帳號，之後即可一鍵登入。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button("新增帳號…") { commands.target?.editAccount(nil) }
                .glassCapsuleButton(prominent: true)
                .controlSize(.large)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    /// Independent actions in one glass strip (action toolbar semantics: no persistent selection).
    private var actionStrip: some View {
        GlassGroup(spacing: 6) {
            HStack(spacing: 6) {
                Button { commands.target?.editAccount(nil) } label: {
                    Image(systemName: "plus").frame(width: 16, height: 16)
                }
                .glassIconButton()
                .help("新增帳號")
                .accessibilityLabel("新增帳號")

                Button { if let a = selectedAccount { commands.target?.editAccount(a) } } label: {
                    Image(systemName: "pencil").frame(width: 16, height: 16)
                }
                .glassIconButton()
                .disabled(selectedAccount == nil)
                .help("編輯帳號")
                .accessibilityLabel("編輯帳號")

                Button { if let a = selectedAccount { commands.target?.deleteAccount(a) } } label: {
                    Image(systemName: "trash").frame(width: 16, height: 16)
                }
                .glassIconButton()
                .disabled(selectedAccount == nil)
                .help("刪除帳號")
                .accessibilityLabel("刪除帳號")

                Spacer()

                Button {
                    if let a = selectedAccount {
                        commands.target?.connect(a, newTab: AppServices.shared.preferences.openConnectionsInNewTab)
                    }
                } label: {
                    Label("連線", systemImage: "bolt.horizontal.fill")
                }
                .glassCapsuleButton(prominent: true)
                .controlSize(.large)
                .disabled(selectedAccount == nil)
                .keyboardShortcut(.return, modifiers: [.command])
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }
}

struct AccountRow: View {
    let account: Account
    let isActive: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: account.kind.symbolName)
                .font(.system(size: 15))
                .frame(width: 22)
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(account.displayName).lineLimit(1)
                Text(account.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isActive {
                Circle().fill(.green).frame(width: 7, height: 7)
                    .accessibilityLabel("此分頁已連線")
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}
