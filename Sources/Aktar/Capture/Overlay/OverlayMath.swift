import CoreGraphics
import Foundation

/// The capture overlay's logic, in pixels of the display's still (the
/// pixels that are saved: Retina pixels on the Mac), top left origin.
/// Pure, so the tests drive it with a still of their own
/// (docs/capture-editor.md, "Capture overlay").
struct OverlaySelection: Equatable {
    /// The still's size.
    let bounds: CGRect

    enum Phase: Equatable {
        case idle
        /// Dragging out a new area from `anchor`.
        case creating(anchor: CGPoint)
        /// Dragging the finished area; `grab` is where it was taken,
        /// relative to its origin.
        case moving(grab: CGVector)
        /// An area is there, waiting for an action.
        case selected
    }

    private(set) var phase: Phase = .idle
    /// Whole pixels, inside `bounds`.
    private(set) var rect: CGRect?
    /// Where the last drag event was, for Space-move.
    private var lastPoint: CGPoint?

    /// Smaller than this is a click (on a window), not an area.
    static let minimumSize: CGFloat = 4

    init(size: CGSize) {
        bounds = CGRect(origin: .zero, size: size)
    }

    /// A press: inside the finished area it starts moving it, anywhere
    /// else a new area.
    mutating func mouseDown(at point: CGPoint) {
        let point = clamped(point)
        lastPoint = point
        if phase == .selected, let rect, rect.contains(point) {
            phase = .moving(grab: CGVector(dx: point.x - rect.minX, dy: point.y - rect.minY))
            return
        }
        phase = .creating(anchor: point)
        rect = nil
    }

    /// `square`: Shift held. `moveWhole`: Space held, which moves the area
    /// being drawn instead of growing it.
    mutating func mouseDragged(to point: CGPoint, square: Bool, moveWhole: Bool) {
        let point = clamped(point)
        defer { lastPoint = point }
        switch phase {
        case .creating(let anchor):
            if moveWhole, let lastPoint, let current = rect {
                let delta = CGVector(dx: point.x - lastPoint.x, dy: point.y - lastPoint.y)
                let moved = Self.moved(current, by: delta, within: bounds)
                // The anchor goes along, so letting go of Space carries on
                // from the moved area.
                let shift = CGVector(dx: moved.minX - current.minX, dy: moved.minY - current.minY)
                phase = .creating(anchor: CGPoint(x: anchor.x + shift.dx, y: anchor.y + shift.dy))
                rect = moved
            } else {
                rect = Self.area(from: anchor, to: point, square: square, within: bounds)
            }
        case .moving(let grab):
            guard let current = rect else { return }
            let origin = CGPoint(x: point.x - grab.dx, y: point.y - grab.dy)
            rect = Self.moved(current, by: CGVector(dx: origin.x - current.minX, dy: origin.y - current.minY), within: bounds)
        case .idle, .selected:
            break
        }
    }

    /// True when an area was made (or moved); false for a click.
    @discardableResult
    mutating func mouseUp() -> Bool {
        lastPoint = nil
        switch phase {
        case .creating:
            if let rect, rect.width >= Self.minimumSize, rect.height >= Self.minimumSize {
                phase = .selected
                return true
            }
            rect = nil
            phase = .idle
            return false
        case .moving:
            phase = .selected
            return true
        case .idle, .selected:
            return false
        }
    }

    /// Sets the area outright (R, F, a window), clipped to the still.
    mutating func select(_ area: CGRect) {
        let clipped = Self.integral(area).intersection(bounds)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return }
        rect = clipped
        phase = .selected
    }

    /// Arrow keys: 1 px, or 10 with Shift.
    mutating func nudge(dx: Int, dy: Int, big: Bool) {
        guard let current = rect else { return }
        let step: CGFloat = big ? 10 : 1
        rect = Self.moved(current, by: CGVector(dx: CGFloat(dx) * step, dy: CGFloat(dy) * step), within: bounds)
    }

    mutating func clear() {
        rect = nil
        phase = .idle
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, bounds.minX), bounds.maxX), y: min(max(point.y, bounds.minY), bounds.maxY))
    }

    // MARK: - Geometry

    /// The area between two points, in whole pixels; with `square`, both
    /// sides the shorter of what fits.
    static func area(from anchor: CGPoint, to point: CGPoint, square: Bool, within bounds: CGRect) -> CGRect {
        var dx = point.x - anchor.x, dy = point.y - anchor.y
        if square {
            let room = CGSize(
                width: dx < 0 ? anchor.x - bounds.minX : bounds.maxX - anchor.x,
                height: dy < 0 ? anchor.y - bounds.minY : bounds.maxY - anchor.y
            )
            let side = min(max(abs(dx), abs(dy)), room.width, room.height)
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        let rect = CGRect(x: anchor.x, y: anchor.y, width: dx, height: dy).standardized
        return integral(rect).intersection(bounds)
    }

    /// Moved, but kept whole inside `bounds`.
    static func moved(_ rect: CGRect, by delta: CGVector, within bounds: CGRect) -> CGRect {
        var origin = CGPoint(x: rect.minX + delta.dx.rounded(), y: rect.minY + delta.dy.rounded())
        origin.x = min(max(origin.x, bounds.minX), bounds.maxX - rect.width)
        origin.y = min(max(origin.y, bounds.minY), bounds.maxY - rect.height)
        return CGRect(origin: origin, size: rect.size)
    }

    /// Rounded to whole pixels (the nearest edges).
    static func integral(_ rect: CGRect) -> CGRect {
        let r = rect.standardized
        let minX = r.minX.rounded(), minY = r.minY.rounded()
        return CGRect(x: minX, y: minY, width: r.maxX.rounded() - minX, height: r.maxY.rounded() - minY)
    }
}

// MARK: - Points and pixels

enum OverlayPixels {
    /// A point in the overlay's view (points, top left origin) as a pixel
    /// of the still.
    static func pixel(for point: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(x: (point.x * scale).rounded(.down), y: (point.y * scale).rounded(.down))
    }

    /// A pixel rectangle back in view points.
    static func points(for rect: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: rect.minX / scale, y: rect.minY / scale, width: rect.width / scale, height: rect.height / scale)
    }

    /// A rectangle in view points as whole pixels of the still.
    static func pixels(for rect: CGRect, scale: CGFloat) -> CGRect {
        OverlaySelection.integral(CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale))
    }

    /// "1440 × 900".
    static func sizeLabel(_ rect: CGRect) -> String {
        "\(Int(rect.width)) \u{00D7} \(Int(rect.height))"
    }
}

// MARK: - Ruler

/// M: a line measured in pixels of the still.
struct RulerMeasurement: Equatable {
    let width: Int
    let height: Int
    /// The line's length, to one decimal.
    let length: Double

    init(from start: CGPoint, to end: CGPoint) {
        let dx = abs(end.x.rounded() - start.x.rounded()), dy = abs(end.y.rounded() - start.y.rounded())
        width = Int(dx)
        height = Int(dy)
        length = (hypot(dx, dy) * 10).rounded() / 10
    }

    /// "W 120  H 80  L 144.2".
    var label: String {
        let lengthText = length.rounded() == length ? String(Int(length)) : String(format: "%.1f", length)
        return "W \(width)  H \(height)  L \(lengthText)"
    }
}

// MARK: - Colours of the still

/// The still's pixels, sRGB, for the magnifier and C.
struct PixelSampler {
    let width: Int
    let height: Int
    private let bytes: [UInt8]
    private let bytesPerRow: Int

    init?(image: CGImage) {
        guard let normalized = CaptureImageIO.normalized(image),
              let data = normalized.dataProvider?.data as Data? else { return nil }
        width = normalized.width
        height = normalized.height
        bytesPerRow = normalized.bytesPerRow
        bytes = [UInt8](data)
    }

    struct RGB: Equatable {
        let r: Int, g: Int, b: Int
        var hex: String { CaptureColor.hex(r: r, g: g, b: b) }
    }

    /// The colour at a pixel, nil outside the still. Alpha is ignored (a
    /// screen is opaque).
    func color(x: Int, y: Int) -> RGB? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let offset = y * bytesPerRow + x * 4
        let alpha = Int(bytes[offset + 3])
        guard alpha > 0 else { return RGB(r: 0, g: 0, b: 0) }
        // Premultiplied: undone for a translucent pixel.
        func channel(_ value: UInt8) -> Int { alpha == 255 ? Int(value) : min(255, (Int(value) * 255 + alpha / 2) / alpha) }
        return RGB(r: channel(bytes[offset]), g: channel(bytes[offset + 1]), b: channel(bytes[offset + 2]))
    }

    func color(at point: CGPoint) -> RGB? {
        color(x: Int(point.x.rounded(.down)), y: Int(point.y.rounded(.down)))
    }
}

/// The magnifier: an 11 x 11 grid of the pixels around the cursor, drawn
/// 8 times bigger, the middle one marked.
enum Magnifier {
    static let gridSize = 11
    static let zoom: CGFloat = 8

    /// The pixels shown, row by row from the top left; positions outside
    /// the still are included (drawn empty).
    static func grid(around center: CGPoint) -> [(x: Int, y: Int)] {
        let cx = Int(center.x.rounded(.down)), cy = Int(center.y.rounded(.down))
        let half = gridSize / 2
        var cells: [(Int, Int)] = []
        for dy in -half...half {
            for dx in -half...half { cells.append((cx + dx, cy + dy)) }
        }
        return cells
    }

    /// Where the magnifier goes: below right of the cursor, flipped to the
    /// other side near an edge. All in view points.
    static func frame(cursor: CGPoint, size: CGSize, in bounds: CGRect, offset: CGFloat = 20) -> CGRect {
        var x = cursor.x + offset, y = cursor.y + offset
        if x + size.width > bounds.maxX { x = cursor.x - offset - size.width }
        if y + size.height > bounds.maxY { y = cursor.y - offset - size.height }
        return CGRect(x: max(x, bounds.minX), y: max(y, bounds.minY), width: size.width, height: size.height)
    }
}

// MARK: - Windows

/// A window on the display, in pixels of its still, front to back.
struct OverlayWindow: Equatable {
    let id: CGWindowID
    let frame: CGRect
}

enum WindowPick {
    /// The frontmost window under `point`.
    static func window(at point: CGPoint, in windows: [OverlayWindow]) -> OverlayWindow? {
        windows.first { $0.frame.contains(point) }
    }

    /// A window's frame (global points, top left origin of the main
    /// display, as CGWindowList gives it) in pixels of a display whose
    /// frame in those coordinates is `display`.
    static func pixels(of frame: CGRect, display: CGRect, scale: CGFloat) -> CGRect {
        OverlayPixels.pixels(for: frame.offsetBy(dx: -display.minX, dy: -display.minY), scale: scale)
    }
}

// MARK: - R: the last area

/// The last area taken, so R takes it again on the same display.
struct LastCaptureArea: Codable, Equatable {
    /// The display's identity (its UUID where macOS has one).
    let display: String
    /// Pixels of that display's still.
    let rect: CGRect

    static let key = "captureLastArea"

    static func load(from defaults: UserDefaults = .standard) -> LastCaptureArea? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(LastCaptureArea.self, from: data)
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// The area on that display, if it's still there and the area still
    /// fits (a resolution change can shrink it): clipped, nil when nothing
    /// of it is left.
    func area(onDisplays displays: [String: CGSize]) -> (display: String, rect: CGRect)? {
        guard let size = displays[display] else { return nil }
        let clipped = rect.intersection(CGRect(origin: .zero, size: size))
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return (display, clipped)
    }
}
