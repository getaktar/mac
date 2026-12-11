import AppKit
import SwiftUI

/// What shows while recording (docs/screen-recording.md, "While
/// recording"): a thin border around the area, a control bar beside it
/// and a menu bar item with a red dot and the time. All of them are
/// Aktar's windows, which the recording leaves out.
@MainActor
final class RecordingControls: NSObject, NSMenuDelegate {
    private weak var session: RecordingSession?
    private let area: CGRect?
    private var border: NSPanel?
    private var bar: NSPanel?
    private var statusItem: NSStatusItem?
    private let model: RecordingBarModel
    /// A line under the bar's buttons (set before `show`).
    var note: String? {
        get { model.note }
        set { model.note = newValue }
    }

    init(session: RecordingSession, area: CGRect?) {
        self.session = session
        self.area = area
        model = RecordingBarModel(session: session)
        super.init()
    }

    func show() {
        if let area { showBorder(around: area) }
        showBar()
        showStatusItem()
        update()
    }

    func update() {
        guard let session else { return }
        model.elapsed = session.elapsed
        model.isPaused = session.state == .paused
        if let button = statusItem?.button {
            button.attributedTitle = NSAttributedString(
                string: " " + RecordingMath.elapsedLabel(session.elapsed),
                attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)]
            )
            button.image = Self.dot(paused: session.state == .paused)
        }
    }

    func close() {
        border?.orderOut(nil)
        bar?.orderOut(nil)
        border = nil
        bar = nil
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
    }

    // MARK: - Border

    private func showBorder(around area: CGRect) {
        let width: CGFloat = 2
        let frame = area.insetBy(dx: -width - 1, dy: -width - 1)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.borderColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        view.layer?.borderWidth = width
        view.layer?.cornerRadius = 2
        panel.contentView = view
        panel.orderFrontRegardless()
        border = panel
    }

    // MARK: - Bar

    private func showBar() {
        let view = RecordingBarView(model: model)
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = hosting
        panel.setFrameOrigin(barOrigin(size: size))
        panel.orderFrontRegardless()
        bar = panel
    }

    /// Under the area, else above it, else inside its bottom; for a window
    /// or a whole display, at the bottom middle of the main display.
    private func barOrigin(size: CGSize) -> CGPoint {
        let screen = area.flatMap { area in NSScreen.screens.first { $0.frame.intersects(area) } } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        guard let area, area.width < visible.width - 40 || area.height < visible.height - 80 else {
            return CGPoint(x: visible.midX - size.width / 2, y: visible.minY + 24)
        }
        var origin = CGPoint(x: area.midX - size.width / 2, y: area.minY - 12 - size.height)
        if origin.y < visible.minY + 8 {
            origin.y = area.maxY + 12
            if origin.y + size.height > visible.maxY - 8 { origin.y = area.minY + 12 }
        }
        origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
        return origin
    }

    // MARK: - Menu bar item

    private func showStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = String(localized: "Aktar is recording the screen")
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let session else { return }
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add(String(localized: "Stop Recording"), #selector(stopAction))
        add(session.state == .paused ? String(localized: "Resume") : String(localized: "Pause"), #selector(pauseAction))
        add(String(localized: "Restart"), #selector(restartAction))
        menu.addItem(.separator())
        add(String(localized: "Cancel Recording"), #selector(cancelAction))
    }

    @objc private func stopAction() { session?.stop() }
    @objc private func pauseAction() { session?.togglePause() }
    @objc private func restartAction() { session?.restart() }
    @objc private func cancelAction() { session?.cancel() }

    private static func dot(paused: Bool) -> NSImage {
        let size = CGSize(width: 10, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            (paused ? NSColor.systemOrange : NSColor.systemRed).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

@MainActor
@Observable
final class RecordingBarModel {
    var elapsed: Double = 0
    var isPaused = false
    var note: String?
    let hasMicrophone: Bool
    var microphoneMuted = false {
        didSet { session?.setMicrophoneMuted(microphoneMuted) }
    }
    weak var session: RecordingSession?

    init(session: RecordingSession) {
        self.session = session
        hasMicrophone = session.options.microphoneID != nil
    }
}

private struct RecordingBarView: View {
    let model: RecordingBarModel

    var body: some View {
        VStack(spacing: 4) {
            buttons
            if let note = model.note {
                Text(verbatim: note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 300)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: model.note == nil ? 20 : 12))
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.isPaused ? Color.orange : Color.red)
                .frame(width: 8, height: 8)
            Text(verbatim: RecordingMath.elapsedLabel(model.elapsed))
                .font(.system(.body, design: .monospaced))
                .frame(minWidth: 44, alignment: .leading)
            Button {
                model.session?.togglePause()
            } label: {
                Image(systemName: model.isPaused ? "play.fill" : "pause.fill")
            }
            .help(model.isPaused ? "Resume" : "Pause")
            if model.hasMicrophone {
                Button {
                    model.microphoneMuted.toggle()
                } label: {
                    Image(systemName: model.microphoneMuted ? "mic.slash.fill" : "mic.fill")
                }
                .help(model.microphoneMuted ? "Turn the Microphone On" : "Turn the Microphone Off")
            }
            Button {
                model.session?.stop()
            } label: {
                Image(systemName: "stop.fill")
            }
            .help("Stop Recording")
            Button {
                model.session?.restart()
            } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .help("Restart")
            Button {
                model.session?.cancel()
            } label: {
                Image(systemName: "xmark")
            }
            .help("Cancel Recording")
        }
        .buttonStyle(.borderless)
    }
}
