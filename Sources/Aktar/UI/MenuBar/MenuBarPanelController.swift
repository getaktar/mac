import AppKit
import SwiftData
import SwiftUI

extension Notification.Name {
    static let aktarClosePanel = Notification.Name("aktarClosePanel")
    /// Posted after an upload finishes; `object` is the destination's UUID.
    static let aktarUploadSucceeded = Notification.Name("aktarUploadSucceeded")
}

/// Owns the status bar icon and the popover panel. Replaces SwiftUI's
/// `MenuBarExtra`, which cannot be configured to survive a drag-and-drop
/// session started in another app (see `MenuBarPanel`).
@MainActor
final class MenuBarPanelController: NSObject, NSWindowDelegate {
    private let statusItem: NSStatusItem
    private let panel: MenuBarPanel
    private let appState: AppState
    private let hostingView: NSHostingView<PanelRoot>
    /// Lets go of the panel's content a while after it closed.
    private var releaseContent: DispatchWorkItem?
    /// How long the closed panel keeps its content, so opening it again
    /// soon after is as quick as before.
    private static let contentKeptFor: TimeInterval = 20

    private static func rootView(appState: AppState, showsMenu: Bool) -> PanelRoot {
        PanelRoot(appState: appState, showsMenu: showsMenu)
    }
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    init(appState: AppState) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        panel = MenuBarPanel()
        self.appState = appState
        hostingView = NSHostingView(rootView: Self.rootView(appState: appState, showsMenu: false))
        super.init()

        if let button = statusItem.button {
            let icon = NSImage(named: "MenuBarIcon")
            icon?.isTemplate = true
            icon?.accessibilityDescription = "Aktar"
            button.image = icon
            button.target = self
            button.action = #selector(togglePanel)
        }

        panel.contentView = hostingView
        panel.delegate = self
        // Build the SwiftUI view now rather than on first open: its window
        // request listener turns "open window" requests (aktar://settings,
        // aktar://library) into windows, so it has to exist even if the
        // panel never opened. The panel's own content is only built while
        // the panel is open (docs/memory-usage.md).
        hostingView.layoutSubtreeIfNeeded()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleClosePanelNotification),
            name: .aktarClosePanel,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleClosePanelNotification() {
        closePanel()
    }

    @objc private func togglePanel() {
        if panel.isVisible {
            closePanel()
        } else {
            showPanel()
        }
    }

    /// The app that was in front when the panel opened: opening the panel
    /// activates Aktar, which brings its other windows forward, so a capture
    /// started from the panel puts this app back in front first.
    static var appBeforePanel: NSRunningApplication?

    /// True while the panel is on screen and key.
    static var panelIsKey: Bool { NSApp.keyWindow is MenuBarPanel }

    private func showPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let buttonFrameInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))

        releaseContent?.cancel()
        releaseContent = nil
        if !hostingView.rootView.showsMenu {
            hostingView.rootView = Self.rootView(appState: appState, showsMenu: true)
            hostingView.layoutSubtreeIfNeeded()
        }
        let contentSize = panel.contentView?.fittingSize ?? NSSize(width: 300, height: 400)
        panel.setContentSize(contentSize)

        let panelX = buttonFrameInScreen.midX - contentSize.width / 2
        let panelY = buttonFrameInScreen.minY - contentSize.height - 4
        panel.setFrameOrigin(NSPoint(x: panelX, y: panelY))

        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            Self.appBeforePanel = front
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startMonitoringOutsideClicks()
    }

    func closePanel() {
        panel.orderOut(nil)
        stopMonitoringOutsideClicks()
        guard hostingView.rootView.showsMenu, releaseContent == nil else { return }
        let release = DispatchWorkItem { [weak self] in
            guard let self, !self.panel.isVisible else { return }
            self.releaseContent = nil
            self.hostingView.rootView = Self.rootView(appState: self.appState, showsMenu: false)
        }
        releaseContent = release
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.contentKeptFor, execute: release)
    }

    private func startMonitoringOutsideClicks() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.handlePossibleOutsideClick()
        }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            self?.handlePossibleOutsideClick()
            return event
        }
    }

    private func stopMonitoringOutsideClicks() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        globalClickMonitor = nil
        localClickMonitor = nil
    }

    private func handlePossibleOutsideClick() {
        guard panel.isVisible else { return }
        let location = NSEvent.mouseLocation
        if panel.frame.contains(location) { return }
        if let button = statusItem.button, let buttonWindow = button.window {
            let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            if buttonFrame.contains(location) { return }
        }

        // This click was outside the panel. If it's the start of a drag (for
        // example dragging a file in from Finder) the mouse button will still
        // be down a moment later; don't dismiss the panel out from under a
        // drag that might be headed for our drop zone. Only close once we
        // can tell this was a plain click, not a drag.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.panel.isVisible else { return }
            if NSEvent.pressedMouseButtons != 0 { return }
            self.closePanel()
        }
    }
}

/// The panel's SwiftUI root: the window request listener, always there,
/// and the menu only while the panel is open (or closed less than 20 seconds
/// ago).
struct PanelRoot: View {
    let appState: AppState
    let showsMenu: Bool

    var body: some View {
        ZStack {
            WindowRequestListener()
            if showsMenu {
                MenuBarView()
                    .modelContext(appState.repository.modelContext)
            }
        }
        .environment(appState)
    }
}

/// Opens the app's windows for `.aktarOpenWindow` (aktar://settings,
/// aktar://library, notifications): only views can call `openWindow`.
private struct WindowRequestListener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onReceive(NotificationCenter.default.publisher(for: .aktarOpenWindow)) { notification in
                guard let id = notification.object as? String else { return }
                MenuBarView.openAppWindow(id, openWindow: openWindow)
            }
    }
}
