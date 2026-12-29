import AppKit

/// The editor's canvas: shows the document as it exports (crop, items,
/// backdrop), or the whole image while cropping, and turns mouse and keys
/// into `EditorModel` calls in image pixels. Zoom with Cmd +/-/0 and
/// pinch; scroll to pan.
@MainActor
final class EditorCanvasView: NSView, NSTextViewDelegate {
    let model: EditorModel
    let image: CGImage
    /// Combine's layers, by `src`.
    var layers: [String: CGImage] = [:]
    /// Canvas points per canvas pixel; nil fits the window.
    private(set) var zoom: CGFloat?
    private var pan = CGVector.zero
    /// The last render and what it was made from.
    private var rendered: CGImage?
    private var renderedFor: (document: CaptureDocument, cropping: Bool, scale: CGFloat, skipping: String?)?
    /// The backdrop and shadow, kept between renders.
    private var surround: CaptureRenderer.Surround?
    private var isDragging = false
    private var textView: NSTextView?
    /// Told when the zoom changes, for the zoom label.
    var onZoomChange: ((CGFloat) -> Void)?
    /// Image files dropped on the canvas: Combine (docs/checks-and-extras.md,
    /// part 4).
    var onDropImages: (([URL]) -> Void)?

    init(model: EditorModel, image: CGImage) {
        self.model = model
        self.image = image
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        observe()
    }

    private func droppedImages(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { CaptureImageFiles.isImage($0.lastPathComponent) }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDropImages != nil && !model.isReadOnly && !droppedImages(sender).isEmpty ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedImages(sender)
        guard !urls.isEmpty, let onDropImages else { return false }
        onDropImages(urls)
        return true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Redraws whenever what the model shows changes.
    private func observe() {
        withObservationTracking {
            _ = model.document
            _ = model.tool
            _ = model.selectedID
            _ = model.pendingCrop
            _ = model.editingTextID
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.needsDisplay = true
                self.syncTextEditor()
                self.observe()
            }
        }
    }

    // MARK: - Geometry

    private var isCropping: Bool { model.tool == .crop }

    /// The size of what's shown, in canvas pixels.
    private var canvasSize: CGSize {
        if isCropping { return CGSize(width: model.document.imageWidth, height: model.document.imageHeight) }
        let canvas = model.document.canvas
        return CGSize(width: canvas.width, height: canvas.height)
    }

    /// Image pixel + offset = canvas pixel.
    private var imageOffset: CGVector {
        if isCropping { return .zero }
        let canvas = model.document.canvas
        return CGVector(dx: CGFloat(canvas.contentX) - canvas.content.minX, dy: CGFloat(canvas.contentY) - canvas.content.minY)
    }

    var fitZoom: CGFloat {
        let size = canvasSize
        guard size.width > 0, size.height > 0, bounds.width > 0 else { return 1 }
        return min((bounds.width - 40) / size.width, (bounds.height - 40) / size.height, 1 / max(model.document.imageScale, 1))
    }

    var currentZoom: CGFloat { zoom ?? fitZoom }

    /// Where the canvas's top left corner is in the view.
    private var canvasOrigin: CGPoint {
        let size = canvasSize
        let z = currentZoom
        return CGPoint(x: (bounds.width - size.width * z) / 2 + pan.dx, y: (bounds.height - size.height * z) / 2 + pan.dy)
    }

    func imagePoint(_ viewPoint: CGPoint) -> CGPoint {
        let origin = canvasOrigin, z = currentZoom, offset = imageOffset
        return CGPoint(x: (viewPoint.x - origin.x) / z - offset.dx, y: (viewPoint.y - origin.y) / z - offset.dy)
    }

    func viewPoint(_ imagePoint: CGPoint) -> CGPoint {
        let origin = canvasOrigin, z = currentZoom, offset = imageOffset
        return CGPoint(x: (imagePoint.x + offset.dx) * z + origin.x, y: (imagePoint.y + offset.dy) * z + origin.y)
    }

    func viewRect(_ imageRect: CGRect) -> CGRect {
        let a = viewPoint(imageRect.origin), b = viewPoint(CGPoint(x: imageRect.maxX, y: imageRect.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// A few screen points, in image pixels.
    private var tolerance: Double { 5 / currentZoom }

    // MARK: - Zoom

    func setZoom(_ value: CGFloat?) {
        if let value {
            zoom = min(max(value, 0.05), 8)
        } else {
            zoom = nil
            pan = .zero
        }
        onZoomChange?(currentZoom)
        needsDisplay = true
        syncTextEditor()
    }

    func zoomIn() { setZoom(currentZoom * 1.25) }
    func zoomOut() { setZoom(currentZoom / 1.25) }

    override func magnify(with event: NSEvent) {
        setZoom(currentZoom * (1 + event.magnification))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            setZoom(currentZoom * (event.scrollingDeltaY > 0 ? 1.1 : 1 / 1.1))
            return
        }
        pan.dx += event.scrollingDeltaX
        pan.dy += event.scrollingDeltaY
        needsDisplay = true
        syncTextEditor()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if zoom == nil { onZoomChange?(currentZoom) }
        syncTextEditor()
    }

    // MARK: - Drawing

    private func currentRender(scale: CGFloat) -> CGImage? {
        let skipping = model.editingTextID
        if let rendered, let made = renderedFor, made.document == model.document, made.cropping == isCropping,
           made.scale == scale, made.skipping == skipping {
            return rendered
        }
        var document = model.document
        if isCropping {
            document.crop = nil
            document.backdrop = nil
            document.border = nil
            document.shadow = nil
        }
        rendered = CaptureRenderer.renderView(document, image: image, scale: scale, skipping: skipping, layers: layers, dragging: isDragging, surround: &surround)
        renderedFor = (model.document, isCropping, scale, skipping)
        return rendered
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.underPageBackgroundColor.cgColor)
        context.fill(bounds)
        let size = canvasSize
        let z = currentZoom
        let origin = canvasOrigin
        let frame = CGRect(x: origin.x, y: origin.y, width: size.width * z, height: size.height * z)
        // Rendered at about the screen's resolution, never above the image's.
        let backing = window?.backingScaleFactor ?? 2
        let scale = min(1, max(z * backing, 0.05))
        let quantized = (scale * 20).rounded(.up) / 20
        if let picture = currentRender(scale: min(1, quantized)) {
            context.interpolationQuality = z * backing > 1.5 ? .none : .high
            CaptureRenderer.drawFlipped(picture, in: frame, context: context)
        }
        if isCropping {
            drawCrop(context: context, frame: frame)
        }
        drawSelection(context: context)
    }

    private func drawCrop(context: CGContext, frame: CGRect) {
        guard let crop = model.pendingCrop ?? model.document.crop else { return }
        let area = viewRect(crop)
        let path = CGMutablePath()
        path.addRect(frame)
        path.addRect(area)
        context.addPath(path)
        context.setFillColor(CGColor(gray: 0, alpha: 0.5))
        context.fillPath(using: .evenOdd)
        context.setStrokeColor(CGColor(gray: 1, alpha: 1))
        context.setLineWidth(1)
        context.stroke(area)
        let label = "\(Int(crop.width)) \u{00D7} \(Int(crop.height))"
        NSAttributedString(string: label, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white])
            .draw(at: CGPoint(x: area.minX + 4, y: area.minY + 4))
    }

    private func drawSelection(context: CGContext) {
        guard let item = model.selectedItem, model.editingTextID == nil else { return }
        let textSize = item.kind == .text ? CaptureRenderer.textSize(item) : .zero
        let box = viewRect(item.bounds(textSize: textSize)).insetBy(dx: -4, dy: -4)
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(1)
        context.setLineDash(phase: 0, lengths: [4, 3])
        context.stroke(box)
        context.setLineDash(phase: 0, lengths: [])
        for (_, point) in model.handles() {
            let p = viewPoint(point)
            let handle = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(handle)
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.stroke(handle)
        }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        if model.editingTextID != nil { commitText() }
        window?.makeFirstResponder(self)
        let point = imagePoint(convert(event.locationInWindow, from: nil))
        model.pointerDown(at: point, shift: event.modifierFlags.contains(.shift), tolerance: tolerance, clickCount: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        isDragging = true
        model.pointerDragged(to: imagePoint(convert(event.locationInWindow, from: nil)), shift: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        model.pointerUp()
        guard isDragging else { return }
        isDragging = false
        // A blurred backdrop follows what was drawn once it's let go.
        if surround?.isExact(for: model.document, skipping: model.editingTextID) == false {
            rendered = nil
            needsDisplay = true
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: model.tool == .select ? .arrow : model.tool == .text ? .iBeam : .crosshair)
    }

    // MARK: - Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch event.keyCode {
        case 51, 117: // Delete, Forward Delete
            model.deleteSelected()
            return
        case 53: // Esc
            if model.tool == .crop, model.document.crop != nil {
                model.tool = .select
            } else {
                model.selectedID = nil
            }
            return
        case 123, 124, 125, 126:
            nudgeSelection(event.keyCode, big: flags.contains(.shift))
            return
        default:
            break
        }
        if flags.isEmpty, let character = event.charactersIgnoringModifiers?.first, let tool = EditorTool.forKey(character) {
            model.tool = tool
            window?.invalidateCursorRects(for: self)
            return
        }
        super.keyDown(with: event)
    }

    private func nudgeSelection(_ keyCode: UInt16, big: Bool) {
        guard let id = model.selectedID else { return }
        let step: CGFloat = big ? 10 : 1
        let delta: CGVector = switch keyCode {
        case 123: CGVector(dx: -step, dy: 0)
        case 124: CGVector(dx: step, dy: 0)
        case 125: CGVector(dx: 0, dy: step)
        default: CGVector(dx: 0, dy: -step)
        }
        model.perform(coalescing: "nudge.\(id)") { document in
            guard let index = document.items.firstIndex(where: { $0.id == id }) else { return }
            document.items[index] = document.items[index].moved(by: delta)
        }
    }

    // MARK: - Text

    /// An NSTextView over the text being typed, at its place and size.
    private func syncTextEditor() {
        guard let id = model.editingTextID, let item = model.document.items.first(where: { $0.id == id }) else {
            if let textView {
                textView.removeFromSuperview()
                self.textView = nil
                window?.makeFirstResponder(self)
            }
            return
        }
        let z = currentZoom
        let padding = CaptureRenderer.textPadding(item) * z
        let origin = viewPoint(CGPoint(x: item.number("x") ?? 0, y: item.number("y") ?? 0))
        let size = CaptureRenderer.textSize(item)
        // Split up for Xcode 26.3's type checker ("ambiguous use of operator '+'").
        let textHeight: CGFloat = (size.height - 2 * CaptureRenderer.textPadding(item)) * z
        let width: CGFloat = max(size.width * z, 120)
        let height: CGFloat = max(textHeight, 20) + 4
        let frame = CGRect(x: origin.x + padding, y: origin.y + padding, width: width, height: height)
        let view: NSTextView
        if let textView {
            view = textView
        } else {
            view = NSTextView(frame: frame)
            view.isRichText = false
            view.drawsBackground = true
            view.textContainerInset = .zero
            view.textContainer?.lineFragmentPadding = 0
            view.isHorizontallyResizable = true
            view.isVerticallyResizable = true
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = CGSize(width: 100_000, height: 100_000)
            view.allowsUndo = true
            view.string = item.text
            view.delegate = self
            addSubview(view)
            textView = view
            window?.makeFirstResponder(view)
        }
        view.frame = frame
        view.font = NSFont.systemFont(ofSize: item.fontSize * z, weight: .semibold)
        view.textColor = CaptureColor.nsColor(item.color) ?? .white
        view.insertionPointColor = view.textColor ?? .white
        view.backgroundColor = CaptureColor.nsColor(item.background) ?? NSColor(white: 0.5, alpha: 0.25)
    }

    func textDidEndEditing(_ notification: Notification) {
        commitText()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Esc ends typing; Return makes a new line.
        if selector == #selector(cancelOperation(_:)) {
            commitText()
            return true
        }
        return false
    }

    func textDidChange(_ notification: Notification) {
        guard let textView, let id = model.editingTextID,
              let item = model.document.items.first(where: { $0.id == id }) else { return }
        // Grows with the text (the model gets it when typing ends).
        var measure = item
        measure.text = textView.string
        let size = CaptureRenderer.textSize(measure)
        textView.frame.size = CGSize(width: max(size.width * currentZoom, 120), height: max((size.height - 2 * CaptureRenderer.textPadding(item)) * currentZoom, 20) + 4)
    }

    /// Typing ends: the text becomes one change in the document.
    func commitText() {
        guard let id = model.editingTextID, let textView else { return }
        let text = textView.string
        if model.document.items.first(where: { $0.id == id })?.text != text {
            model.setText(text, for: id)
        }
        model.endTextEditing()
    }
}
