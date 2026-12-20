import AppKit
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()
    private var menuBarController: MenuBarPanelController?
    private var finderService: FinderService?

    /// aktar:// links that arrive before launch finishes are the ones that
    /// launched the app. They're held until the app is set up, and handled
    /// as launch links so actions that should only run in an already open
    /// app (uploading the clipboard) are skipped.
    private var hasFinishedLaunching = false
    private var launchURLs: [URL] = []
    private let launchDate = Date()

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before launch finishes, so an answer to a delete ask that launched
        // the app reaches it.
        UNUserNotificationCenter.current().delegate = appState.watchService.notificationActions
        appState.watchService.notificationActions.service = appState.watchService
        appState.watchService.notificationActions.retryShortLink = { [weak appState] uploadID in
            guard let manager = appState?.uploadManager else { return }
            Task { await manager.retryShortLink(uploadID: uploadID) }
        }
        appState.watchService.notificationActions.undoUpload = { [weak appState] actionID, uploadID in
            guard let manager = appState?.uploadManager else { return }
            Task { await manager.undo(actionID: actionID, uploadID: uploadID) }
        }
        NotificationService.registerCategories()
        // Handle aktar:// links ourselves. Left to SwiftUI, a URL open would
        // bring up one of the app's windows instead of just running the action.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    /// History sync: unsynced changes get a last try (at most 5 seconds)
    /// before quitting; whatever doesn't make it goes on the next launch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard appState.sync.hasPendingChanges else { return .terminateNow }
        let sync = appState.sync
        Task { @MainActor in
            let flush = Task { await sync.flushOnQuit() }
            let deadline = Task {
                try? await Task.sleep(for: .seconds(5))
                flush.cancel()
            }
            await flush.value
            deadline.cancel()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var edgePoller: EdgeEventsPoller?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBarController = MenuBarPanelController(appState: appState)
        LocalAPIService.shared.configure(appState: appState)
        appState.watchService.start()
        // Aktar Edge's events: at launch, then every 15 minutes.
        let edgePoller = EdgeEventsPoller(appState: appState)
        self.edgePoller = edgePoller
        edgePoller.start()
        // Edge clean-ups an earlier run couldn't finish (docs/aktar-edge.md, E2).
        appState.uploadManager.resumeEdgeCleanups()

        // "Upload with Aktar" in Finder's right-click menu; see FinderService.
        let finderService = FinderService(appState: appState)
        self.finderService = finderService
        NSApp.servicesProvider = finderService
        NSUpdateDynamicServices()

        // Aktar is an accessory app (no Dock icon) so it stays out of the way
        // day-to-day, but that also hides it from Cmd+Tab even while a real
        // window (Library, Settings) is open. Promote to a regular app for
        // as long as one of those windows is open, then demote back
        // (DockIcon, which also honours "Show Dock icon").
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
        // A window hidden without closing (orderOut) doesn't post
        // willClose; its occlusion change does.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowOcclusionChanged(_:)),
            name: NSWindow.didChangeOcclusionStateNotification,
            object: nil
        )

        hasFinishedLaunching = true
        // Next run loop turn, once the menu bar view (which opens windows
        // for aktar://settings and aktar://library) is up and listening.
        let pending = launchURLs
        launchURLs = []
        // A new install with nowhere to upload yet opens on the Library, as
        // SwiftUI did for every launch before (AktarApp).
        let opensLibrary = appState.destinationStore.destinations.isEmpty && pending.isEmpty
        // macOS 14: by now SwiftUI has presented (and LaunchPresentation
        // closed) the Library it opens at launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            LaunchPresentation.suppressesLibrary = false
        }
        DispatchQueue.main.async { [appState] in
            if opensLibrary {
                NotificationCenter.default.post(name: .aktarOpenWindow, object: "library")
            }
            for url in pending {
                URLSchemeHandler.handle(url, appState: appState, launchedApp: true)
            }
        }
    }

    /// Opening Aktar again (Finder, Spotlight, the Dock) with no window on
    /// screen shows the Library, which SwiftUI no longer does by itself
    /// now that the Library isn't shown at launch (AktarApp).
    /// A minimized Library or Settings comes back instead, as before: AppKit
    /// restores it when this returns true.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if sender.windows.contains(where: \.isMiniaturized) {
            return true
        }
        if !flag {
            NotificationCenter.default.post(name: .aktarOpenWindow, object: "library")
        }
        return false
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        guard hasFinishedLaunching else {
            launchURLs.append(url)
            return
        }
        // Belt and braces in case the launch link is delivered just after
        // launch instead of during it.
        let justLaunched = Date().timeIntervalSince(launchDate) < 2
        URLSchemeHandler.handle(url, appState: appState, launchedApp: justLaunched)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, DockIcon.isAppWindow(window) else { return }
        if DockIcon.isAllowed {
            NSApp.setActivationPolicy(.regular)
        } else {
            DockIcon.update()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow else { return }
        DispatchQueue.main.async {
            DockIcon.update(excluding: closingWindow)
        }
    }

    @objc private func windowOcclusionChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              DockIcon.isAppWindow(window), !window.isVisible else { return }
        DockIcon.update()
    }
}
