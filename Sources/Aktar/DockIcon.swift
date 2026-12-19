import AppKit

/// When Aktar shows a Dock icon (GitHub getaktar/mac#3).
///
/// Aktar is an accessory app (`LSUIElement`). While one of its real windows
/// (Library, Settings, an editor) is open it becomes a regular app, so the
/// window shows in the Dock and in Command-Tab; when the last one closes it
/// goes back to the menu bar only. "Show Dock icon" off keeps it menu bar
/// only at all times.
@MainActor
enum DockIcon {
    static let defaultsKey = "showDockIcon"

    /// On unless the user turned it off.
    static var isAllowed: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// A window the Dock icon is shown for: a titled, normal-level window
    /// that can be main. Panels never count: the menu bar panel, the quick
    /// access card, pins, capture overlays, recording controls and the open
    /// and save panels are all `NSPanel`s, and so are the status item's own
    /// windows. Counting them showed the icon after a click on the menu bar
    /// icon and kept it there, since most of them are hidden, not closed.
    static func isAppWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        guard window.styleMask.contains(.titled),
              window.level == .normal,
              window.canBecomeMain else { return false }
        return !String(describing: type(of: window)).hasPrefix("NSStatusBar")
    }

    /// Sets the activation policy from the windows on screen, leaving out
    /// `closing` (a window that is about to close but still visible).
    static func update(excluding closing: NSWindow? = nil) {
        let hasAppWindow = isAllowed && NSApp.windows.contains { window in
            window !== closing && window.isVisible && isAppWindow(window)
        }
        let policy: NSApplication.ActivationPolicy = hasAppWindow ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        // Turning the icon off with Settings open: keep that window in front
        // instead of letting it drop behind the app underneath.
        if policy == .accessory, NSApp.windows.contains(where: { $0.isVisible && isAppWindow($0) }) {
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
