import AppKit

extension Notification.Name {
    /// Asks the menu bar view to open a SwiftUI window; `object` is the
    /// window ID ("library", "settings"). Only views can call `openWindow`.
    static let aktarOpenWindow = Notification.Name("aktarOpenWindow")
}

/// Handles `aktar://` links:
///
///     aktar://upload-clipboard   upload whatever is on the clipboard (only
///                                while Aktar is already running, and only
///                                after the user confirms it)
///     aktar://library            open the Library window
///     aktar://settings           open Settings
///     aktar://watch              open Settings > Watched Folders
///     aktar://watch/pause?minutes=60   pause watching after the user confirms
///                                (no minutes: until resumed; 1 to 525600)
///     aktar://watch/resume       resume watching
///     aktar://connect?callback=raycast://extensions/<author>/<extension>/<command>
///     aktar://connect?callback=obsidian://aktar-connect
///     aktar://pcloud#access_token=...   the answer of Sign in with pCloud
///     aktar://widget/paste|capture|record?token=   a widget's button
///     aktar://widget/show?id=<upload>   a widget's upload in the Library
///     aktar://import#<data>      open Settings > Destinations to import a
///                                destination shared from another device
///                                (the transfer code is still asked for)
///
/// `connect` is how the Raycast extension and the Obsidian plugin pair:
/// after the user approves, the local API is turned on and its port and
/// token are handed back to the callback as launch context. Only
/// `raycast://extensions/…` callbacks into the official extension
/// (`merttopuz/aktar`) and `obsidian://aktar-connect` are accepted, so a
/// link from a web page can't send the token anywhere else, and only when
/// the app that opens those links is Raycast or Obsidian itself, signed by
/// its developer, so another app that claims the scheme can't collect it.
@MainActor
enum URLSchemeHandler {
    /// `launchedApp` is true when this link is what started Aktar. A web
    /// page can open aktar:// links, so uploading the clipboard only works
    /// in an app the user already had running, never as a side effect of
    /// launching it.
    static func handle(_ url: URL, appState: AppState, launchedApp: Bool = false) {
        guard url.scheme?.lowercased() == "aktar" else { return }
        switch url.host?.lowercased() {
        case "upload-clipboard":
            guard !launchedApp else { return }
            confirmClipboardUpload(appState: appState)
        case "library":
            NotificationCenter.default.post(name: .aktarOpenWindow, object: "library")
        case "settings":
            NotificationCenter.default.post(name: .aktarOpenWindow, object: "settings")
        case "connect":
            connect(url)
        case "watch":
            watch(url, appState: appState)
        case "pcloud":
            // The answer of "Sign in with pCloud"; only taken while the
            // form that asked waits for it (its `state`).
            PCloudSignIn.shared.receive(url)
        case "widget":
            // The widgets' buttons (docs/checks-and-extras.md, part 6);
            // checked against the token only they can read.
            appState.widgets.handle(url, appState: appState)
        case "import":
            // Never saves by itself: it only fills in the link, and the
            // transfer code and Import are still up to the user.
            appState.importDestination(link: url.absoluteString)
        default:
            break
        }
    }

    private static func watch(_ url: URL, appState: AppState) {
        let service = appState.watchService
        switch url.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
        case "":
            appState.openSettings(tab: SettingsTab.watchedFolders.rawValue)
        case "pause":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            // A minutes= that isn't a positive whole number: the link is
            // ignored rather than pausing for some other length.
            var minutes: Int?
            if let item = items.first(where: { $0.name == "minutes" }) {
                guard let valid = WatchPause.minutes(fromQuery: item.value) else { return }
                minutes = valid
            }
            confirmPause(minutes: minutes, service: service)
        case "resume":
            service.resume()
        default:
            break
        }
    }

    /// Any web page or app can open an aktar:// link, so uploading the
    /// clipboard that way always asks first, saying what would go where.
    private static func confirmClipboardUpload(appState: AppState) {
        guard let input = ClipboardService.readInput() else { return }
        // Where "Use for" sends it, which the question names.
        guard let destination = appState.uploadManager.routedDestination(for: input) else {
            TempFiles.removeIfOwned(input.fileURL)
            return
        }
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Upload the clipboard to \u{201C}\(destination.name)\u{201D}?")
        // A copied link is named by its address: that's what gets downloaded.
        let what = input.remote?.url.absoluteString ?? input.originalFilename
        alert.informativeText = String(localized: "A link asked Aktar to upload what\u{2019}s on your clipboard: \u{201C}\(what)\u{201D}. Only upload it if you opened that link yourself.")
        alert.addButton(withTitle: String(localized: "Upload"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else {
            TempFiles.removeIfOwned(input.fileURL)
            return
        }
        appState.uploadManager.upload([input], to: destination)
    }

    /// Pausing from a link asks first too; resuming doesn't.
    private static func confirmPause(minutes: Int?, service: WatchService) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Pause Watched Folders?")
        if let minutes {
            let length = Duration.seconds(minutes * 60).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 2))
            alert.informativeText = String(localized: "A link asked Aktar to stop uploading from watched folders for \(length).")
        } else {
            alert.informativeText = String(localized: "A link asked Aktar to stop uploading from watched folders until you resume.")
        }
        alert.addButton(withTitle: String(localized: "Pause"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        service.pause(minutes: minutes)
    }

    /// Raycast deeplinks are raycast://extensions/<author>/<extension>/<command>.
    /// The whole path is checked, not just its start, so something like
    /// "/merttopuz/aktar/../../other/extension/command" can't slip through.
    static func isAllowedExtensionPath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].isEmpty,
              parts[1].lowercased() == "merttopuz", parts[2].lowercased() == "aktar" else { return false }
        let command = parts[3]
        return !command.isEmpty && command.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private static func connect(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let rawCallback = items.first(where: { $0.name == "callback" })?.value,
              let callback = URLComponents(string: rawCallback) else { return }
        switch callback.scheme?.lowercased() {
        case "raycast": connectRaycast(callback)
        case "obsidian": connectObsidian(callback)
        default: break
        }
    }

    private static func connectRaycast(_ original: URLComponents) {
        var callback = original
        guard callback.host?.lowercased() == "extensions",
              isAllowedExtensionPath(callback.path),
              let probe = callback.url else { return }

        NSApp.activate(ignoringOtherApps: true)
        // Checked before anything is turned on: the token only ever goes
        // to Raycast.
        guard RaycastApp.handler(opening: probe) != nil else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Couldn\u{2019}t connect Raycast")
            alert.informativeText = String(localized: "The app that opens Raycast links on this Mac isn\u{2019}t Raycast, so Aktar didn\u{2019}t share its API token. Install Raycast from raycast.com and try again.")
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Connect Raycast to Aktar?")
        alert.informativeText = String(localized: """
            The Raycast extension \u{201C}\(callback.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))\u{201D} \
            wants to upload files, browse your buckets, and manage your upload history through Aktar. \
            This turns on Aktar\u{2019}s local API, which you can turn off any time in Settings > Integrations.
            """)
        alert.addButton(withTitle: String(localized: "Connect"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn, let json = enableAndDescribe() else { return }

        var query = (callback.queryItems ?? []).filter { $0.name != "launchContext" }
        query.append(URLQueryItem(name: "launchContext", value: json))
        callback.queryItems = query
        // Opened with the app checked just now, by its URL, so a handler
        // that changes in between doesn't get the link.
        guard let target = callback.url, let raycast = RaycastApp.handler(opening: target) else { return }
        NSWorkspace.shared.open([target], withApplicationAt: raycast, configuration: NSWorkspace.OpenConfiguration())
    }

    /// The Aktar plugin for Obsidian. Its callback is fixed
    /// (`obsidian://aktar-connect`); nothing else the link carries is
    /// passed on.
    private static func connectObsidian(_ callback: URLComponents) {
        guard callback.host?.lowercased() == "aktar-connect",
              callback.path.isEmpty || callback.path == "/",
              let probe = URL(string: "obsidian://aktar-connect") else { return }

        NSApp.activate(ignoringOtherApps: true)
        guard ObsidianApp.handler(opening: probe) != nil else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Couldn\u{2019}t connect Obsidian")
            alert.informativeText = String(localized: "The app that opens Obsidian links on this Mac isn\u{2019}t Obsidian, so Aktar didn\u{2019}t share its API token. Install Obsidian from obsidian.md and try again.")
            alert.runModal()
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Connect Obsidian to Aktar?")
        alert.informativeText = String(localized: "The Aktar plugin in Obsidian wants to upload files and browse your buckets through Aktar. This turns on Aktar\u{2019}s local API, which you can turn off any time in Settings > Integrations.")
        alert.addButton(withTitle: String(localized: "Connect"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn, let json = enableAndDescribe() else { return }

        var answer = URLComponents()
        answer.scheme = "obsidian"
        answer.host = "aktar-connect"
        answer.queryItems = [URLQueryItem(name: "launchContext", value: json)]
        guard let target = answer.url, let obsidian = ObsidianApp.handler(opening: target) else { return }
        NSWorkspace.shared.open([target], withApplicationAt: obsidian, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Turns the local API on and returns `{"aktar": {"port", "token"}}` for the paired app.
    private static func enableAndDescribe() -> String? {
        let service = LocalAPIService.shared
        service.isEnabled = true
        let context: [String: Any] = ["aktar": ["port": Int(service.port), "token": service.token]]
        guard let data = try? JSONSerialization.data(withJSONObject: context) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
