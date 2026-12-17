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
    func copyPaths(_ items: [RemoteItem])
    func copyItems(_ items: [RemoteItem])
    func pasteItems()
    func chooseDestination(for items: [RemoteItem], move: Bool)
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
    /// The account or group being dragged to a new place in the list.
    @State private var dragging: SidebarDrag?
    @State private var dropGroup: String?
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
                Text("連線清單")
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onDrop(of: [.text], delegate: dropDelegate(.groupStart("")))
                    .accessibilityAddTraits(.isHeader)
                // No GlassEffectContainer here: it would composite the selection glass above the labels.
                VStack(spacing: 2) {
                    ForEach(accounts.accounts(inGroup: "")) { account in row(account) }
                    ForEach(accounts.groups, id: \.self) { group in groupSection(group) }
                    // Below the last row: drops here go to the end of the ungrouped list.
                    Color.clear
                        .frame(height: 28)
                        .contentShape(Rectangle())
                        .onDrop(of: [.text], delegate: dropDelegate(.groupEnd("")))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .scrollContentBackground(.hidden)
        .contentShape(Rectangle())
        .onTapGesture { select(nil) }
        .contextMenu {
            Button("新增帳號…") { commands.target?.editAccount(nil) }
            Button("新增群組…") { Task { await newGroup(moving: nil) } }
        }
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
        .accessibilityLabel("連線清單")
    }

    // MARK: Groups

    @ViewBuilder
    private func groupSection(_ group: String) -> some View {
        let collapsed = accounts.isCollapsed(group)
        let members = accounts.accounts(inGroup: group)
        GroupHeader(name: group, count: members.count, collapsed: collapsed,
                    isDropTarget: dropGroup == group) {
            withAnimation(reduceMotion ? nil : GlassTokens.moveSpring) { accounts.setCollapsed(group, !collapsed) }
        }
        .padding(.top, 8)
        .onDrag {
            dragging = .group(group)
            return NSItemProvider(object: "winglet-group:\(group)" as NSString)
        }
        .onDrop(of: [.text], delegate: dropDelegate(.groupStart(group), header: group))
        .contextMenu {
            Button("重新命名群組…") { Task { await renameGroup(group) } }
            Button(collapsed ? "展開" : "收合") { accounts.setCollapsed(group, !collapsed) }
            Divider()
            Button("刪除群組", role: .destructive) { accounts.removeGroup(group) }
        }
        if !collapsed {
            ForEach(members) { account in row(account) }
            if members.isEmpty {
                Text("將連線拖曳到這裡")
                    .font(Typo.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onDrop(of: [.text], delegate: dropDelegate(.groupEnd(group)))
            }
        }
    }

    private func dropDelegate(_ target: SidebarOrdering.Target, header: String? = nil) -> SidebarDropDelegate {
        SidebarDropDelegate(target: target, header: header, accounts: accounts, dragging: $dragging,
                            dropGroup: $dropGroup, animation: reduceMotion ? nil : GlassTokens.moveSpring)
    }

    private func newGroup(moving account: Account?) async {
        guard let name = await Alerts.prompt(window: NSApp.keyWindow, title: "新增群組", message: "輸入群組名稱：",
                                             initial: SidebarOrdering.uniqueName("新群組", in: accounts.groups),
                                             action: "建立") else { return }
        let created = accounts.addGroup(named: name)
        if let account { accounts.move(account.id, to: .groupEnd(created)) }
    }

    private func renameGroup(_ group: String) async {
        guard let name = await Alerts.prompt(window: NSApp.keyWindow, title: "重新命名群組", message: "「\(group)」的新名稱：",
                                             initial: group, action: "重新命名") else { return }
        accounts.renameGroup(group, to: name)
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
        .opacity(dragging == .account(account.id) ? 0.45 : 1)
        .onDrag {
            dragging = .account(account.id)
            return NSItemProvider(object: account.id.uuidString as NSString)
        }
        .onDrop(of: [.text], delegate: dropDelegate(.account(account.id)))
            .onHover { inside in
                if inside { hovered = account.id } else if hovered == account.id { hovered = nil }
            }
            .contextMenu {
                Button("在此分頁連線") { commands.target?.connect(account, newTab: false) }
                Button("在新分頁連線") { commands.target?.connect(account, newTab: true) }
                Divider()
                Menu("移到群組") {
                    Button("不分群組") { accounts.move(account.id, to: .groupEnd("")) }
                        .disabled(account.group.isEmpty || !accounts.groups.contains(account.group))
                    if !accounts.groups.isEmpty { Divider() }
                    ForEach(accounts.groups, id: \.self) { group in
                        Button(group) { accounts.move(account.id, to: .groupEnd(group)) }
                            .disabled(account.group == group)
                    }
                    Divider()
                    Button("新增群組…") { Task { await newGroup(moving: account) } }
                }
                Button("上移") { withAnimation(GlassTokens.moveSpring) { accounts.nudge(account.id, by: -1) } }
                Button("下移") { withAnimation(GlassTokens.moveSpring) { accounts.nudge(account.id, by: 1) } }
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
        let list = accounts.visible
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

/// What is being dragged within the connection list.
enum SidebarDrag: Equatable {
    case account(UUID)
    case group(String)
}

/// Rows move as the pointer passes over them, so the list shows the new order before the drop.
struct SidebarDropDelegate: DropDelegate {
    let target: SidebarOrdering.Target
    /// Set on a group header: groups dragged onto it are placed before that group.
    let header: String?
    let accounts: AccountsModel
    @Binding var dragging: SidebarDrag?
    @Binding var dropGroup: String?
    let animation: Animation?

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    func dropEntered(info: DropInfo) {
        switch dragging {
        case .account(let id)?:
            if let header { dropGroup = header }
            if case .account(let other) = target, other == id { return }
            withAnimation(animation) { accounts.move(id, to: target) }
        case .group(let name)?:
            guard let header, header != name else { return }
            withAnimation(animation) { accounts.moveGroup(name, before: header) }
        case nil:
            break
        }
    }

    func dropExited(info: DropInfo) {
        if header != nil, dropGroup == header { dropGroup = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        dropGroup = nil
        return true
    }
}

/// A group's title row: disclosure chevron, name and how many connections it holds.
struct GroupHeader: View {
    let name: String
    let count: Int
    let collapsed: Bool
    let isDropTarget: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text(name)
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(hovering ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(Typo.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                if isDropTarget {
                    shape.fill(Color.accentColor.opacity(0.16))
                        .overlay(shape.strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1))
                } else if hovering {
                    shape.fill(Color.primary.opacity(GlassTokens.hoverFill))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .accessibilityLabel("群組 \(name)，\(count) 個連線")
        .accessibilityValue(collapsed ? "已收合" : "已展開")
        .accessibilityHint("按下可\(collapsed ? "展開" : "收合")")
    }
}
