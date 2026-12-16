import AppKit

// Tooltips appear after 0.35 s instead of AppKit's default (about 1 s). Registered before
// NSApplication starts so the tooltip manager picks it up; a value set with `defaults write` still wins.
UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 350])

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) {
        app.run()
    }
}
