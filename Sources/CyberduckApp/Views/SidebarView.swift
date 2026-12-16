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
    @State private var hovered: UUID?
    @FocusState private var listFocused: Bool
    @Namespace private var selectionNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedAccount: Account? { selection.flatMap(accounts.account) }

    var body: some View {
        VStack(spacing: 0) {
            if accounts.accounts.isEmpty {
                emptyState
            } else {
                accountList
            }
            actionStrip
        }
    }

    // MARK: Account list (D1: moving glass selection capsule, hover lighter than selection)

    private var accountList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("帳號")
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                    .accessibilityAddTraits(.isHeader)
                // No GlassEffectContainer here: it would composite the selection glass above the labels.
                VStack(spacing: 2) {
                    ForEach(accounts.sorted) { account in row(account) }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .scrollContentBackground(.hidden)
        .contentShape(Rectangle())
        .onTapGesture { select(nil) }
        .contextMenu { Button("新增帳號…") { commands.target?.editAccount(nil) } }
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { moveSelection(1); return .handled }
        .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
        .onKeyPress(.return) {
            if let a = selectedAccount { connect(a) }
            return .handled
        }
        .onKeyPress(.delete) {
            if let a = selectedAccount { commands.target?.deleteAccount(a) }
            return .handled
        }
        .onChange(of: accounts.accounts) { _, list in
            if let id = selection, !list.contains(where: { $0.id == id }) { selection = nil }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("帳號清單")
    }

    private func row(_ account: Account) -> some View {
        let selected = selection == account.id
        let hover = hovered == account.id && !selected
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        // A plain Button so pointer clicks, keyboard and accessibility presses all select;
        // the second click of a double click connects.
        return Button {
            listFocused = true
            if NSApp.currentEvent?.type == .leftMouseUp, (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
                connect(account)
            } else {
                select(account.id)
            }
        } label: {
            AccountRow(account: account, isActive: model.account?.id == account.id && model.state != .idle)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if selected {
                    shape
                        .fill(Color.clear)
                        .glassEffect(.regular.tint(Color.accentColor.opacity(listFocused ? 0.30 : 0.16)), in: shape)
                        .overlay(shape.strokeBorder(Color.accentColor.opacity(GlassTokens.selectedStroke), lineWidth: 1))
                        .matchedGeometryEffect(id: "selection", in: selectionNS)
                } else if hover {
                    shape
                        .fill(Color.primary.opacity(GlassTokens.hoverFill))
                        .overlay(shape.strokeBorder(Color.primary.opacity(GlassTokens.hoverStroke), lineWidth: 1))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
            .onHover { inside in
                if inside { hovered = account.id } else if hovered == account.id { hovered = nil }
            }
            .contextMenu {
                Button("在此分頁連線") { commands.target?.connect(account, newTab: false) }
                Button("在新分頁連線") { commands.target?.connect(account, newTab: true) }
                Divider()
                Button("編輯…") { commands.target?.editAccount(account) }
                Button("刪除…", role: .destructive) { commands.target?.deleteAccount(account) }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint("按兩下即可連線")
            .accessibilityAction(named: "連線") { connect(account) }
    }

    private func select(_ id: UUID?) {
        withAnimation(reduceMotion ? nil : GlassTokens.moveSpring) { selection = id }
    }

    private func moveSelection(_ delta: Int) {
        let list = accounts.sorted
        guard !list.isEmpty else { return }
        let current = selection.flatMap { id in list.firstIndex { $0.id == id } }
        let next = current.map { min(max($0 + delta, 0), list.count - 1) } ?? (delta > 0 ? 0 : list.count - 1)
        select(list[next].id)
    }

    private func connect(_ account: Account) {
        select(account.id)
        commands.target?.connect(account, newTab: AppServices.shared.preferences.openConnectionsInNewTab)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text("還沒有帳號").font(Typo.section)
            Text("新增 SFTP、FTP 伺服器或雲端硬碟帳號，之後即可一鍵登入。")
                .font(Typo.meta)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button("新增帳號…") { commands.target?.editAccount(nil) }
                .glassCapsuleButton(prominent: true, size: .large)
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
                    if let a = selectedAccount { connect(a) }
                } label: {
                    Label("連線", systemImage: "bolt.horizontal.fill")
                }
                .glassCapsuleButton(prominent: true)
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
                Text(account.displayName).font(Typo.body).lineLimit(1)
                Text(account.subtitle)
                    .font(Typo.caption)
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
