import SwiftUI
import AppKit

// Design system following the project's macos-ui-design skill:
// - Buttons: B3/B4 translucent capsules and circular icon actions on public Liquid Glass.
//   Custom geometry on native glass (a custom adaptation, not a system control) so that every action
//   button has the accepted soft focus edge instead of the blue halo, a lighter hover than selection,
//   and visible press feedback. The unsaved-changes row keeps the native `.glass` styles.
// - Modules: Control Center style tiles instead of grouped forms; editable text keeps a stable surface.
// - Focus: custom glass controls suppress the system halo locally and draw a soft focus edge.

// MARK: Typography roles

enum Typo {
    /// Page / empty-state title.
    static let pageTitle = Font.title2.weight(.semibold)
    /// Module and section heading.
    static let section = Font.headline
    /// Labels, values and control text.
    static let body = Font.body
    /// Supporting explanations.
    static let meta = Font.callout
    /// Small metadata (subtitles, sidebar section labels).
    static let caption = Font.caption
}

// MARK: Shared state tokens

enum GlassTokens {
    static let moduleRadius: CGFloat = 22
    static let moduleInset: CGFloat = 16
    /// Inner radius concentric with the module: outer radius − inset.
    static let innerRadius: CGFloat = moduleRadius - moduleInset + 4
    static let hoverFill = 0.06
    static let hoverStroke = 0.10
    static let selectedFill = 0.16
    static let selectedStroke = 0.28
    static let pressSpring = Animation.spring(response: 0.28, dampingFraction: 0.72)
    static let moveSpring = Animation.spring(response: 0.34, dampingFraction: 0.82)
}

/// Soft focus edge used by every custom glass control instead of the system blue halo.
struct SoftFocusEdge<S: InsettableShape>: View {
    let shape: S
    var body: some View {
        shape
            .strokeBorder(Color.white.opacity(0.55), lineWidth: 1.5)
            .shadow(color: Color.accentColor.opacity(0.35), radius: 5)
            .allowsHitTesting(false)
    }
}

// MARK: Glass action buttons (B3/B4)

enum GlassTone { case neutral, prominent, destructive }
enum GlassButtonShape { case capsule, circle }
enum GlassButtonSize { case small, regular, large }

struct GlassActionStyle: ButtonStyle {
    var tone: GlassTone = .neutral
    var shape: GlassButtonShape = .capsule
    var size: GlassButtonSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        GlassActionBody(configuration: configuration, tone: tone, shape: shape, size: size)
    }
}

private struct GlassActionBody: View {
    let configuration: ButtonStyleConfiguration
    let tone: GlassTone
    let shape: GlassButtonShape
    let size: GlassButtonSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var height: CGFloat {
        switch size {
        case .small: return 26
        case .regular: return 30
        case .large: return 36
        }
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return .primary
        case .prominent: return .white
        case .destructive: return .red
        }
    }

    private var glass: Glass {
        let base: Glass = tone == .prominent ? .regular.tint(Color.accentColor.opacity(0.78)) : .regular
        return base.interactive()
    }

    var body: some View {
        let label = configuration.label
            .font(size == .small ? Typo.meta.weight(.medium) : Typo.body.weight(.medium))
            .foregroundStyle(foreground)
            .lineLimit(1)

        Group {
            switch shape {
            case .capsule:
                label
                    // Labels set the width (buttons guidance); never truncate to "…".
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, size == .large ? 18 : 14)
                    .frame(minHeight: height)
                    .background(Capsule().fill(Color.primary.opacity(hovering ? GlassTokens.hoverFill : 0)))
                    .contentShape(Capsule())
                    .glassEffect(glass, in: Capsule())
                    .overlay { if isFocused { SoftFocusEdge(shape: Capsule()) } }
            case .circle:
                label
                    .frame(width: height, height: height)
                    .background(Circle().fill(Color.primary.opacity(hovering ? GlassTokens.hoverFill : 0)))
                    .contentShape(Circle())
                    .glassEffect(glass, in: Circle())
                    .overlay { if isFocused { SoftFocusEdge(shape: Circle()) } }
            }
        }
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
        .animation(reduceMotion ? .easeOut(duration: 0.1) : GlassTokens.pressSpring, value: configuration.isPressed)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .opacity(isEnabled ? 1 : 0.42)
        .onHover { hovering = $0 && isEnabled }
    }
}

extension View {
    /// Custom glass action (capsule text button or circular icon button).
    func glassAction(_ tone: GlassTone = .neutral, shape: GlassButtonShape = .capsule,
                     size: GlassButtonSize = .regular) -> some View {
        buttonStyle(GlassActionStyle(tone: tone, shape: shape, size: size))
            .focusEffectDisabled()
    }

    func glassIconButton(size: GlassButtonSize = .regular) -> some View {
        glassAction(.neutral, shape: .circle, size: size)
    }

    func glassCapsuleButton(prominent: Bool = false, size: GlassButtonSize = .regular) -> some View {
        glassAction(prominent ? .prominent : .neutral, shape: .capsule, size: size)
    }

    /// The accepted confirmation row (Cancel / Don't Save / Save) uses the native glass styles,
    /// with an explicit capsule shape and `.large` scoped to the row.
    @ViewBuilder
    func nativeConfirmButton(_ tone: GlassTone) -> some View {
        switch tone {
        case .prominent:
            self.buttonStyle(.glassProminent).buttonBorderShape(.capsule).tint(.blue).controlSize(.large)
        case .destructive:
            self.buttonStyle(.glass).buttonBorderShape(.capsule).foregroundStyle(.red).controlSize(.large)
        case .neutral:
            self.buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    /// A floating glass module (Control Center style).
    func glassModule(cornerRadius: CGFloat = GlassTokens.moduleRadius) -> some View {
        glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    func glassCapsuleBackground() -> some View {
        glassEffect(.regular, in: Capsule())
    }
}

/// Groups glass pieces so neighbours blend as one material.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        GlassEffectContainer(spacing: spacing) { content }
    }
}

// MARK: Modules and rows

/// Control Center style tile with an optional heading.
struct GlassModuleView<Content: View>: View {
    var title: String?
    var symbol: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                if let symbol {
                    Label(title, systemImage: symbol).font(Typo.section)
                } else {
                    Text(title).font(Typo.section)
                }
            }
            content
        }
        .padding(GlassTokens.moduleInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassModule()
    }
}

/// A labelled row inside a module: label leading, control trailing.
struct ModuleRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(Typo.body)
                .frame(width: 96, alignment: .leading)
            control.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(minHeight: 32)
    }
}

/// Editable text on a stable surface with a soft focus edge (custom input shell, native caret).
struct StableTextField: View {
    let placeholder: String
    @Binding var text: String
    var secure = false
    var monospaced = false
    @FocusState private var focused: Bool

    var body: some View {
        // I1: compact capsule capture surface.
        let shape = Capsule()
        Group {
            if secure {
                SecureField("", text: $text, prompt: Text(placeholder))
            } else {
                TextField("", text: $text, prompt: Text(placeholder))
            }
        }
        .textFieldStyle(.plain)
        .font(monospaced ? .system(.body, design: .monospaced) : Typo.body)
        .focused($focused)
        .focusEffectDisabled()
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(shape.fill(Color(nsColor: .textBackgroundColor).opacity(0.55)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.10), lineWidth: 1))
        .overlay { if focused { SoftFocusEdge(shape: shape) } }
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}

/// Integer field sharing the stable input surface.
struct StableNumberField: View {
    let placeholder: String
    @Binding var value: Int
    @State private var text = ""

    var body: some View {
        StableTextField(placeholder: placeholder, text: $text)
            .frame(width: 110)
            .onAppear { text = String(value) }
            .onChange(of: text) { _, new in
                let digits = new.filter(\.isNumber)
                if digits != new { text = digits }
                if let v = Int(digits) { value = v }
            }
            .onChange(of: value) { _, new in if Int(text) != new { text = String(new) } }
    }
}
