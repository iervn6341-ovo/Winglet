import AppKit
import SwiftUI

/// Calls `onOutside` for a mouse-down in the same window outside this view's bounds.
/// Place it as the background of a floating panel; the event still reaches its target.
struct ClickOutsideMonitor: NSViewRepresentable {
    var isActive: Bool
    var onOutside: () -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onOutside = onOutside
        view.isActive = isActive
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.onOutside = onOutside
        view.isActive = isActive
    }

    final class ProbeView: NSView {
        var onOutside: (() -> Void)?
        private var monitor: Any?
        var isActive = false {
            didSet { isActive ? install() : remove() }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point) {
                    DispatchQueue.main.async { self.onOutside?() }
                }
                return event
            }
        }

        private func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { remove() }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}

struct DropdownOption<Value: Hashable>: Identifiable {
    var id: Value { value }
    let value: Value
    let title: String
    var symbol: String?
    var section: String?
}

/// Selection dropdown for module rows (menus M1/M2): the trigger sits on the module's glass, so the
/// panel uses the anchored corner-grow entrance rather than a glass-to-glass morph.
/// Hover is lighter than selection; keyboard focus has its own soft edge.
struct GlassDropdown<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let options: [DropdownOption<Value>]

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false
    @State private var hovered: Value?
    @State private var keyboardIndex: Int?
    @State private var triggerHover = false
    @FocusState private var panelFocused: Bool
    @FocusState private var triggerFocused: Bool

    private static var rowHeight: CGFloat { 30 }
    private static var headerHeight: CGFloat { 24 }
    private static var panelPadding: CGFloat { 6 }

    private enum Entry: Identifiable {
        case header(String)
        case option(Int)
        var id: String {
            switch self {
            case .header(let s): return "h-\(s)"
            case .option(let i): return "o-\(i)"
            }
        }
    }

    private var entries: [Entry] {
        var result: [Entry] = []
        var lastSection: String?
        for (i, option) in options.enumerated() {
            if let section = option.section, section != lastSection {
                result.append(.header(section))
                lastSection = section
            }
            result.append(.option(i))
        }
        return result
    }

    private var current: DropdownOption<Value>? { options.first { $0.value == selection } }

    var body: some View {
        trigger
            .overlay(alignment: .topTrailing) {
                if isOpen {
                    panel
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.8, anchor: .topTrailing).combined(with: .opacity),
                            removal: .opacity.animation(.easeOut(duration: 0.08))))
                }
            }
            .zIndex(isOpen ? 100 : 0)
    }

    private var trigger: some View {
        let shape = RoundedRectangle(cornerRadius: GlassTokens.innerRadius, style: .continuous)
        return Button(action: toggle) {
            HStack(spacing: 8) {
                if let symbol = current?.symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
                Text(current?.title ?? "").font(Typo.body)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(shape.fill(Color.primary.opacity(triggerHover ? 0.09 : 0.05)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focused($triggerFocused)
        .focusEffectDisabled()
        .overlay { if triggerFocused { SoftFocusEdge(shape: shape) } }
        .onHover { triggerHover = $0 }
        .opacity(isOpen ? 0 : (isEnabled ? 1 : 0.45))
        .accessibilityLabel(label)
        .accessibilityValue(current?.title ?? "")
        .accessibilityHint("開啟選單")
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                switch entry {
                case .header(let title):
                    Text(title)
                        .font(Typo.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: Self.headerHeight, alignment: .bottomLeading)
                case .option(let index):
                    row(index)
                }
            }
        }
        .padding(Self.panelPadding)
        .frame(minWidth: 240, alignment: .leading)
        .fixedSize()
        // One pointer tracking region for the whole list, independent of keyboard focus.
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = optionIndex(at: point.y).map { options[$0].value }
            case .ended: hovered = nil
            }
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
        .background(ClickOutsideMonitor(isActive: isOpen) { close(restoreFocus: false) })
        .focusable()
        .focused($panelFocused)
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { moveKeyboard(1); return .handled }
        .onKeyPress(.upArrow) { moveKeyboard(-1); return .handled }
        .onKeyPress(.return) {
            if let i = keyboardIndex { choose(options[i].value) }
            return .handled
        }
        .onKeyPress(.space) {
            if let i = keyboardIndex { choose(options[i].value) }
            return .handled
        }
        .onKeyPress(.escape) { close(restoreFocus: true); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(label)
    }

    private func row(_ index: Int) -> some View {
        let option = options[index]
        let selected = option.value == selection
        let hover = hovered == option.value && !selected
        let focused = keyboardIndex == index
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button { choose(option.value) } label: {
            HStack(spacing: 8) {
                Image(systemName: option.symbol ?? "circle").frame(width: 18).foregroundStyle(.primary)
                Text(option.title).font(Typo.body).foregroundStyle(.primary)
                Spacer(minLength: 16)
                Image(systemName: "checkmark").font(.caption.weight(.bold)).opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 10)
            .frame(height: Self.rowHeight)
            .background {
                if selected {
                    shape.fill(Color.accentColor.opacity(GlassTokens.selectedFill))
                        .overlay(shape.strokeBorder(Color.accentColor.opacity(GlassTokens.selectedStroke), lineWidth: 1))
                } else if hover {
                    shape.fill(Color.primary.opacity(GlassTokens.hoverFill))
                        .overlay(shape.strokeBorder(Color.primary.opacity(GlassTokens.hoverStroke), lineWidth: 1))
                }
            }
            .overlay { if focused { SoftFocusEdge(shape: shape) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    /// Maps a y position in the list to an option index using the fixed row heights.
    private func optionIndex(at y: CGFloat) -> Int? {
        var top = Self.panelPadding
        for entry in entries {
            switch entry {
            case .header:
                top += Self.headerHeight
            case .option(let index):
                if y >= top && y < top + Self.rowHeight { return index }
                top += Self.rowHeight
            }
        }
        return nil
    }

    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.80)
    }

    private func toggle() { isOpen ? close(restoreFocus: true) : open() }

    private func open() {
        guard isEnabled else { return }
        keyboardIndex = options.firstIndex { $0.value == selection }
        hovered = nil
        withAnimation(animation) { isOpen = true }
        DispatchQueue.main.async { panelFocused = true }
    }

    private func close(restoreFocus: Bool) {
        guard isOpen else { return }
        withAnimation(animation) { isOpen = false }
        hovered = nil
        if restoreFocus { DispatchQueue.main.async { triggerFocused = true } }
    }

    private func choose(_ value: Value) {
        selection = value
        close(restoreFocus: true)
    }

    private func moveKeyboard(_ delta: Int) {
        let count = options.count
        guard count > 0 else { return }
        let start = keyboardIndex ?? (delta > 0 ? -1 : count)
        keyboardIndex = (start + delta + count) % count
    }
}

/// Plain capsule action for use *inside* a glass module or panel (no glass on glass).
struct InnerActionStyle: ButtonStyle {
    var destructive = false
    var circle = false

    func makeBody(configuration: Configuration) -> some View {
        InnerActionBody(configuration: configuration, destructive: destructive, circle: circle)
    }
}

private struct InnerActionBody: View {
    let configuration: ButtonStyleConfiguration
    let destructive: Bool
    let circle: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hovering = false

    var body: some View {
        configuration.label
            .font(Typo.meta.weight(.medium))
            .foregroundStyle(destructive ? Color.red : Color.primary)
            .lineLimit(1)
            .padding(.horizontal, circle ? 0 : 12)
            .frame(minWidth: circle ? 26 : nil, minHeight: 26)
            .background(Capsule().fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering ? 0.10 : 0.06))))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
            .overlay { if isFocused { SoftFocusEdge(shape: Capsule()) } }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(GlassTokens.pressSpring, value: configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.42)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

extension View {
    func innerAction(destructive: Bool = false, circle: Bool = false) -> some View {
        buttonStyle(InnerActionStyle(destructive: destructive, circle: circle)).focusEffectDisabled()
    }
}
