import AppKit

/// The overlay over every display's still: one borderless window per
/// display at screen-saver level (docs/capture-editor.md, "Capture
/// overlay"). The logic is `OverlaySelection` and friends; this is the
/// AppKit around it.
@MainActor
final class CaptureOverlaySession {
    private var panels: [OverlayPanel] = []
    private var views: [OverlayView] = []
    private var continuation: CheckedContinuation<AktarCapture.Outcome?, Never>?
    private var finished = false
    /// Kept while it's on screen (the views only hold it weakly).
    private static var current: CaptureOverlaySession?
    /// Record mode (Record Screen, or V): the default action records.
    private(set) var recordMode = false

    static func run(stills: [AktarCapture.DisplayStill], recordMode: Bool = false) async -> AktarCapture.Outcome? {
        let session = CaptureOverlaySession()
        session.recordMode = recordMode
        current = session
        return await withCheckedContinuation { continuation in
            session.continuation = continuation
            session.show(stills)
        }
    }

    private func show(_ stills: [AktarCapture.DisplayStill]) {
        NSApp.activate(ignoringOtherApps: true)
        for still in stills {
            let panel = OverlayPanel(screen: still.screen)
            let container = NSView(frame: CGRect(origin: .zero, size: still.screen.frame.size))
            container.wantsLayer = true
            container.layer?.contents = still.image
            container.layer?.contentsGravity = .resize
            let view = OverlayView(still: still, session: self)
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
            panel.contentView = container
            panels.append(panel)
            views.append(view)
            panel.orderFrontRegardless()
        }
        // Keys go to the display under the cursor.
        let mouse = NSEvent.mouseLocation
        let index = stills.firstIndex { NSMouseInRect(mouse, $0.screen.frame, false) } ?? 0
        focus(views[index])
        NSCursor.crosshair.push()
    }

    func focus(_ view: OverlayView) {
        guard let panel = view.window else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
    }

    /// A new area on one display clears the others.
    func beginSelection(on view: OverlayView) {
        for other in views where other !== view { other.clearSelection() }
    }

    func cancel() { finish(nil) }

    /// V: record mode on (or off), with the area kept.
    func toggleRecordMode() {
        recordMode.toggle()
        for view in views { view.recordModeChanged() }
    }

    /// R: the last area, on its display.
    func repeatLastArea() {
        guard let last = LastCaptureArea.load() else {
            NSSound.beep()
            return
        }
        var sizes: [String: CGSize] = [:]
        for view in views { sizes[view.still.identity] = CGSize(width: view.still.image.width, height: view.still.image.height) }
        guard let area = last.area(onDisplays: sizes), let view = views.first(where: { $0.still.identity == area.display }) else {
            NSSound.beep()
            return
        }
        beginSelection(on: view)
        view.select(area.rect)
        focus(view)
    }

    /// The area (pixels of the view's still) with an action.
    func take(_ rect: CGRect, on view: OverlayView, action: AktarCapture.Action, remember: Bool) {
        let action = recordMode && action == .defaultAction ? .record : action
        guard let image = view.still.image.cropping(to: rect) else {
            NSSound.beep()
            return
        }
        if remember { LastCaptureArea(display: view.still.identity, rect: rect).save() }
        let full = rect.size == CGSize(width: view.still.image.width, height: view.still.image.height)
        finish(AktarCapture.Outcome(image: image, action: action, screenFrame: view.screenFrame(for: rect), scale: Double(view.still.scale), displayID: view.still.displayID, pixelRect: rect, isFullDisplay: full))
    }

    /// A clicked window, on its own (else its rectangle of the still).
    func take(window: OverlayWindow, on view: OverlayView, action: AktarCapture.Action) {
        let action = recordMode && action == .defaultAction ? .record : action
        if action == .record {
            // Recorded live, followed when it moves; no still needed.
            let image = view.still.image.cropping(to: window.frame) ?? view.still.image
            finish(AktarCapture.Outcome(image: image, action: .record, screenFrame: view.screenFrame(for: window.frame), scale: Double(view.still.scale), displayID: view.still.displayID, windowID: window.id))
            return
        }
        hideAll()
        Task {
            if let alone = await AktarCapture.captureWindow(window.id) {
                finish(AktarCapture.Outcome(image: alone.image, action: action, screenFrame: view.screenFrame(for: window.frame), scale: alone.scale))
            } else {
                take(window.frame, on: view, action: action, remember: false)
            }
        }
    }

    private func hideAll() {
        for panel in panels { panel.orderOut(nil) }
    }

    private func finish(_ outcome: AktarCapture.Outcome?) {
        guard !finished else { return }
        finished = true
        NSCursor.pop()
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        views.removeAll()
        continuation?.resume(returning: outcome)
        continuation = nil
        Self.current = nil
    }
}

final class OverlayPanel: NSPanel {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// One display's overlay: the dimming, the area, the magnifier, the ruler
/// and the toolbar under the area. Points in the view are top left origin
/// (flipped); the model works in pixels of the still.
@MainActor
final class OverlayView: NSView {
    let still: AktarCapture.DisplayStill
    private weak var session: CaptureOverlaySession?
    private let sampler: PixelSampler?
    private var selection: OverlaySelection
    /// The cursor, in view points, while it's over this display.
    private var cursor: CGPoint?
    private var hoveredWindow: OverlayWindow?
    private var spaceDown = false
    private var shiftDown = false
    private var rulerMode = false
    private var ruler: (start: CGPoint, end: CGPoint)?
    private var toast: String?
    private var toastTask: Task<Void, Never>?
    private var toolbar: NSView?

    init(still: AktarCapture.DisplayStill, session: CaptureOverlaySession) {
        self.still = still
        self.session = session
        sampler = PixelSampler(image: still.image)
        selection = OverlaySelection(size: CGSize(width: still.image.width, height: still.image.height))
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    private var scale: CGFloat { still.scale }

    private func pixel(_ event: NSEvent) -> CGPoint {
        OverlayPixels.pixel(for: convert(event.locationInWindow, from: nil), scale: scale)
    }

    /// Where a pixel rectangle is on screen, in Cocoa coordinates.
    func screenFrame(for rect: CGRect) -> CGRect {
        let points = OverlayPixels.points(for: rect, scale: scale)
        let frame = still.screen.frame
        return CGRect(x: frame.minX + points.minX, y: frame.maxY - points.maxY, width: points.width, height: points.height)
    }

    func clearSelection() {
        selection.clear()
        hideToolbar()
        needsDisplay = true
    }

    func recordModeChanged() {
        if selection.phase == .selected { showToolbar() }
        needsDisplay = true
    }

    func select(_ rect: CGRect) {
        selection.select(rect)
        showToolbar()
        needsDisplay = true
    }

    // MARK: - Mouse

    override func mouseEntered(with event: NSEvent) {
        if let session, window?.isKeyWindow == false { session.focus(self) }
    }

    override func mouseExited(with event: NSEvent) {
        cursor = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        cursor = convert(event.locationInWindow, from: nil)
        if selection.phase == .idle, !rulerMode {
            hoveredWindow = WindowPick.window(at: pixel(event), in: still.windows)
        } else {
            hoveredWindow = nil
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let point = pixel(event)
        cursor = convert(event.locationInWindow, from: nil)
        if rulerMode {
            ruler = (point, point)
            needsDisplay = true
            return
        }
        if event.clickCount >= 2, selection.phase == .selected, let rect = selection.rect, rect.contains(point) {
            session?.take(rect, on: self, action: .defaultAction, remember: true)
            return
        }
        session?.beginSelection(on: self)
        hideToolbar()
        selection.mouseDown(at: point)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = pixel(event)
        cursor = convert(event.locationInWindow, from: nil)
        if rulerMode {
            if let start = ruler?.start { ruler = (start, point) }
        } else {
            hoveredWindow = nil
            selection.mouseDragged(to: point, square: event.modifierFlags.contains(.shift), moveWhole: spaceDown)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !rulerMode else { return }
        if selection.mouseUp() {
            showToolbar()
        } else if let window = WindowPick.window(at: pixel(event), in: still.windows) {
            // A click: the window under it.
            session?.take(window: window, on: self, action: .defaultAction)
            return
        }
        needsDisplay = true
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        let big = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 53: // Esc
            session?.cancel()
            return
        case 36, 76: // Return, Enter
            if let rect = selection.rect, selection.phase == .selected {
                session?.take(rect, on: self, action: .defaultAction, remember: true)
            } else {
                takeFullScreen()
            }
            return
        case 49: // Space
            spaceDown = true
            return
        case 123: nudge(-1, 0, big)
        case 124: nudge(1, 0, big)
        case 125: nudge(0, 1, big)
        case 126: nudge(0, -1, big)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": takeFullScreen()
            case "v": session?.toggleRecordMode()
            case "r": session?.repeatLastArea()
            case "c": copyColor()
            case "s":
                // A scrolling capture of the area.
                if let rect = selection.rect, selection.phase == .selected {
                    session?.take(rect, on: self, action: .scroll, remember: true)
                } else {
                    NSSound.beep()
                }
            case "m":
                rulerMode.toggle()
                ruler = nil
                needsDisplay = true
            default: super.keyDown(with: event)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceDown = false }
    }

    private func nudge(_ dx: Int, _ dy: Int, _ big: Bool) {
        guard selection.rect != nil else { return }
        selection.nudge(dx: dx, dy: dy, big: big)
        showToolbar()
        needsDisplay = true
    }

    private func takeFullScreen() {
        session?.take(CGRect(x: 0, y: 0, width: still.image.width, height: still.image.height), on: self, action: .defaultAction, remember: false)
    }

    /// C: the colour under the cursor as #RRGGBB; the overlay stays.
    private func copyColor() {
        guard let cursor, let color = sampler?.color(at: OverlayPixels.pixel(for: cursor, scale: scale)) else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(color.hex, forType: .string)
        showToast(String(localized: "Copied \(color.hex)"))
    }

    private func showToast(_ text: String) {
        toast = text
        needsDisplay = true
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
            self?.needsDisplay = true
        }
    }

    // MARK: - Toolbar

    private func hideToolbar() {
        toolbar?.removeFromSuperview()
        toolbar = nil
    }

    private func showToolbar() {
        hideToolbar()
        guard let rect = selection.rect, selection.phase == .selected else { return }
        let area = OverlayPixels.points(for: rect, scale: scale)
        let after = CaptureSettings.afterCapture
        let inSteps = StepSession.shared.isActive
        let recordMode = session?.recordMode ?? false
        var buttons: [NSView] = []
        func add(_ title: String, _ symbol: String, _ action: AktarCapture.Action, isDefault: Bool) {
            let button = NSButton(title: title, target: self, action: #selector(toolbarAction(_:)))
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.tag = Self.tag(for: action)
            if action == .upload || (action == .record && recordMode) {
                button.bezelColor = action == .record ? .systemRed : NSColor(AktarColor.signal)
                button.contentTintColor = .white
            }
            if isDefault { button.keyEquivalent = "\r" }
            buttons.append(button)
        }
        if recordMode {
            let screenshot = NSButton(title: String(localized: "Screenshot"), target: self, action: #selector(leaveRecordMode))
            screenshot.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
            screenshot.imagePosition = .imageLeading
            screenshot.bezelStyle = .rounded
            screenshot.controlSize = .large
            buttons.append(screenshot)
            RecordingOptionsButton.reset()
            buttons.append(RecordingOptionsButton.make(.camera))
            buttons.append(RecordingOptionsButton.make(.microphone))
            buttons.append(RecordingOptionsButton.systemAudioToggle())
            buttons.append(RecordingOptionsButton.make(.effects))
            add(String(localized: "Record"), "record.circle.fill", .record, isDefault: true)
        } else if inSteps {
            add(String(localized: "Add to Steps"), "list.number", .steps, isDefault: true)
        } else if after == .quickAccess {
            add(String(localized: "Done"), "checkmark", .defaultAction, isDefault: true)
        }
        if !recordMode {
            add(String(localized: "Record"), "record.circle", .record, isDefault: false)
            if !inSteps {
                add(String(localized: "Steps"), "list.number", .steps, isDefault: false)
            }
            add(String(localized: "Scroll"), "arrow.up.and.down", .scroll, isDefault: false)
            add(String(localized: "Pin"), "pin", .pin, isDefault: false)
            add(String(localized: "Save\u{2026}"), "square.and.arrow.down", .save, isDefault: false)
            add(String(localized: "Copy"), "doc.on.doc", .copy, isDefault: false)
            add(String(localized: "Edit"), "pencil", .edit, isDefault: !inSteps && after == .editor)
            // Upload is the main action, last like a dialog's default button.
            add(String(localized: "Upload"), "arrow.up", .upload, isDefault: !inSteps && after == .upload)
        }
        let stack = NSStackView(views: buttons)
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        let container = NSVisualEffectView()
        container.material = .hudWindow
        container.state = .active
        container.blendingMode = .withinWindow
        container.wantsLayer = true
        container.appearance = NSAppearance(named: .darkAqua)
        container.layer?.cornerRadius = 12
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        container.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let size = stack.fittingSize
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.maxY + 10)
        if origin.y + size.height > bounds.maxY - 8 {
            // No room below: above, else inside the area's bottom.
            origin.y = area.minY - 10 - size.height >= 8 ? area.minY - 10 - size.height : area.maxY - 10 - size.height
        }
        origin.x = min(max(origin.x, 8), bounds.maxX - size.width - 8)
        container.frame = CGRect(origin: origin, size: size)
        addSubview(container)
        toolbar = container
    }

    private static let actions: [AktarCapture.Action] = [.upload, .edit, .copy, .save, .pin, .defaultAction, .scroll, .steps, .record]
    private static func tag(for action: AktarCapture.Action) -> Int { actions.firstIndex(of: action) ?? 0 }

    @objc private func leaveRecordMode() {
        session?.toggleRecordMode()
    }

    @objc private func toolbarAction(_ sender: NSButton) {
        guard let rect = selection.rect, Self.actions.indices.contains(sender.tag) else { return }
        session?.take(rect, on: self, action: Self.actions[sender.tag], remember: true)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let dim = CGColor(gray: 0, alpha: 0.38)
        if let rect = selection.rect {
            let area = OverlayPixels.points(for: rect, scale: scale)
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(area)
            context.addPath(path)
            context.setFillColor(dim)
            context.fillPath(using: .evenOdd)
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            context.setLineWidth(1)
            context.stroke(area.insetBy(dx: -0.5, dy: -0.5))
            drawLabel(OverlayPixels.sizeLabel(rect), near: CGPoint(x: area.minX, y: area.minY - 6), above: true, context: context)
        } else if let window = hoveredWindow {
            let area = OverlayPixels.points(for: window.frame, scale: scale)
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(area)
            context.addPath(path)
            context.setFillColor(CGColor(gray: 0, alpha: 0.25))
            context.fillPath(using: .evenOdd)
            context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor)
            context.fill(area)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(2)
            context.stroke(area.insetBy(dx: 1, dy: 1))
        } else {
            context.setFillColor(CGColor(gray: 0, alpha: 0.18))
            context.fill(bounds)
        }

        if rulerMode {
            drawLabel(String(localized: "Ruler: drag to measure. M to leave."), near: CGPoint(x: bounds.midX, y: 40), above: false, centered: true, context: context)
            if let ruler {
                let start = CGPoint(x: (ruler.start.x + 0.5) / scale, y: (ruler.start.y + 0.5) / scale)
                let end = CGPoint(x: (ruler.end.x + 0.5) / scale, y: (ruler.end.y + 0.5) / scale)
                context.setStrokeColor(CGColor(srgbRed: 1, green: 0.8, blue: 0, alpha: 1))
                context.setLineWidth(1.5)
                context.move(to: start)
                context.addLine(to: end)
                context.strokePath()
                for point in [start, end] {
                    context.strokeEllipse(in: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                }
                drawLabel(RulerMeasurement(from: ruler.start, to: ruler.end).label, near: CGPoint(x: end.x + 12, y: end.y + 12), above: false, context: context)
            }
        }

        if let cursor, bounds.contains(cursor) {
            drawMagnifier(at: cursor, context: context)
        }
        if session?.recordMode == true {
            drawLabel(String(localized: "Screen recording: pick an area or a window, or press F for the whole screen. V for a screenshot."), near: CGPoint(x: bounds.midX, y: 40), above: false, centered: true, context: context)
        }
        if !rulerMode, session?.recordMode != true {
            drawKeyHints(context: context)
        }
        if let toast {
            drawLabel(toast, near: CGPoint(x: bounds.midX, y: 80), above: false, centered: true, large: true, context: context)
        }
    }

    private func drawMagnifier(at cursor: CGPoint, context: CGContext) {
        let pixel = OverlayPixels.pixel(for: cursor, scale: scale)
        let cell = Magnifier.zoom
        let side = CGFloat(Magnifier.gridSize) * cell
        let infoHeight: CGFloat = 40
        let frame = Magnifier.frame(cursor: cursor, size: CGSize(width: side, height: side + infoHeight + 6), in: bounds)
        let grid = CGRect(x: frame.minX, y: frame.minY, width: side, height: side)
        context.saveGState()
        let clip = CGPath(ellipseIn: grid, transform: nil)
        context.addPath(clip)
        context.clip()
        for (index, cellPixel) in Magnifier.grid(around: pixel).enumerated() {
            let row = index / Magnifier.gridSize, column = index % Magnifier.gridSize
            let rect = CGRect(x: grid.minX + CGFloat(column) * cell, y: grid.minY + CGFloat(row) * cell, width: cell, height: cell)
            if let color = sampler?.color(x: cellPixel.x, y: cellPixel.y) {
                context.setFillColor(CGColor(srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1))
            } else {
                context.setFillColor(CGColor(gray: 0, alpha: 1))
            }
            context.fill(rect)
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.12))
            context.setLineWidth(0.5)
            context.stroke(rect)
        }
        // The middle pixel, outlined in red.
        let middle = CGRect(x: grid.minX + CGFloat(Magnifier.gridSize / 2) * cell, y: grid.minY + CGFloat(Magnifier.gridSize / 2) * cell, width: cell, height: cell)
        context.setStrokeColor(CGColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1))
        context.setLineWidth(1.5)
        context.stroke(middle)
        context.restoreGState()
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
        context.setLineWidth(3)
        context.addPath(clip)
        context.strokePath()

        let hex = sampler?.color(at: pixel)?.hex ?? ""
        let first = NSAttributedString(string: "\(hex) \u{00B7} \(Int(pixel.x)), \(Int(pixel.y))", attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        let second = NSAttributedString(string: String(localized: "C copies the color"), attributes: [
            .font: NSFont.systemFont(ofSize: 10),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75),
        ])
        let width = max(first.size().width, second.size().width) + 16
        let box = CGRect(x: grid.midX - width / 2, y: grid.maxY + 6, width: width, height: infoHeight)
        context.setFillColor(CGColor(gray: 0, alpha: 0.82))
        context.addPath(CGPath(roundedRect: box, cornerWidth: 7, cornerHeight: 7, transform: nil))
        context.fillPath()
        first.draw(at: CGPoint(x: box.midX - first.size().width / 2, y: box.minY + 5))
        second.draw(at: CGPoint(x: box.midX - second.size().width / 2, y: box.minY + 5 + first.size().height))
    }

    /// The keys along the bottom: Space Move, ⇧ Square, F Full screen,
    /// C Copy color, M Measure, Esc Cancel.
    private func drawKeyHints(context: CGContext) {
        let hints: [(String, String)] = [
            (String(localized: "Space"), String(localized: "Move")),
            ("\u{21E7}", String(localized: "Square")),
            ("F", String(localized: "Full screen")),
            ("C", String(localized: "Copy color")),
            ("M", String(localized: "Measure")),
            ("Esc", String(localized: "Cancel")),
        ]
        let keyFont = NSFont.systemFont(ofSize: 11, weight: .medium)
        let labelFont = NSFont.systemFont(ofSize: 12)
        var pieces: [(key: NSAttributedString, label: NSAttributedString)] = []
        var total: CGFloat = 0
        for (key, label) in hints {
            let k = NSAttributedString(string: key, attributes: [.font: keyFont, .foregroundColor: NSColor.white])
            let l = NSAttributedString(string: label, attributes: [.font: labelFont, .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
            pieces.append((k, l))
            total += k.size().width + 10 + 6 + l.size().width + 16
        }
        let height: CGFloat = 30
        let box = CGRect(x: bounds.midX - (total + 12) / 2, y: bounds.maxY - height - 28, width: total + 12, height: height)
        guard box.minX > 0 else { return }
        context.setFillColor(CGColor(gray: 0.08, alpha: 0.88))
        context.addPath(CGPath(roundedRect: box, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil))
        context.fillPath()
        var x = box.minX + 12
        for piece in pieces {
            let keySize = piece.key.size()
            let cap = CGRect(x: x, y: box.midY - 10, width: keySize.width + 10, height: 20)
            context.setFillColor(CGColor(gray: 1, alpha: 0.16))
            context.addPath(CGPath(roundedRect: cap, cornerWidth: 4, cornerHeight: 4, transform: nil))
            context.fillPath()
            piece.key.draw(at: CGPoint(x: cap.minX + 5, y: cap.midY - keySize.height / 2))
            x = cap.maxX + 6
            let labelSize = piece.label.size()
            piece.label.draw(at: CGPoint(x: x, y: box.midY - labelSize.height / 2))
            x += labelSize.width + 16
        }
    }

    private func drawLabel(_ text: String, near point: CGPoint, above: Bool, centered: Bool = false, large: Bool = false, context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: large ? NSFont.systemFont(ofSize: 15, weight: .semibold) : NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let padding: CGFloat = large ? 10 : 5
        var box = CGRect(x: point.x, y: above ? point.y - size.height - 2 * padding + 2 : point.y, width: size.width + 2 * padding, height: size.height + padding)
        if centered { box.origin.x -= box.width / 2 }
        if box.minY < 4 { box.origin.y = 4 }
        box.origin.x = min(max(box.minX, 4), bounds.maxX - box.width - 4)
        context.setFillColor(CGColor(gray: 0, alpha: 0.75))
        context.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.fillPath()
        string.draw(at: CGPoint(x: box.minX + padding, y: box.minY + padding / 2))
    }
}
