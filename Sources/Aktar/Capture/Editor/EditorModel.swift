import CoreGraphics
import Foundation
import Observation

/// The editor's tools, with their keys (docs/capture-editor.md, "Editor").
enum EditorTool: String, CaseIterable, Identifiable, Sendable {
    case select, arrow, line, rect, ellipse, pen, text, highlight, step, blur, pixelate, crop, stamp

    var id: String { rawValue }

    var key: Character {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .line: "l"
        case .rect: "r"
        case .ellipse: "o"
        case .pen: "p"
        case .text: "t"
        case .highlight: "h"
        case .step: "n"
        case .blur: "b"
        case .pixelate: "x"
        case .crop: "c"
        case .stamp: "s"
        }
    }

    static func forKey(_ key: Character) -> EditorTool? {
        allCases.first { $0.key == Character(key.lowercased()) }
    }

    var systemImage: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .pen: "pencil.tip"
        case .text: "textformat"
        case .highlight: "highlighter"
        case .step: "1.circle"
        case .blur: "drop"
        case .pixelate: "checkerboard.rectangle"
        case .crop: "crop"
        case .stamp: "face.smiling"
        }
    }

    var title: String {
        switch self {
        case .select: String(localized: "Select")
        case .arrow: String(localized: "Arrow")
        case .line: String(localized: "Line")
        case .rect: String(localized: "Rectangle")
        case .ellipse: String(localized: "Ellipse")
        case .pen: String(localized: "Pen")
        case .text: String(localized: "Text")
        case .highlight: String(localized: "Highlighter")
        case .step: String(localized: "Step")
        case .blur: String(localized: "Blur")
        case .pixelate: String(localized: "Pixelate")
        case .crop: String(localized: "Crop")
        case .stamp: String(localized: "Stamp")
        }
    }

    /// The item kind the tool draws.
    var itemKind: CaptureItem.Kind? {
        switch self {
        case .select, .crop: nil
        case .arrow: .arrow
        case .line: .line
        case .rect: .rect
        case .ellipse: .ellipse
        case .pen: .pen
        case .text: .text
        case .highlight: .highlight
        case .step: .step
        case .blur: .blur
        case .pixelate: .pixelate
        case .stamp: .stamp
        }
    }
}

/// What a new item gets: colour, width, fill, font size.
struct EditorStyle: Equatable, Sendable {
    var color = CaptureColor.defaultColor
    var width: Double = 4
    /// Rectangles and ellipses: filled with the colour.
    var filled = false
    var fontSize: Double = 32
    /// Text gets a box in the colour, the text white or black on it.
    var textBackground = true
    var stamp = "check"
}

/// The editor's state: the document, undo and redo, the tool and the
/// pointer gestures, in image pixels. No AppKit, so the tests drive it.
@MainActor
@Observable
final class EditorModel {
    private(set) var document: CaptureDocument
    /// The last saved state; `hasChanges` compares with it.
    private(set) var savedDocument: CaptureDocument
    private var undoStack: [CaptureDocument] = []
    private var redoStack: [CaptureDocument] = []
    /// The document as it was when a drag began.
    private var interactionStart: CaptureDocument?

    var tool: EditorTool = .arrow {
        didSet { if tool != .select { selectedID = nil } }
    }
    var style = EditorStyle()
    var selectedID: String?
    /// A text item being typed into.
    var editingTextID: String?

    /// Measures a text item (the renderer's font metrics); tests can
    /// leave the default.
    @ObservationIgnored var measureText: (CaptureItem) -> CGSize = { item in
        CGSize(width: Double(max(item.text.count, 1)) * item.fontSize * 0.6, height: item.fontSize * 1.3)
    }

    init(document: CaptureDocument) {
        self.document = document
        savedDocument = document
    }

    var isReadOnly: Bool { document.isReadOnly }
    var hasChanges: Bool { document != savedDocument }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var selectedItem: CaptureItem? {
        guard let selectedID else { return nil }
        return document.items.first { $0.id == selectedID }
    }

    // MARK: - Changes

    /// One undoable change. Changes with the same `coalescing` key in a
    /// row (a slider being dragged) are one undo step.
    func perform(coalescing key: String? = nil, _ change: (inout CaptureDocument) -> Void) {
        guard !isReadOnly else { return }
        var next = document
        change(&next)
        guard next != document else { return }
        if key == nil || key != lastCoalescingKey || undoStack.isEmpty {
            undoStack.append(document)
        }
        lastCoalescingKey = key
        redoStack.removeAll()
        document = next
    }

    @ObservationIgnored private var lastCoalescingKey: String?

    func undo() {
        lastCoalescingKey = nil
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(document)
        document = previous
        dropStaleSelection()
    }

    func redo() {
        lastCoalescingKey = nil
        guard let next = redoStack.popLast() else { return }
        undoStack.append(document)
        document = next
        dropStaleSelection()
    }

    /// After saving: no changes until the next edit.
    func markSaved(_ saved: CaptureDocument) {
        document = saved
        savedDocument = saved
    }

    private func dropStaleSelection() {
        if let selectedID, !document.items.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
        if let editingTextID, !document.items.contains(where: { $0.id == editingTextID }) { self.editingTextID = nil }
    }

    /// A live change during a drag; it becomes one undo step at the end.
    private func live(_ change: (inout CaptureDocument) -> Void) {
        if interactionStart == nil { interactionStart = document }
        change(&document)
    }

    private func endInteraction() {
        guard let start = interactionStart else { return }
        interactionStart = nil
        lastCoalescingKey = nil
        if start != document {
            undoStack.append(start)
            redoStack.removeAll()
        }
    }

    private func update(_ id: String, _ change: @escaping (inout CaptureItem) -> Void) -> (inout CaptureDocument) -> Void {
        { document in
            guard let index = document.items.firstIndex(where: { $0.id == id }) else { return }
            change(&document.items[index])
        }
    }

    // MARK: - Item commands

    func deleteSelected() {
        guard let id = selectedID else { return }
        perform { $0.removeItems(ids: [id]) }
        selectedID = nil
    }

    /// Cmd+D: a copy 20 px down and right, selected.
    func duplicateSelected() {
        guard let item = selectedItem, let kind = item.kind else { return }
        var copy = item.moved(by: CGVector(dx: 20, dy: 20))
        let id = document.newItemID(for: kind)
        copy.fields["id"] = .string(id)
        perform { document in
            let index = document.items.firstIndex { $0.id == item.id } ?? document.items.count - 1
            document.items.insert(copy, at: index + 1)
            document.renumberSteps()
        }
        selectedID = id
    }

    func bringToFront() {
        guard let id = selectedID else { return }
        perform { document in
            guard let index = document.items.firstIndex(where: { $0.id == id }) else { return }
            document.items.append(document.items.remove(at: index))
            document.renumberSteps()
        }
    }

    func sendToBack() {
        guard let id = selectedID else { return }
        perform { document in
            guard let index = document.items.firstIndex(where: { $0.id == id }) else { return }
            document.items.insert(document.items.remove(at: index), at: 0)
            document.renumberSteps()
        }
    }

    /// The style bar changed: the selected item follows.
    func applyStyleToSelection() {
        guard let id = selectedID, let item = selectedItem, let kind = item.kind else { return }
        let style = style
        perform(coalescing: "style.\(id)", update(id) { item in
            switch kind {
            case .blur, .pixelate:
                return
            case .stamp:
                item.symbol = style.stamp
                return
            case .text:
                item.color = style.textBackground ? Self.textColor(on: style.color) : style.color
                item.background = style.textBackground ? style.color : nil
                item.fontSize = style.fontSize
                return
            case .step:
                item.color = style.color
                item.size = Self.stepSize(width: style.width)
                return
            default:
                item.color = style.color
            }
            if kind == .rect || kind == .ellipse { item.fill = style.filled ? style.color : nil }
            item.strokeWidth = kind == .highlight ? Self.highlightWidth(width: style.width) : style.width
        })
    }

    func setText(_ text: String, for id: String) {
        perform(update(id) { $0.text = text })
    }

    /// Typing finished: an empty text goes.
    func endTextEditing() {
        guard let id = editingTextID else { return }
        editingTextID = nil
        if let item = document.items.first(where: { $0.id == id }), item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            perform { $0.removeItems(ids: [id]) }
            if selectedID == id { selectedID = nil }
        }
    }

    func setCrop(_ rect: CGRect?) {
        perform { $0.crop = rect }
    }

    /// `coalescing`: a slider being dragged.
    func setBackdrop(_ backdrop: Backdrop?, coalescing: Bool = false) {
        perform(coalescing: coalescing ? "backdrop" : nil) { $0.backdrop = backdrop }
    }

    /// docs/checks-and-extras.md, part 4.
    func setBorder(_ border: CaptureBorder?, coalescing: Bool = false) {
        perform(coalescing: coalescing ? "border" : nil) { $0.border = border }
    }

    func setShadow(_ shadow: CaptureShadow?, coalescing: Bool = false) {
        perform(coalescing: coalescing ? "shadow" : nil) { $0.shadow = shadow }
    }

    // MARK: - Sizes from the style

    static func stepSize(width: Double) -> Double {
        switch width {
        case ..<3: 32
        case ..<6: 40
        default: 56
        }
    }

    static func highlightWidth(width: Double) -> Double { width * 6 }

    static func textColor(on background: String) -> String {
        CaptureColor.contrasting(background) == CGColor(gray: 0, alpha: 1) ? "#000000" : "#FFFFFF"
    }

    // MARK: - Pointer

    enum Gesture: Equatable {
        case none
        case drawing(id: String, start: CGPoint)
        case moving(id: String, last: CGPoint)
        /// Dragging one handle of the selected item.
        case resizing(id: String, handle: Handle)
        case cropping(start: CGPoint)
    }

    enum Handle: Equatable {
        case from, to
        /// A box's corner: 0 top left, 1 top right, 2 bottom right, 3 bottom left.
        case corner(Int)
    }

    private(set) var gesture: Gesture = .none
    /// The crop being dragged out, shown until the mouse is let go.
    private(set) var pendingCrop: CGRect?

    /// The topmost item under `point`.
    func item(at point: CGPoint, tolerance: Double) -> CaptureItem? {
        document.drawnItems.reversed().first { item in
            item.hitTest(point, tolerance: tolerance, textSize: item.kind == .text ? measureText(item) : .zero)
        }
    }

    /// The handles of the selected item, in image pixels.
    func handles() -> [(Handle, CGPoint)] {
        guard let item = selectedItem, let kind = item.kind else { return [] }
        if kind.isSegment, let from = item.point("from"), let to = item.point("to") {
            return [(.from, from), (.to, to)]
        }
        if kind.isBox || kind.isMarker {
            let box = item.bounds()
            return [
                (.corner(0), CGPoint(x: box.minX, y: box.minY)),
                (.corner(1), CGPoint(x: box.maxX, y: box.minY)),
                (.corner(2), CGPoint(x: box.maxX, y: box.maxY)),
                (.corner(3), CGPoint(x: box.minX, y: box.maxY)),
            ]
        }
        return []
    }

    /// `tolerance`: how far off a click may be, in image pixels (a few
    /// screen points at the current zoom).
    /// `clickCount` 2 on a text with Select edits it.
    func pointerDown(at point: CGPoint, shift: Bool, tolerance: Double, clickCount: Int = 1) {
        guard !isReadOnly else { return }
        if editingTextID != nil { endTextEditing() }
        // A new item can only start on the visible image: one started
        // outside it would never show, yet still count (a step there takes
        // number 1 and the visible one becomes 2).
        if tool != .select, tool != .crop, !(document.crop ?? document.imageRect).contains(point) { return }
        switch tool {
        case .select:
            if let handle = handles().first(where: { hypot($0.1.x - point.x, $0.1.y - point.y) <= tolerance * 1.5 }), let id = selectedID {
                gesture = .resizing(id: id, handle: handle.0)
                return
            }
            if let hit = item(at: point, tolerance: tolerance) {
                selectedID = hit.id
                if hit.kind == .text, clickCount >= 2 {
                    editingTextID = hit.id
                    return
                }
                gesture = .moving(id: hit.id, last: point)
            } else {
                selectedID = nil
            }
        case .crop:
            gesture = .cropping(start: point)
            pendingCrop = CGRect(origin: point, size: .zero)
        case .text:
            if let hit = item(at: point, tolerance: tolerance), hit.kind == .text {
                selectedID = hit.id
                editingTextID = hit.id
                return
            }
            let id = document.newItemID(for: .text)
            var item = CaptureItem(id: id, kind: .text)
            item.setNumber("x", point.x)
            item.setNumber("y", point.y - style.fontSize * 0.6)
            item.text = ""
            item.color = style.textBackground ? Self.textColor(on: style.color) : style.color
            item.background = style.textBackground ? style.color : nil
            item.fontSize = style.fontSize
            perform { $0.items.append(item) }
            selectedID = id
            editingTextID = id
        case .step:
            let id = document.newItemID(for: .step)
            var item = CaptureItem(id: id, kind: .step)
            item.center = point
            item.setNumber("number", Double(document.nextStepNumber))
            item.color = style.color
            item.size = Self.stepSize(width: style.width)
            perform { document in
                document.items.append(item)
                document.renumberSteps()
            }
        case .stamp:
            let id = document.newItemID(for: .stamp)
            var item = CaptureItem(id: id, kind: .stamp)
            item.center = point
            item.size = 64
            item.symbol = style.stamp
            perform { $0.items.append(item) }
        case .arrow, .line, .rect, .ellipse, .pen, .highlight, .blur, .pixelate:
            guard let kind = tool.itemKind else { return }
            let id = document.newItemID(for: kind)
            var item = CaptureItem(id: id, kind: kind)
            switch kind {
            case .arrow, .line:
                item.setPoint("from", point)
                item.setPoint("to", point)
                item.color = style.color
                item.strokeWidth = style.width
            case .pen, .highlight:
                item.points = [point]
                item.color = kind == .highlight && style.color == CaptureColor.defaultColor ? "#FFCC00" : style.color
                item.strokeWidth = kind == .highlight ? Self.highlightWidth(width: style.width) : style.width
            case .rect, .ellipse:
                item.box = CGRect(origin: point, size: .zero)
                item.color = style.color
                item.fill = style.filled ? style.color : nil
                item.strokeWidth = style.width
                if kind == .rect { item.cornerRadius = 0 }
            default:
                item.box = CGRect(origin: point, size: .zero)
            }
            live { $0.items.append(item) }
            gesture = .drawing(id: id, start: point)
        }
    }

    func pointerDragged(to point: CGPoint, shift: Bool) {
        switch gesture {
        case .none:
            return
        case .drawing(let id, let start):
            guard let kind = document.items.first(where: { $0.id == id })?.kind else { return }
            live(update(id) { item in
                switch kind {
                case .arrow, .line:
                    item.setPoint("to", shift ? CaptureGeometry.snapped45(from: start, to: point) : point)
                case .pen, .highlight:
                    item.points = item.points + [point]
                default:
                    item.box = CaptureGeometry.box(from: start, to: point, square: shift)
                }
            })
        case .moving(let id, let last):
            let delta = CGVector(dx: point.x - last.x, dy: point.y - last.y)
            live(update(id) { $0 = $0.moved(by: delta) })
            gesture = .moving(id: id, last: point)
        case .resizing(let id, let handle):
            live(update(id) { item in Self.resize(&item, handle: handle, to: point, square: shift) })
        case .cropping(let start):
            pendingCrop = CaptureGeometry.box(from: start, to: point, square: shift).intersection(document.imageRect)
        }
    }

    func pointerUp() {
        defer { gesture = .none }
        switch gesture {
        case .drawing(let id, _):
            if let item = document.items.first(where: { $0.id == id }), let kind = item.kind {
                let tooSmall: Bool
                switch kind {
                case .pen, .highlight:
                    tooSmall = item.points.isEmpty
                    live(update(id) { $0.points = CaptureGeometry.smoothed($0.points) })
                case .arrow, .line:
                    tooSmall = item.bounds().width < 3 && item.bounds().height < 3
                default:
                    tooSmall = item.box.width < 3 || item.box.height < 3
                }
                if tooSmall { live { $0.items.removeAll { $0.id == id } } }
            }
            endInteraction()
        case .moving, .resizing:
            endInteraction()
        case .cropping:
            if let crop = pendingCrop, crop.width >= 8, crop.height >= 8 {
                setCrop(OverlaySelection.integral(crop))
            }
            pendingCrop = nil
        case .none:
            break
        }
    }

    static func resize(_ item: inout CaptureItem, handle: Handle, to point: CGPoint, square: Bool) {
        guard let kind = item.kind else { return }
        switch handle {
        case .from, .to:
            let key = handle == .from ? "from" : "to"
            let other = item.point(handle == .from ? "to" : "from") ?? point
            item.setPoint(key, square ? CaptureGeometry.snapped45(from: other, to: point) : point)
        case .corner(let corner):
            let box = item.bounds()
            let opposite: CGPoint = switch corner {
            case 0: CGPoint(x: box.maxX, y: box.maxY)
            case 1: CGPoint(x: box.minX, y: box.maxY)
            case 2: CGPoint(x: box.minX, y: box.minY)
            default: CGPoint(x: box.maxX, y: box.minY)
            }
            let newBox = CaptureGeometry.box(from: opposite, to: point, square: square || kind.isMarker)
            if kind.isMarker {
                item.size = max(newBox.width, 12)
                item.center = CGPoint(x: newBox.midX, y: newBox.midY)
            } else {
                item.box = newBox
            }
        }
    }
}
