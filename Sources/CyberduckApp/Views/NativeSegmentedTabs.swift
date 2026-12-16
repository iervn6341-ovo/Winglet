import AppKit
import SwiftUI

/// Segmented selection among a few peers, per the skill's tabs recipe:
/// native `NSSegmentedControl`, `role = .tabs` (macOS 27), `controlSize = .extraLarge`,
/// equal segments, plus the hover pill AppKit only draws inside toolbars and a neutral
/// keyboard focus cue in place of the blue ring.
struct NativeSegmentedTabs: NSViewRepresentable {
    let labels: [String]
    @Binding var selection: Int
    var accessibilityLabel: String

    func makeNSView(context: Context) -> SegmentedTabsContainer {
        let view = SegmentedTabsContainer(labels: labels)
        view.onChange = { index in selection = index }
        view.control.setAccessibilityLabel(accessibilityLabel)
        view.control.selectedSegment = selection
        return view
    }

    func updateNSView(_ view: SegmentedTabsContainer, context: Context) {
        view.onChange = { index in selection = index }
        if view.control.selectedSegment != selection { view.control.selectedSegment = selection }
        view.updatePillAfterSelection()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SegmentedTabsContainer, context: Context) -> CGSize? {
        nsView.control.fittingSize
    }
}

final class FocusAwareSegmentedControl: NSSegmentedControl {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }
}

final class SegmentedTabsContainer: NSView {
    let control: FocusAwareSegmentedControl
    private let pill = NSView()
    private let focusCue = NSView()
    private var monitor: Any?
    private var previousAcceptsMouseMoved: Bool?
    private var hoveredSegment: Int?
    var onChange: ((Int) -> Void)?

    init(labels: [String]) {
        control = FocusAwareSegmentedControl(labels: labels, trackingMode: .selectOne, target: nil, action: nil)
        super.init(frame: .zero)
        wantsLayer = true
        control.controlSize = .extraLarge
        if #available(macOS 27.0, *) { control.role = .tabs }
        control.segmentDistribution = .fillEqually
        control.target = self
        control.action = #selector(picked(_:))
        // The neutral cue below replaces the AppKit ring on this control only.
        control.focusRingType = .none
        control.sizeToFit()

        pill.wantsLayer = true
        pill.layer?.cornerCurve = .continuous
        pill.alphaValue = 0
        focusCue.wantsLayer = true
        focusCue.layer?.borderWidth = 1.5
        focusCue.layer?.cornerCurve = .continuous
        focusCue.isHidden = true

        // The pill sits behind the translucent track and shows through it.
        addSubview(pill)
        addSubview(control)
        addSubview(focusCue)
        control.onFocusChange = { [weak self] focused in self?.focusCue.isHidden = !focused }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { control.fittingSize }

    override func layout() {
        super.layout()
        control.frame = bounds
        focusCue.frame = bounds.insetBy(dx: -2, dy: -2)
        focusCue.layer?.cornerRadius = focusCue.frame.height / 2
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        pill.layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.11)
                                            : NSColor.black.withAlphaComponent(0.06)).cgColor
        focusCue.layer?.borderColor = (dark ? NSColor.white.withAlphaComponent(0.55)
                                            : NSColor.black.withAlphaComponent(0.35)).cgColor
    }

    @objc private func picked(_ sender: NSSegmentedControl) {
        onChange?(sender.selectedSegment)
        updatePillAfterSelection()
    }

    func updatePillAfterSelection() {
        if hoveredSegment == control.selectedSegment { showPill(for: nil) }
    }

    // MARK: Hover pill (outside a toolbar AppKit draws none)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard let window else { return }
        previousAcceptsMouseMoved = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseDown]) { [weak self] event in
            self?.track(event)
            return event
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            if let previous = previousAcceptsMouseMoved { window?.acceptsMouseMovedEvents = previous }
        }
    }

    private func track(_ event: NSEvent) {
        guard event.window === window else { return }
        if event.type != .mouseMoved {
            showPill(for: nil)
            return
        }
        let point = control.convert(event.locationInWindow, from: nil)
        guard control.bounds.contains(point), control.segmentCount > 0, control.isEnabled else {
            showPill(for: nil)
            return
        }
        let width = control.bounds.width / CGFloat(control.segmentCount)
        let index = min(control.segmentCount - 1, max(0, Int(point.x / width)))
        showPill(for: index == control.selectedSegment ? nil : index)
    }

    private func segmentFrame(_ index: Int) -> NSRect {
        let width = control.bounds.width / CGFloat(control.segmentCount)
        let rect = NSRect(x: CGFloat(index) * width, y: 0, width: width, height: control.bounds.height)
        return convert(rect.insetBy(dx: 3, dy: 3), from: control)
    }

    private func showPill(for index: Int?) {
        guard index != hoveredSegment else { return }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let wasHidden = hoveredSegment == nil
        hoveredSegment = index
        if let index {
            let frame = segmentFrame(index)
            pill.layer?.cornerRadius = frame.height / 2
            if wasHidden || reduceMotion {
                pill.frame = frame
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = reduceMotion ? 0 : 0.12
                pill.animator().frame = frame
                pill.animator().alphaValue = 1
            }
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = reduceMotion ? 0 : 0.15
                pill.animator().alphaValue = 0
            }
        }
    }
}
