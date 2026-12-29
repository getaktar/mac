import AppKit
import SwiftUI
import ScreenCaptureKit

/// Aktar's own capture (docs/capture-editor.md, "Capture overlay"): a still
/// of every display first (ScreenCaptureKit), then the overlay over the
/// stills, so menus and hover states stay as they were. The capture goes
/// into the captures folder and on to the action picked in the toolbar
/// (or "After a capture").
@MainActor
enum AktarCapture {
    private static var isRunning = false

    /// What the overlay hands back.
    enum Action: Equatable {
        case upload, edit, copy, save, pin
        /// Enter / double-click: what "After a capture" says (or Add to
        /// Steps while a step session runs).
        case defaultAction
        /// S or the toolbar's Scroll: a scrolling capture of the area.
        case scroll
        /// Steps: starts a step session with it, or adds it to the one
        /// running.
        case steps
        /// Record: a screen recording of the area, window or display
        /// (docs/screen-recording.md).
        case record
    }

    struct Outcome {
        let image: CGImage
        let action: Action
        /// Where it was on screen (Cocoa coordinates), for Pin.
        let screenFrame: CGRect
        let scale: Double
        /// The display it's on, for a scrolling capture.
        var displayID: CGDirectDisplayID? = nil
        /// For a recording: the area in pixels of the display's still
        /// (nil for a window), the window clicked, and whether it's the
        /// whole display.
        var pixelRect: CGRect? = nil
        var windowID: CGWindowID? = nil
        var isFullDisplay = false
    }

    /// What the overlay is opened for: from the More menu's Scrolling
    /// Capture, taking an area starts scrolling.
    enum Intent {
        case capture, scrolling
        /// Record Screen: the overlay opens in record mode.
        case recording
    }

    private(set) static var intent: Intent = .capture

    /// One display's still and what the overlay needs about it.
    struct DisplayStill {
        let screen: NSScreen
        let displayID: CGDirectDisplayID
        /// For R: the display's UUID where macOS has one.
        let identity: String
        /// sRGB, the display's pixels.
        let image: CGImage
        let scale: CGFloat
        /// Windows on it, front to back, in its pixels.
        let windows: [OverlayWindow]
    }

    /// `paste`: Capture, upload and paste; used when the action uploads.
    static func start(paste: PasteRequest?, appState: AppState, intent: Intent = .capture) {
        guard !isRunning else { return }
        if intent == .recording, let current = RecordingSession.current {
            // The Record Screen shortcut again stops.
            current.stop()
            return
        }
        self.intent = intent
        // From the panel: Aktar is in front only because the panel opened,
        // so give the screen back to the app that was there (else the
        // Library window would be in the stills).
        let restore = MenuBarPanelController.panelIsKey ? MenuBarPanelController.appBeforePanel : nil
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        guard CGPreflightScreenCaptureAccess() else {
            askForPermission(paste: paste, appState: appState)
            return
        }
        isRunning = true
        Task {
            defer { isRunning = false }
            if let restore, !restore.isTerminated, restore.activate() {
                try? await Task.sleep(for: .milliseconds(250))
            }
            let delay = CaptureSettings.delay
            if delay > 0 {
                await Countdown.run(seconds: delay)
            }
            guard let stills = await takeStills(), !stills.isEmpty else {
                showFailure()
                return
            }
            guard var outcome = await CaptureOverlaySession.run(stills: stills, recordMode: self.intent == .recording) else {
                self.intent = .capture
                return
            }
            if self.intent == .scrolling, outcome.action == .defaultAction { outcome = Outcome(image: outcome.image, action: .scroll, screenFrame: outcome.screenFrame, scale: outcome.scale, displayID: outcome.displayID) }
            self.intent = .capture
            if outcome.action == .record {
                await startRecording(outcome, paste: paste, appState: appState)
                return
            }
            deliver(outcome, paste: paste)
        }
    }

    /// Record in the overlay's toolbar (or record mode's default).
    private static func startRecording(_ outcome: Outcome, paste: PasteRequest?, appState: AppState) async {
        let target: RecordingTarget
        if let windowID = outcome.windowID {
            target = .window(windowID)
        } else if let displayID = outcome.displayID {
            if outcome.isFullDisplay {
                target = .display(displayID)
            } else {
                let scale = outcome.scale > 0 ? outcome.scale : 1
                let pixels = outcome.pixelRect ?? .zero
                target = .area(displayID, CGRect(x: pixels.minX / scale, y: pixels.minY / scale, width: pixels.width / scale, height: pixels.height / scale))
            }
        } else {
            NSSound.beep()
            return
        }
        // Let the overlay leave the screen before the first frame.
        try? await Task.sleep(for: .milliseconds(150))
        await RecordingSession.start(target: target, paste: paste, appState: appState)
    }

    /// A finished capture (from the overlay or a scrolling capture) into
    /// the captures folder and on to its action.
    static func deliver(_ outcome: Outcome, paste: PasteRequest?) {
        if outcome.action == .scroll {
            guard let displayID = outcome.displayID else {
                NSSound.beep()
                return
            }
            ScrollingCaptureSession.start(displayID: displayID, screenFrame: outcome.screenFrame, scale: CGFloat(outcome.scale), paste: paste)
            return
        }
        let center = CaptureCenter.shared
        guard let capture = center.add(outcome.image, scale: outcome.scale) else {
            NSSound.beep()
            return
        }
        let id = capture.id
        let request = paste.map { PasteRequest(processID: $0.processID, deadline: Date.now.addingTimeInterval(30)) }
        var action = outcome.action
        let steps = StepSession.shared
        if action == .steps || (action == .defaultAction && steps.isActive) {
            steps.add(id)
            return
        }
        if action == .defaultAction {
            switch CaptureSettings.afterCapture {
            case .upload: action = .upload
            case .editor: action = .edit
            case .quickAccess:
                QuickAccessController.shared.show(captureID: id)
                return
            }
        }
        switch action {
        case .upload:
            center.upload(id, paste: request)
            if CaptureSettings.afterCapture == .quickAccess {
                QuickAccessController.shared.show(captureID: id)
            }
        case .edit:
            center.edit(id)
        case .copy:
            CaptureCenter.copy(outcome.image, savedAt: capture.originalURL)
        case .save:
            CaptureCenter.saveAs(outcome.image, suggestedName: CaptureImageFiles.filename(for: capture.createdAt))
        case .pin:
            PinWindowController.show(image: outcome.image, captureID: id, scale: outcome.scale, at: outcome.screenFrame)
        case .defaultAction, .scroll, .steps, .record:
            break
        }
    }

    // MARK: - Stills

    /// A still of every display, with the windows on it for clicking one.
    static func takeStills() async -> [DisplayStill]? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return nil }
        let windowList = visibleWindows()
        var stills: [DisplayStill] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let displayID = CGDirectDisplayID(number.uint32Value)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { continue }
            let scale = screen.backingScaleFactor
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.width = Int(CGFloat(display.width) * scale)
            configuration.height = Int(CGFloat(display.height) * scale)
            configuration.showsCursor = false
            configuration.captureResolution = .best
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
                  let normalized = CaptureImageIO.normalized(image) else { continue }
            let bounds = CGDisplayBounds(displayID)
            let windows = windowList.compactMap { window -> OverlayWindow? in
                guard bounds.intersects(window.frame) else { return nil }
                let pixels = WindowPick.pixels(of: window.frame.intersection(bounds), display: bounds, scale: scale)
                return OverlayWindow(id: window.id, frame: pixels)
            }
            stills.append(DisplayStill(screen: screen, displayID: displayID, identity: identity(of: displayID), image: normalized, scale: scale, windows: windows))
        }
        return stills
    }

    static func identity(of displayID: CGDirectDisplayID) -> String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
           let string = CFUUIDCreateString(nil, uuid) as String? {
            return string
        }
        return String(displayID)
    }

    /// Normal windows on screen, front to back, in global points (top left
    /// origin), without Aktar's own.
    private static func visibleWindows() -> [OverlayWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let number = info[kCGWindowNumber as String] as? UInt32,
                  let boundsDictionary = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDictionary as CFDictionary),
                  frame.width >= 40, frame.height >= 40 else { return nil }
            return OverlayWindow(id: CGWindowID(number), frame: frame)
        }
    }

    /// A window clicked in the overlay, on its own: what's behind or over
    /// it isn't in the image, and its shadow is when "Include window
    /// shadow" is on. Nil when ScreenCaptureKit can't (the overlay then
    /// takes its rectangle from the still).
    static func captureWindow(_ id: CGWindowID) async -> (image: CGImage, scale: Double)? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let window = content.windows.first(where: { $0.windowID == id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int(filter.contentRect.width * scale)
        configuration.height = Int(filter.contentRect.height * scale)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = !CaptureSettings.includeWindowShadow
        configuration.captureResolution = .best
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
              let normalized = CaptureImageIO.normalized(image) else { return nil }
        return (normalized, Double(scale))
    }

    // MARK: - Permission

    /// Without Screen Recording: say so, with Open System Settings, and
    /// offer macOS's own tool for this capture.
    private static func askForPermission(paste: PasteRequest?, appState: AppState) {
        PermissionWindow.shared.show(.screenRecording) {
            Task {
                guard let input = await ScreenCapture.captureWithSystemTool(checkingPermission: false) else { return }
                let canPaste = paste != nil && PasteService.ensurePermission()
                appState.uploadManager.upload([input], paste: canPaste ? paste : nil)
            }
        }
    }

    private static func showFailure() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Capture couldn\u{2019}t start")
        alert.informativeText = String(localized: "macOS didn\u{2019}t hand over a picture of the screen. Check Screen Recording for Aktar in System Settings, then try again.")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}

// MARK: - Capture delay

/// The capture delay's countdown, near the cursor: the number in a dark
/// circle whose blue ring runs down with the time.
@MainActor
enum Countdown {
    static func run(seconds: Int) async {
        let size = CGSize(width: 96, height: 96)
        let mouse = NSEvent.mouseLocation
        let panel = NSPanel(contentRect: CGRect(x: mouse.x + 16, y: mouse.y - 16 - size.height, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 44, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = size.width / 2
        background.layer?.masksToBounds = true
        background.appearance = NSAppearance(named: .darkAqua)
        label.frame = CGRect(x: 0, y: (size.height - 54) / 2, width: size.width, height: 54)
        background.addSubview(label)
        let ringRect = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
        let track = CAShapeLayer()
        track.path = CGPath(ellipseIn: ringRect, transform: nil)
        track.fillColor = nil
        track.strokeColor = NSColor.white.withAlphaComponent(0.15).cgColor
        track.lineWidth = 4
        background.layer?.addSublayer(track)
        let ring = CAShapeLayer()
        // From the top, clockwise.
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: size.width / 2, y: size.height / 2), radius: ringRect.width / 2, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        ring.path = path
        ring.fillColor = nil
        ring.strokeColor = NSColor(AktarColor.signal).cgColor
        ring.lineWidth = 4
        ring.lineCap = .round
        background.layer?.addSublayer(ring)
        let drain = CABasicAnimation(keyPath: "strokeEnd")
        drain.fromValue = 1
        drain.toValue = 0
        drain.duration = Double(seconds)
        ring.strokeEnd = 0
        ring.add(drain, forKey: "drain")
        panel.contentView = background
        panel.orderFrontRegardless()
        for remaining in stride(from: seconds, through: 1, by: -1) {
            label.stringValue = "\(remaining)"
            try? await Task.sleep(for: .seconds(1))
        }
        panel.orderOut(nil)
        // Let the window server drop it before the stills.
        try? await Task.sleep(for: .milliseconds(80))
    }
}
