import AppKit
import AVFoundation
import Carbon.HIToolbox
import CoreGraphics

/// The webcam bubble, clicks, the cursor highlight and keystrokes
/// (docs/recording-tools.md, part 2). Unlike the control bar and the
/// border, these windows are in the recording: `windowIDs` go into the
/// SCContentFilter's `exceptingWindows`. Only for an area or a display; a
/// window recording has its window alone in it.
@MainActor
final class RecordingEffects {
    let options: RecordingOptions
    /// The recorded area, Cocoa coordinates.
    let area: CGRect
    private let screen: NSScreen
    private var overlay: NSPanel?
    private var overlayView: RecordingEffectsView?
    private var bubble: WebcamBubbleWindow?
    private var monitors: [Any] = []
    private var keyTap: CFMachPort?
    private var keySource: CFRunLoopSource?
    private var timer: Timer?
    /// The bubble had no room in the area: it's shown, but not recorded.
    private(set) var webcamOutside = false

    /// Nil when nothing is drawn or the target is a window.
    static func make(target: RecordingTarget, options: RecordingOptions) async -> RecordingEffects? {
        guard options.hasEffects || options.webcamID != nil,
              let (area, screen) = frame(of: target) else { return nil }
        var options = options
        if options.webcamID != nil, !(await CameraPermission.ensure()) { options.webcamID = nil }
        if options.showsKeys, !CGPreflightListenEventAccess() { options.showsKeys = false }
        guard options.hasEffects || options.webcamID != nil else { return nil }
        let effects = RecordingEffects(options: options, area: area, screen: screen)
        effects.show()
        return effects
    }

    private init(options: RecordingOptions, area: CGRect, screen: NSScreen) {
        self.options = options
        self.area = area
        self.screen = screen
    }

    /// Where a target is on screen (Cocoa coordinates) and its screen.
    static func frame(of target: RecordingTarget) -> (CGRect, NSScreen)? {
        guard let id = target.displayID,
              let screen = NSScreen.screens.first(where: { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }) else { return nil }
        if case .area(_, let rect) = target {
            return (CGRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY, width: rect.width, height: rect.height), screen)
        }
        return (screen.frame, screen)
    }

    /// The windows the recording must include.
    var windowIDs: [CGWindowID] {
        [overlay, bubble].compactMap { $0.map { CGWindowID($0.windowNumber) } }
    }

    private func show() {
        if options.hasEffects { showOverlay() }
        if let id = options.webcamID { showBubble(cameraID: id) }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        stopKeys()
        overlay?.orderOut(nil)
        overlay = nil
        bubble?.stop()
        bubble?.orderOut(nil)
        bubble = nil
    }

    // MARK: - Clicks, cursor, keys

    private func showOverlay() {
        let panel = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = RecordingEffectsView(frame: CGRect(origin: .zero, size: area.size))
        view.highlightsCursor = options.highlightsCursor
        panel.contentView = view
        panel.orderFrontRegardless()
        overlay = panel
        overlayView = view

        if options.showsClicks {
            let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
            if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
                let right = event.type == .rightMouseDown
                MainActor.assumeIsolated { self?.click(right: right) }
            }) { monitors.append(global) }
            if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                self?.click(right: event.type == .rightMouseDown)
                return event
            }) { monitors.append(local) }
        }
        if options.showsKeys { startKeys() }
        // The cursor, fading rings and the keys' fade, at the frame rate.
        let interval = 1.0 / Double(min(max(options.frameRate, 30), 60))
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func point(_ screenPoint: CGPoint) -> CGPoint {
        CGPoint(x: screenPoint.x - area.minX, y: screenPoint.y - area.minY)
    }

    private func click(right: Bool) {
        overlayView?.addClick(at: point(NSEvent.mouseLocation), right: right, time: ProcessInfo.processInfo.systemUptime)
    }

    private func tick() {
        guard let view = overlayView else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if options.showsKeys {
            view.keys.isSecure = IsSecureEventInputEnabled()
        }
        view.update(cursor: point(NSEvent.mouseLocation), now: now)
    }

    /// A listen-only event tap: Input Monitoring, already given (checked
    /// in `make`). Only while recording; nothing is kept.
    private func startKeys() {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let info = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let effects = Unmanaged<RecordingEffects>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { effects.handle(type: type, event: event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: info) else { return }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        keyTap = tap
        keySource = source
    }

    private func stopKeys() {
        if let keyTap { CGEvent.tapEnable(tap: keyTap, enable: false) }
        if let keySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), keySource, .commonModes) }
        keyTap = nil
        keySource = nil
    }

    private func handle(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let keyTap { CGEvent.tapEnable(tap: keyTap, enable: true) }
            return
        }
        guard let view = overlayView else { return }
        let modifiers = Self.modifiers(event.flags)
        let now = ProcessInfo.processInfo.systemUptime
        view.keys.isSecure = IsSecureEventInputEnabled()
        if type == .flagsChanged {
            view.keys.modifiersChanged(modifiers, mode: options.keysMode, at: now)
        } else if type == .keyDown {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let nsEvent = NSEvent(cgEvent: event)
            let character = nsEvent?.characters(byApplyingModifiers: [])
            let typed = nsEvent?.characters
            view.keys.keyDown(keyCode: keyCode, character: character, typed: typed, modifiers: modifiers, mode: options.keysMode, at: now)
        }
        view.needsDisplay = true
    }

    private static func modifiers(_ flags: CGEventFlags) -> KeystrokeFormatter.Modifiers {
        var result: KeystrokeFormatter.Modifiers = []
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        return result
    }

    // MARK: - Webcam

    private func showBubble(cameraID: String) {
        let size = options.webcamSize.points
        let placed = WebcamBubble.frame(size: size, corner: RecordingSettings.webcamCorner, area: area, screen: screen.frame)
        webcamOutside = !placed.inside
        let window = WebcamBubbleWindow(frame: placed.frame, shape: options.webcamShape)
        let area = area
        window.onMoved = { frame in
            RecordingSettings.webcamCorner = WebcamBubble.nearestCorner(of: frame, in: area)
        }
        window.orderFrontRegardless()
        window.start(cameraID: cameraID)
        bubble = window
    }
}

/// Draws the cursor highlight, click rings and the keystroke pill.
final class RecordingEffectsView: NSView {
    static let ringDiameter: CGFloat = 40
    static let ringDuration: TimeInterval = 0.4
    static let highlightDiameter: CGFloat = 60

    var highlightsCursor = false
    var keys = KeystrokeDisplay()
    private var cursor: CGPoint?
    private var clicks: [(point: CGPoint, right: Bool, time: TimeInterval)] = []
    private var now: TimeInterval = 0
    private var shownKeys: String?

    override var isFlipped: Bool { false }

    func addClick(at point: CGPoint, right: Bool, time: TimeInterval) {
        clicks.append((point, right, time))
        now = time
        needsDisplay = true
    }

    func update(cursor: CGPoint, now: TimeInterval) {
        self.now = now
        // Redraw once more after the last ring has gone too, or its
        // faded last frame stays on screen (found in device QA).
        let hadClicks = !clicks.isEmpty
        clicks.removeAll { now - $0.time > Self.ringDuration }
        let keysText = keys.visibleText(at: now)
        let changed = (highlightsCursor && cursor != self.cursor) || hadClicks || keysText != shownKeys
        self.cursor = cursor
        if changed || keysText != nil { needsDisplay = true }
        shownKeys = keysText
    }

    override func draw(_ dirtyRect: NSRect) {
        if highlightsCursor, let cursor, bounds.contains(cursor) {
            let d = Self.highlightDiameter
            NSColor.systemYellow.withAlphaComponent(0.3).setFill()
            NSBezierPath(ovalIn: CGRect(x: cursor.x - d / 2, y: cursor.y - d / 2, width: d, height: d)).fill()
        }
        for click in clicks {
            let progress = CGFloat(min(1, max(0, (now - click.time) / Self.ringDuration)))
            let d = Self.ringDiameter * (0.7 + 0.3 * progress)
            let color = click.right ? NSColor.systemOrange : NSColor.controlAccentColor
            color.withAlphaComponent(1 - progress).setStroke()
            let path = NSBezierPath(ovalIn: CGRect(x: click.point.x - d / 2, y: click.point.y - d / 2, width: d, height: d))
            path.lineWidth = 3
            path.stroke()
        }
        if let text = keys.visibleText(at: now) {
            drawPill(text)
        }
    }

    private func drawPill(_ text: String) {
        let font = NSFont.systemFont(ofSize: 28, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let pill = CGRect(x: bounds.midX - size.width / 2 - 18, y: 48, width: size.width + 36, height: size.height + 16)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 12, yRadius: 12).fill()
        string.draw(at: CGPoint(x: pill.minX + 18, y: pill.minY + 8))
    }
}

/// The webcam bubble: the camera, mirrored, in a circle or a rounded
/// square; dragged anywhere.
final class WebcamBubbleWindow: NSPanel {
    var onMoved: ((CGRect) -> Void)?
    private var session: AVCaptureSession?
    private let preview = AVCaptureVideoPreviewLayer()

    init(frame: CGRect, shape: WebcamBubble.Shape) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = BubbleView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        let radius = shape == .round ? frame.width / 2 : frame.width * 0.18
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        view.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        view.layer?.borderWidth = 3
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer?.addSublayer(preview)
        contentView = view
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didMoveNotification, object: self)
    }

    @objc private func moved() {
        onMoved?(frame)
    }

    func start(cameraID: String) {
        guard let device = AVCaptureDevice(uniqueID: cameraID) ?? AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        let session = AVCaptureSession()
        session.sessionPreset = .high
        guard session.canAddInput(input) else { return }
        session.addInput(input)
        preview.session = session
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        self.session = session
        nonisolated(unsafe) let running = session
        DispatchQueue.global(qos: .userInitiated).async { running.startRunning() }
    }

    func stop() {
        guard let session else { return }
        self.session = nil
        preview.session = nil
        nonisolated(unsafe) let running = session
        DispatchQueue.global(qos: .userInitiated).async { running.stopRunning() }
    }

    private final class BubbleView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

/// Camera access for the webcam bubble, asked the first time.
enum CameraPermission {
    static func ensure() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
    }
}

/// Input Monitoring for Show Keystrokes: asked for only when it's turned
/// on; the local API never asks.
enum InputMonitoringPermission {
    static var isGranted: Bool { CGPreflightListenEventAccess() }

    /// Shows macOS's prompt (once; after that, System Settings).
    @discardableResult
    static func request() -> Bool { CGRequestListenEventAccess() }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}
