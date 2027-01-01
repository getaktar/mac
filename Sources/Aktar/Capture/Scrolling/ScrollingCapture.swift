import AppKit
import SwiftUI
import ScreenCaptureKit

/// Scrolling capture (docs/capture-editor.md, "Scrolling capture"): the
/// area picked in the overlay is captured every 100 ms with
/// ScreenCaptureKit while the user scrolls (or Aktar scrolls, with
/// Auto-scroll), and `ScrollStitcher` puts the frames together. A small
/// panel next to the area has the direction, Auto-scroll, the live preview
/// and Done; Enter is Done, Esc cancels.
@MainActor
final class ScrollingCaptureSession: NSObject {
    private static var current: ScrollingCaptureSession?

    /// What's kept of a used frame: the lines from `from` on (see
    /// `ScrollStitcher.neededFrom`).
    private struct Kept: @unchecked Sendable {
        let image: CGImage
        let from: Int
    }

    private let displayID: CGDirectDisplayID
    /// The area in Cocoa screen coordinates.
    private let screenFrame: CGRect
    private let scale: CGFloat
    private let paste: PasteRequest?
    private var direction: ScrollDirection = .vertical
    private var autoScroll = false
    private var stitcher = ScrollStitcher()
    private var kept: [Int: Kept] = [:]
    private var frameIndex = 0
    private var lines = 0
    private var stillFrames = 0
    private var loop: Task<Void, Never>?
    private var border: NSPanel?
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private let preview = NSImageView()
    private let status = NSTextField(labelWithString: "")
    private let directionControl = NSSegmentedControl()
    private let autoScrollBox = NSButton(checkboxWithTitle: String(localized: "Auto-scroll"), target: nil, action: nil)
    private var lastPreview = Date.distantPast
    private var finished = false

    /// `screenFrame`: the area, Cocoa coordinates, on `displayID`.
    static func start(displayID: CGDirectDisplayID, screenFrame: CGRect, scale: CGFloat, paste: PasteRequest?) {
        guard current == nil else { return }
        let session = ScrollingCaptureSession(displayID: displayID, screenFrame: screenFrame, scale: scale, paste: paste)
        current = session
        session.show()
        session.run()
    }

    private init(displayID: CGDirectDisplayID, screenFrame: CGRect, scale: CGFloat, paste: PasteRequest?) {
        self.displayID = displayID
        self.screenFrame = screenFrame.integral
        self.scale = scale
        self.paste = paste
        super.init()
    }

    // MARK: - Windows

    private func show() {
        let outline = NSPanel(contentRect: screenFrame.insetBy(dx: -3, dy: -3), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        outline.level = .floating
        outline.isOpaque = false
        outline.backgroundColor = .clear
        outline.ignoresMouseEvents = true
        outline.hasShadow = false
        outline.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        outline.sharingType = .none
        let frameView = OutlineView(frame: CGRect(origin: .zero, size: outline.frame.size))
        outline.contentView = frameView
        outline.orderFrontRegardless()
        border = outline

        directionControl.segmentCount = 2
        directionControl.setLabel(String(localized: "Vertical"), forSegment: 0)
        directionControl.setLabel(String(localized: "Horizontal"), forSegment: 1)
        directionControl.selectedSegment = 0
        directionControl.target = self
        directionControl.action = #selector(directionChanged)
        autoScrollBox.target = self
        autoScrollBox.action = #selector(autoScrollChanged)
        let done = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneClicked))
        done.keyEquivalent = "\r"
        done.bezelStyle = .rounded
        done.bezelColor = NSColor(AktarColor.signal)
        let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelClicked))
        cancel.bezelStyle = .rounded
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byWordWrapping
        status.maximumNumberOfLines = 3
        status.preferredMaxLayoutWidth = 200
        status.stringValue = String(localized: "Scroll the area slowly. Enter when done, Esc to cancel.")
        preview.imageScaling = .scaleProportionallyDown
        preview.wantsLayer = true
        preview.layer?.borderWidth = 1
        preview.layer?.borderColor = NSColor.separatorColor.cgColor
        preview.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: 200),
            preview.heightAnchor.constraint(equalToConstant: 240),
        ])
        let title = NSTextField(labelWithString: String(localized: "Scroll at a steady pace"))
        title.font = .boldSystemFont(ofSize: 13)
        let buttons = NSStackView(views: [cancel, done])
        let stack = NSStackView(views: [title, directionControl, autoScrollBox, preview, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        let size = stack.fittingSize
        let visible = NSScreen.screens.first { $0.frame.intersects(screenFrame) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? screenFrame
        // Beside the area, where there's room; else inside its corner.
        var origin = CGPoint(x: screenFrame.maxX + 12, y: screenFrame.maxY - size.height)
        if origin.x + size.width > visible.maxX { origin.x = screenFrame.minX - 12 - size.width }
        if origin.x < visible.minX { origin.x = screenFrame.maxX - size.width - 8 }
        origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        let controls = KeyPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.titled, .fullSizeContentView, .utilityWindow], backing: .buffered, defer: false)
        controls.titlebarAppearsTransparent = true
        controls.titleVisibility = .hidden
        controls.level = .floating
        controls.isMovableByWindowBackground = true
        controls.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        controls.hidesOnDeactivate = false
        controls.sharingType = .none
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.state = .active
        effect.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            stack.topAnchor.constraint(equalTo: effect.topAnchor),
            stack.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        controls.contentView = effect
        controls.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)
        controls.makeKeyAndOrderFront(nil)
        panel = controls
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            switch event.keyCode {
            case 53: self.cancel(); return nil
            case 36, 76: self.done(); return nil
            default: return event
            }
        }
    }

    @objc private func directionChanged() {
        let picked: ScrollDirection = directionControl.selectedSegment == 1 ? .horizontal : .vertical
        guard picked != direction else { return }
        direction = picked
        // Frames of the other direction don't stitch with these: start over.
        stitcher = ScrollStitcher()
        kept = [:]
        frameIndex = 0
        preview.image = nil
    }

    @objc private func autoScrollChanged() {
        guard autoScrollBox.state == .on else {
            autoScroll = false
            return
        }
        if !CGPreflightPostEventAccess() {
            autoScrollBox.state = .off
            _ = CGRequestPostEventAccess()
            status.stringValue = String(localized: "Auto-scroll needs Accessibility permission for Aktar in System Settings > Privacy & Security.")
            return
        }
        autoScroll = true
        stillFrames = 0
    }

    @objc private func doneClicked() { done() }
    @objc private func cancelClicked() { cancel() }

    // MARK: - Frames

    private func run() {
        loop = Task { [weak self] in
            guard let self, let source = await self.makeSource() else {
                self?.fail()
                return
            }
            var tick = 0
            while !Task.isCancelled, !self.finished {
                let started = Date()
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: source.filter, configuration: source.configuration) {
                    await self.take(image)
                }
                tick += 1
                if self.autoScroll, tick % 3 == 0 { self.scrollOnce() }
                let elapsed = Date().timeIntervalSince(started)
                try? await Task.sleep(for: .milliseconds(max(10, Int((0.1 - elapsed) * 1000))))
            }
        }
    }

    private struct Source {
        let filter: SCContentFilter
        let configuration: SCStreamConfiguration
    }

    /// The area of the display, without Aktar's own windows.
    private func makeSource() async -> Source? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let bounds = CGDisplayBounds(displayID)
        let mainHeight = NSScreen.screens.first?.frame.height ?? bounds.height
        // Cocoa (bottom left) to the display's points (top left).
        let topLeftY = mainHeight - screenFrame.maxY
        let rect = CGRect(x: screenFrame.minX - bounds.minX, y: topLeftY - bounds.minY, width: screenFrame.width, height: screenFrame.height)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        configuration.width = Int(rect.width * scale)
        configuration.height = Int(rect.height * scale)
        configuration.showsCursor = false
        configuration.captureResolution = .best
        return Source(filter: filter, configuration: configuration)
    }

    private func take(_ raw: CGImage) async {
        guard !finished, let image = CaptureImageIO.normalized(raw) else { return }
        let direction = direction
        guard let frame = await Task.detached(priority: .userInitiated, operation: { Self.grayFrame(image, direction: direction) }).value else { return }
        var stitcher = self.stitcher
        let outcome = await Task.detached(priority: .userInitiated) { () -> (ScrollStitcher, ScrollStitcher.Outcome) in
            let outcome = stitcher.add(frame)
            return (stitcher, outcome)
        }.value
        // The direction changed while this frame was matched: drop it.
        guard direction == self.direction, !finished else { return }
        self.stitcher = outcome.0
        lines = frame.count
        let index = frameIndex
        frameIndex += 1
        switch outcome.1 {
        case .started:
            kept[index] = Kept(image: image, from: 0)
            stillFrames = 0
        case .appended:
            let from = self.stitcher.neededFrom(lines: lines)
            kept[index] = Kept(image: crop(image, from: from) ?? image, from: from)
            stillFrames = 0
        case .skipped:
            stillFrames += 1
            // Auto-scroll at the end of the page: nothing moves any more.
            if autoScroll, stillFrames >= 8, self.stitcher.framesUsed > 1 { done() }
            return
        case .noOverlap:
            stop(note: String(localized: "A frame didn\u{2019}t overlap the one before it (scrolled too fast?). Kept what was stitched until then."))
            return
        case .tooLong:
            stop(note: String(localized: "The capture reached its maximum length of 30,000 pixels."))
            return
        }
        let length = self.stitcher.length
        status.stringValue = String(localized: "\(length) pixels so far. Enter when done, Esc to cancel.")
        if Date().timeIntervalSince(lastPreview) > 0.4 {
            lastPreview = Date()
            // Off the main thread: a long page has many pieces.
            let page = page
            let image = await Task.detached(priority: .userInitiated) { page.compose(scale: 0.2) }.value
            guard direction == self.direction, !finished else { return }
            preview.image = image.map { NSImage(cgImage: $0, size: .zero) }
        }
    }

    /// Lines from `from` on (rows for vertical, columns for horizontal), in
    /// memory of their own: a cropped `CGImage` alone keeps the whole frame
    /// it's from.
    private func crop(_ image: CGImage, from: Int) -> CGImage? {
        guard from > 0 else { return image }
        switch direction {
        case .vertical: return image.cropping(to: CGRect(x: 0, y: from, width: image.width, height: image.height - from)).flatMap(CaptureImageIO.normalized)
        case .horizontal: return image.cropping(to: CGRect(x: from, y: 0, width: image.width - from, height: image.height)).flatMap(CaptureImageIO.normalized)
        }
    }

    /// Grayscale, downscaled across the scroll only.
    nonisolated private static func grayFrame(_ image: CGImage, direction: ScrollDirection) -> GrayFrame? {
        let width = direction == .vertical ? min(image.width, 128) : image.width
        let height = direction == .vertical ? image.height : min(image.height, 128)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return GrayFrame(width: width, height: height, pixels: pixels, direction: direction)
    }

    /// Posts a scroll of about half the area at its centre.
    private func scrollOnce() {
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        let center = CGPoint(x: screenFrame.midX, y: mainHeight - screenFrame.midY)
        let amount = Int32(direction == .vertical ? screenFrame.height * 0.5 : screenFrame.width * 0.5)
        let event = direction == .vertical
            ? CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -amount, wheel2: 0, wheel3: 0)
            : CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -amount, wheel3: 0)
        event?.location = center
        event?.post(tap: .cghidEventTap)
    }

    // MARK: - Putting it together

    /// The page as stitched so far.
    private var page: Page { Page(stitcher: stitcher, kept: kept, lines: lines, direction: direction) }

    private struct Page: Sendable {
        let stitcher: ScrollStitcher
        let kept: [Int: Kept]
        let lines: Int
        let direction: ScrollDirection

        /// The stitched image at `scale` (1 for the result).
        func compose(scale: CGFloat) -> CGImage? {
            let length = stitcher.length
            guard length > 0, let first = kept[stitcher.placements.first?.frame ?? -1]?.image else { return nil }
            let across = direction == .vertical ? first.width : first.height
            let width = direction == .vertical ? across : length
            let height = direction == .vertical ? length : across
            let outWidth = max(1, Int(CGFloat(width) * scale)), outHeight = max(1, Int(CGFloat(height) * scale))
            guard let context = CaptureImageIO.context(width: outWidth, height: outHeight) else { return nil }
            context.interpolationQuality = scale == 1 ? .none : .medium
            context.scaleBy(x: CGFloat(outWidth) / CGFloat(width), y: CGFloat(outHeight) / CGFloat(height))
            for piece in stitcher.pieces(lines: lines) {
                guard let frame = kept[piece.frame] else { continue }
                let from = piece.from - frame.from
                let count = piece.to - piece.from
                guard from >= 0, count > 0 else { continue }
                let source: CGRect
                let target: CGRect
                switch direction {
                case .vertical:
                    source = CGRect(x: 0, y: from, width: frame.image.width, height: count)
                    target = CGRect(x: 0, y: CGFloat(height - piece.at - count), width: CGFloat(frame.image.width), height: CGFloat(count))
                case .horizontal:
                    source = CGRect(x: from, y: 0, width: count, height: frame.image.height)
                    target = CGRect(x: CGFloat(piece.at), y: 0, width: CGFloat(count), height: CGFloat(frame.image.height))
                }
                guard let part = frame.image.cropping(to: source) else { continue }
                context.draw(part, in: target)
            }
            return context.makeImage()
        }
    }

    // MARK: - Ending

    private func stop(note: String) {
        NotificationService.notifyScrollingStopped(reason: note)
        done()
    }

    private func done() {
        guard !finished else { return }
        let (shownPage, frame, pageScale, pastes) = (page, screenFrame, scale, paste)
        close()
        // Off the main thread: up to 30,000 pixels.
        Task { @MainActor in
            let image = await Task.detached(priority: .userInitiated) { shownPage.compose(scale: 1) }.value
            guard let image else {
                NSSound.beep()
                return
            }
            AktarCapture.deliver(AktarCapture.Outcome(image: image, action: .defaultAction, screenFrame: frame, scale: Double(pageScale)), paste: pastes)
        }
    }

    private func cancel() {
        close()
    }

    private func fail() {
        close()
        NSSound.beep()
    }

    private func close() {
        finished = true
        loop?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        border?.orderOut(nil)
        panel?.orderOut(nil)
        border = nil
        panel = nil
        kept = [:]
        Self.current = nil
    }

    /// A titled panel that takes the keyboard (Enter, Esc).
    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    /// The dashed outline around the area.
    private final class OutlineView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(2)
            context.setLineDash(phase: 0, lengths: [6, 4])
            context.stroke(bounds.insetBy(dx: 1, dy: 1))
        }
    }
}
