import AppKit
import SwiftUI

/// Pin (docs/capture-editor.md, "Pin", AKT-59): the image in a borderless,
/// always-on-top window, at its place on screen (or centred), at 100%
/// (points). Drag to move, scroll or pinch to scale, Option+scroll for
/// opacity (20 to 100%), double-click to edit, Esc or the hover close
/// button to close. Several at once.
@MainActor
final class PinWindowController: NSObject, NSWindowDelegate {
    private static var pins: [PinWindowController] = []

    let panel: PinPanel
    let captureID: UUID?
    private let image: CGImage
    /// The image's size at 100%.
    private let baseSize: CGSize
    private var zoom: CGFloat = 1

    /// `frame`: where it goes, Cocoa coordinates; nil centres it.
    static func show(image: CGImage, captureID: UUID?, scale: Double, at frame: CGRect?) {
        let controller = PinWindowController(image: image, captureID: captureID, scale: max(scale, 1), at: frame)
        pins.append(controller)
        controller.panel.orderFrontRegardless()
        controller.panel.makeKey()
    }

    private init(image: CGImage, captureID: UUID?, scale: Double, at frame: CGRect?) {
        self.image = image
        self.captureID = captureID
        let base = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        baseSize = base
        var rect = frame.map { CGRect(origin: $0.origin, size: base) } ?? CGRect(origin: .zero, size: base)
        if frame == nil, let visible = NSScreen.main?.visibleFrame {
            // Centred, and no bigger than the screen.
            let fit = min(1, visible.width * 0.9 / base.width, visible.height * 0.9 / base.height)
            rect.size = CGSize(width: base.width * fit, height: base.height * fit)
            rect.origin = CGPoint(x: visible.midX - rect.width / 2, y: visible.midY - rect.height / 2)
        }
        panel = PinPanel(contentRect: rect)
        super.init()
        zoom = rect.width / baseSize.width
        let view = PinView(image: image, controller: self)
        panel.contentView = view
        panel.delegate = self
    }

    // MARK: - Scale and opacity

    func scale(by factor: CGFloat, around point: CGPoint? = nil) {
        let newZoom = min(max(zoom * factor, 0.1), 4)
        guard newZoom != zoom else { return }
        let old = panel.frame
        let size = CGSize(width: baseSize.width * newZoom, height: baseSize.height * newZoom)
        // Kept under the cursor (or the centre).
        let anchor = point ?? CGPoint(x: old.width / 2, y: old.height / 2)
        let fx = anchor.x / old.width, fy = anchor.y / old.height
        let origin = CGPoint(x: old.minX + anchor.x - size.width * fx, y: old.minY + anchor.y - size.height * fy)
        zoom = newZoom
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
    }

    func changeOpacity(by delta: CGFloat) {
        setOpacity(panel.alphaValue + delta)
    }

    func setOpacity(_ value: CGFloat) {
        panel.alphaValue = min(max(value, 0.2), 1)
        (panel.contentView as? PinView)?.opacityChanged(panel.alphaValue)
    }

    // MARK: - Actions

    func copyImage() { CaptureCenter.copy(image) }

    func upload() {
        if let captureID {
            CaptureCenter.shared.upload(captureID)
        } else if let center = CaptureCenter.shared.add(image, scale: Double(image.width) / Double(baseSize.width)) {
            CaptureCenter.shared.upload(center.id)
        }
    }

    func edit() {
        guard let captureID else { return }
        CaptureCenter.shared.edit(captureID)
        close()
    }

    func saveAs() {
        CaptureCenter.saveAs(image, suggestedName: CaptureImageFiles.filename(for: .now))
    }

    func close() {
        panel.orderOut(nil)
        Self.pins.removeAll { $0 === self }
    }

    var menu: NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector) {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        item(String(localized: "Copy"), #selector(menuCopy))
        item(String(localized: "Upload"), #selector(menuUpload))
        if captureID != nil { item(String(localized: "Edit"), #selector(menuEdit)) }
        item(String(localized: "Save As\u{2026}"), #selector(menuSaveAs))
        menu.addItem(.separator())
        item(String(localized: "Close"), #selector(menuClose))
        return menu
    }

    @objc private func menuCopy() { copyImage() }
    @objc private func menuUpload() { upload() }
    @objc private func menuEdit() { edit() }
    @objc private func menuSaveAs() { saveAs() }
    @objc private func menuClose() { close() }
}

final class PinPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        level = .floating
        isMovableByWindowBackground = true
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
}

/// Shared with the hover bar so Option+scroll moves its slider too.
@MainActor
@Observable
final class PinBarModel {
    var opacity: Double = 1
    var showsSlider = true
}

/// The bar along the top on hover: Opacity, Upload, Copy, Close.
private struct PinHoverBar: View {
    @Bindable var model: PinBarModel
    let controller: PinWindowController?

    var body: some View {
        HStack(spacing: 12) {
            if model.showsSlider {
                Text("Opacity")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.9))
                Slider(value: Binding(get: { model.opacity }, set: { controller?.setOpacity($0) }), in: 0.2...1)
                    .controlSize(.mini)
                    .frame(width: 80)
            }
            barButton("arrow.up", help: "Upload") { controller?.upload() }
            barButton("doc.on.doc", help: "Copy") { controller?.copyImage() }
            barButton("xmark", help: "Close") { controller?.close() }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color(white: 0.12).opacity(0.92), in: RoundedRectangle(cornerRadius: 9))
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    private func barButton(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// The pinned image with its hover bar.
@MainActor
final class PinView: NSView {
    private let image: CGImage
    private weak var controller: PinWindowController?
    private let barModel = PinBarModel()
    private let bar: NSHostingView<PinHoverBar>
    private var hovering = false {
        didSet { layoutBar() }
    }

    init(image: CGImage, controller: PinWindowController) {
        self.image = image
        self.controller = controller
        bar = NSHostingView(rootView: PinHoverBar(model: barModel, controller: controller))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.contents = image
        layer?.contentsGravity = .resize
        layer?.borderColor = NSColor.white.withAlphaComponent(0.4).cgColor
        layer?.borderWidth = 0.5
        bar.isHidden = true
        addSubview(bar)
    }

    func opacityChanged(_ value: CGFloat) {
        barModel.opacity = Double(value)
    }

    override func layout() {
        super.layout()
        layoutBar()
    }

    /// Top right, 8 pt in; without the slider when the pin is narrow,
    /// hidden when even that doesn't fit.
    private func layoutBar() {
        barModel.showsSlider = bounds.width >= 300
        let size = bar.fittingSize
        bar.frame = CGRect(x: bounds.width - size.width - 8, y: 8, width: size.width, height: size.height)
        bar.isHidden = !hovering || size.width + 16 > bounds.width || size.height + 16 > bounds.height
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            controller?.edit()
            return
        }
        window?.makeKey()
        window?.performDrag(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        if event.modifierFlags.contains(.option) {
            controller?.changeOpacity(by: delta)
        } else {
            let point = convert(event.locationInWindow, from: nil)
            controller?.scale(by: 1 + delta, around: CGPoint(x: point.x, y: bounds.height - point.y))
        }
    }

    override func magnify(with event: NSEvent) {
        controller?.scale(by: 1 + event.magnification)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            controller?.close()
        } else if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c" {
            controller?.copyImage()
        } else {
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.menu
    }
}
