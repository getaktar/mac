import CoreGraphics
import Foundation

/// The editor's document, `document.json` in a capture's folder
/// (docs/capture-editor.md, "Document format"). The same on every platform,
/// checked with the shared vectors in docs/capture-editor-vectors.json.
///
/// Everything is kept as JSON values (`SyncJSON`), with typed accessors on
/// top, so whatever a newer version wrote (an item type or a key this one
/// doesn't know) is written back as it was.
struct CaptureDocument: Equatable, Sendable {
    static let format = "aktar-capture"
    static let currentVersion = 1

    /// Top-level keys other than `items`, as they were read.
    var fields: [String: SyncJSON]
    var items: [CaptureItem]

    /// A new document for an image of `width` x `height` pixels.
    init(width: Int, height: Int, scale: Double, now: Date = .now) {
        let stamp = SyncJSON.string(Self.timestamp(now))
        fields = [
            "format": .string(Self.format),
            "version": .int(Int64(Self.currentVersion)),
            "image": .object(["width": .int(Int64(width)), "height": .int(Int64(height)), "scale": Self.number(scale)]),
            "crop": .null,
            "backdrop": .null,
            "createdAt": stamp,
            "updatedAt": stamp,
        ]
        items = []
    }

    // MARK: - Reading and writing

    enum ReadError: Error, Equatable {
        case notJSON
        case notADocument
    }

    /// Reads `document.json`. A version above 1 still reads (the editor
    /// opens it read-only); anything without the format marker doesn't.
    static func parse(_ data: Data) throws -> CaptureDocument {
        guard let json = SyncJSON.parse(data) else { throw ReadError.notJSON }
        return try CaptureDocument(json: json)
    }

    init(json: SyncJSON) throws {
        guard var object = json.objectValue, object["format"]?.stringValue == Self.format,
              let image = object["image"]?.objectValue,
              image["width"]?.numberValue != nil, image["height"]?.numberValue != nil else { throw ReadError.notADocument }
        let rawItems = object.removeValue(forKey: "items")?.arrayValue ?? []
        fields = object
        // An entry that isn't an object can't be drawn or edited, but is
        // still kept (as an item of no known type).
        items = rawItems.map { CaptureItem(json: $0) }
    }

    var json: SyncJSON {
        var object = fields
        object["items"] = .array(items.map(\.json))
        return .object(object)
    }

    /// Compact JSON, keys sorted, so the same document gives the same bytes.
    func data() -> Data {
        json.canonicalData
    }

    // MARK: - Fields

    var version: Int { Int(fields["version"]?.intValue ?? 1) }

    /// A document from a newer version: shown, never saved over.
    var isReadOnly: Bool { version > Self.currentVersion }

    var imageWidth: Double { fields["image"]?["width"]?.numberValue ?? 0 }
    var imageHeight: Double { fields["image"]?["height"]?.numberValue ?? 0 }
    var imageScale: Double { fields["image"]?["scale"]?.numberValue ?? 1 }

    var imageRect: CGRect { CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight) }

    /// Nil when the whole image is used.
    var crop: CGRect? {
        get { fields["crop"].flatMap(Self.rect) }
        set {
            if let newValue {
                let clipped = newValue.standardized.intersection(imageRect)
                fields["crop"] = clipped.isNull || clipped.isEmpty || clipped == imageRect ? .null : Self.rectValue(clipped)
            } else {
                fields["crop"] = .null
            }
        }
    }

    var backdrop: Backdrop? {
        get { fields["backdrop"]?.objectValue.map(Backdrop.init(fields:)) }
        set { fields["backdrop"] = newValue.map { .object($0.fields) } ?? .null }
    }

    /// A border around the content (docs/checks-and-extras.md, part 4).
    /// Absent unless set, as the desktop app writes it.
    var border: CaptureBorder? {
        get { fields["border"]?.objectValue.map(CaptureBorder.init(fields:)) }
        set {
            if let newValue { fields["border"] = .object(newValue.fields) } else { fields.removeValue(forKey: "border") }
        }
    }

    /// A drop shadow without a backdrop (a backdrop has its own; this one
    /// isn't drawn then).
    var shadow: CaptureShadow? {
        get { fields["shadow"]?.objectValue.map(CaptureShadow.init(fields:)) }
        set {
            if let newValue { fields["shadow"] = .object(newValue.fields) } else { fields.removeValue(forKey: "shadow") }
        }
    }

    /// The layer files of `image` items (Combine): `layers/<name>`.
    var layerSources: [String] {
        items.filter { $0.kind == .image }.map { $0.string("src") ?? "" }.filter(Self.isLayerSource)
    }

    /// A layer's `src`: `layers/` and a plain file name, so it never points
    /// out of the capture's folder.
    static func isLayerSource(_ src: String) -> Bool {
        guard src.hasPrefix("layers/") else { return false }
        let name = src.dropFirst("layers/".count)
        return !name.isEmpty && name.count <= 64 && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }

    var updatedAt: String? { fields["updatedAt"]?.stringValue }

    mutating func touch(_ now: Date = .now) {
        fields["updatedAt"] = .string(Self.timestamp(now))
    }

    // MARK: - Items

    /// The items drawn, in order: unknown types are skipped.
    var drawnItems: [CaptureItem] { items.filter { $0.kind != nil } }

    /// After an item was deleted (or added, or moved): steps numbered 1,
    /// 2, 3... in array order.
    mutating func renumberSteps() {
        var next = 1
        for index in items.indices where items[index].kind == .step {
            items[index].setNumber("number", Double(next))
            next += 1
        }
    }

    /// Removes the items and numbers the remaining steps again.
    mutating func removeItems(ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
        renumberSteps()
    }

    /// The next step's number.
    var nextStepNumber: Int {
        items.filter { $0.kind == .step }.count + 1
    }

    /// An id no item has yet: the type's letter and a number ("a3").
    func newItemID(for kind: CaptureItem.Kind) -> String {
        let taken = Set(items.map(\.id))
        let prefix = kind.idPrefix
        var number = 1
        while taken.contains("\(prefix)\(number)") { number += 1 }
        return "\(prefix)\(number)"
    }

    // MARK: - Export canvas

    /// What the export is: the content (the crop, or the whole image) and,
    /// with a backdrop, the bigger canvas it sits in.
    struct Canvas: Equatable {
        var width: Int
        var height: Int
        var contentX: Int
        var contentY: Int
        /// The part of the image that's shown, in image pixels.
        var content: CGRect
        /// An outside border's width: the frame around the content.
        var outsideBorder: Int = 0
    }

    var canvas: Canvas { Self.canvas(content: crop ?? imageRect, backdrop: backdrop, border: border, shadow: shadow) }

    /// docs/capture-editor-vectors.json, "notes": the canvas is the content,
    /// grown by the padding on every side, then grown along one side to the
    /// aspect ratio; round(x) = floor(x + 0.5); the content is centred,
    /// floored.
    ///
    /// docs/checks-and-extras.md, part 4: an outside border makes the
    /// content (the frame) 2 x its width bigger, the image inside it;
    /// without a backdrop, a shadow adds its margins around the frame.
    /// `contentX`, `contentY` is where the image itself sits.
    static func canvas(content: CGRect, backdrop: Backdrop?, border: CaptureBorder? = nil, shadow: CaptureShadow? = nil) -> Canvas {
        let outside = border.map { $0.position == .outside ? $0.pixels : 0 } ?? 0
        let contentWidth = Int(content.width.rounded()) + 2 * outside
        let contentHeight = Int(content.height.rounded()) + 2 * outside
        guard let backdrop else {
            let margins = shadow?.margins ?? (left: 0, top: 0, right: 0, bottom: 0)
            return Canvas(width: contentWidth + margins.left + margins.right, height: contentHeight + margins.top + margins.bottom,
                          contentX: margins.left + outside, contentY: margins.top + outside, content: content, outsideBorder: outside)
        }
        let padding = backdrop.padding
        var width = contentWidth + 2 * padding
        var height = contentHeight + 2 * padding
        if let ratio = backdrop.aspect.ratio, width > 0, height > 0 {
            let current = Double(width) / Double(height)
            if current < ratio {
                width = Int((Double(height) * ratio + 0.5).rounded(.down))
            } else if current > ratio {
                height = Int((Double(width) / ratio + 0.5).rounded(.down))
            }
        }
        let x = Int((Double(width - contentWidth) / 2).rounded(.down)) + outside
        let y = Int((Double(height - contentHeight) / 2).rounded(.down)) + outside
        return Canvas(width: width, height: height, contentX: x, contentY: y, content: content, outsideBorder: outside)
    }

    // MARK: - Helpers

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// Whole numbers are written as integers.
    static func number(_ value: Double) -> SyncJSON {
        if value.rounded() == value, abs(value) < 9e15 { return .int(Int64(value)) }
        return .double(value)
    }

    static func rect(_ value: SyncJSON) -> CGRect? {
        guard let x = value["x"]?.numberValue, let y = value["y"]?.numberValue,
              let width = value["width"]?.numberValue, let height = value["height"]?.numberValue else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func rectValue(_ rect: CGRect) -> SyncJSON {
        .object(["x": number(rect.minX), "y": number(rect.minY), "width": number(rect.width), "height": number(rect.height)])
    }
}

// MARK: - Border and shadow

/// `{ "width": 8, "color": "#000000", "position": "inside"|"outside",
/// "cornerRadius": 0 }` (docs/checks-and-extras.md, part 4). With a
/// backdrop, the backdrop's corner radius is used; `cornerRadius` is for a
/// border without one.
struct CaptureBorder: Equatable, Sendable {
    enum Position: String, CaseIterable, Sendable {
        case inside, outside
    }

    static let maxWidth = 40.0

    var fields: [String: SyncJSON]

    init(fields: [String: SyncJSON]) {
        self.fields = fields
    }

    init(width: Double = 8, color: String = "#000000", position: Position = .outside, cornerRadius: Double = 0) {
        fields = [
            "width": CaptureDocument.number(width),
            "color": .string(color),
            "position": .string(position.rawValue),
            "cornerRadius": CaptureDocument.number(cornerRadius),
        ]
    }

    var width: Double {
        get { fields["width"]?.numberValue ?? 8 }
        set { fields["width"] = CaptureDocument.number(min(max(newValue, 1), Self.maxWidth)) }
    }

    /// The width in whole pixels, 1 to 40.
    var pixels: Int { Int((min(max(width, 1), Self.maxWidth) + 0.5).rounded(.down)) }

    var color: String {
        get { fields["color"]?.stringValue ?? "#000000" }
        set { fields["color"] = .string(newValue) }
    }

    var position: Position {
        get { fields["position"]?.stringValue == "outside" ? .outside : .inside }
        set { fields["position"] = .string(newValue.rawValue) }
    }

    /// 0 to 40 px.
    var cornerRadius: Double {
        get { min(max(fields["cornerRadius"]?.numberValue ?? 0, 0), 40) }
        set { fields["cornerRadius"] = CaptureDocument.number(min(max(newValue, 0), 40)) }
    }
}

/// `{ "offsetX": 0, "offsetY": 12, "blur": 40, "opacity": 0.4 }`: the
/// canvas grows by the blur (minus the offset) on each side.
struct CaptureShadow: Equatable, Sendable {
    var fields: [String: SyncJSON]

    init(fields: [String: SyncJSON]) {
        self.fields = fields
    }

    init(offsetX: Double = 0, offsetY: Double = 12, blur: Double = 30, opacity: Double = 0.4) {
        fields = [
            "offsetX": CaptureDocument.number(offsetX),
            "offsetY": CaptureDocument.number(offsetY),
            "blur": CaptureDocument.number(blur),
            "opacity": CaptureDocument.number(opacity),
        ]
    }

    var offsetX: Double {
        get { fields["offsetX"]?.numberValue ?? 0 }
        set { fields["offsetX"] = CaptureDocument.number(newValue.rounded()) }
    }

    var offsetY: Double {
        get { fields["offsetY"]?.numberValue ?? 0 }
        set { fields["offsetY"] = CaptureDocument.number(newValue.rounded()) }
    }

    var blur: Double {
        get { fields["blur"]?.numberValue ?? 0 }
        set { fields["blur"] = CaptureDocument.number(max(newValue, 0).rounded()) }
    }

    var opacity: Double {
        get { min(max(fields["opacity"]?.numberValue ?? 0.4, 0), 1) }
        set { fields["opacity"] = CaptureDocument.number((min(max(newValue, 0), 1) * 100).rounded() / 100) }
    }

    private static func round(_ value: Double) -> Int { Int((value + 0.5).rounded(.down)) }

    /// The room it needs on the left, top, right and bottom.
    var margins: (left: Int, top: Int, right: Int, bottom: Int) {
        let blur = Self.round(max(self.blur, 0)), x = Self.round(offsetX), y = Self.round(offsetY)
        return (max(blur - x, 0), max(blur - y, 0), max(blur + x, 0), max(blur + y, 0))
    }
}

// MARK: - Backdrop

/// The backdrop panel's settings (AKT-58), applied at export.
struct Backdrop: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case solid
        case gradient
        /// The image's own edges, blurred.
        case blurred
    }

    enum Aspect: String, CaseIterable, Sendable {
        case auto
        case wide = "16:9"
        case standard = "4:3"
        case square = "1:1"
        case portrait = "4:5"
        case tall = "9:16"

        /// Width over height; nil for auto.
        var ratio: Double? {
            switch self {
            case .auto: nil
            case .wide: 16.0 / 9.0
            case .standard: 4.0 / 3.0
            case .square: 1
            case .portrait: 4.0 / 5.0
            case .tall: 9.0 / 16.0
            }
        }
    }

    var fields: [String: SyncJSON]

    init(fields: [String: SyncJSON]) {
        self.fields = fields
    }

    init(kind: Kind = .gradient, colors: [String] = Backdrop.gradients[0], angle: Int = 135, padding: Int = 64, cornerRadius: Int = 12, shadow: Bool = true, aspect: Aspect = .auto) {
        fields = [
            "kind": .string(kind.rawValue),
            "colors": .array(colors.map { .string($0) }),
            "angle": .int(Int64(angle)),
            "padding": .int(Int64(padding)),
            "cornerRadius": .int(Int64(cornerRadius)),
            "shadow": .bool(shadow),
            "aspect": .string(aspect.rawValue),
        ]
    }

    var kind: Kind {
        get { fields["kind"]?.stringValue.flatMap(Kind.init(rawValue:)) ?? .solid }
        set { fields["kind"] = .string(newValue.rawValue) }
    }

    var colors: [String] {
        get { fields["colors"]?.arrayValue?.compactMap(\.stringValue) ?? [] }
        set { fields["colors"] = .array(newValue.map { .string($0) }) }
    }

    var angle: Double {
        get { fields["angle"]?.numberValue ?? 0 }
        set { fields["angle"] = CaptureDocument.number(newValue) }
    }

    /// 0 to 200 px.
    var padding: Int {
        get { Int(min(max(fields["padding"]?.numberValue ?? 64, 0), 200)) }
        set { fields["padding"] = .int(Int64(min(max(newValue, 0), 200))) }
    }

    /// 0 to 40 px.
    var cornerRadius: Int {
        get { Int(min(max(fields["cornerRadius"]?.numberValue ?? 12, 0), 40)) }
        set { fields["cornerRadius"] = .int(Int64(min(max(newValue, 0), 40))) }
    }

    var shadow: Bool {
        get { fields["shadow"]?.boolValue ?? true }
        set { fields["shadow"] = .bool(newValue) }
    }

    var aspect: Aspect {
        get { fields["aspect"]?.stringValue.flatMap(Aspect.init(rawValue:)) ?? .auto }
        set { fields["aspect"] = .string(newValue.rawValue) }
    }

    /// The six gradient presets.
    static let gradients: [[String]] = [
        ["#FF2D55", "#5856D6"],
        ["#FF9500", "#FF2D55"],
        ["#34C759", "#007AFF"],
        ["#5AC8FA", "#5856D6"],
        ["#FFCC00", "#FF9500"],
        ["#1C1C1E", "#48484A"],
    ]
}

// MARK: - Items

/// One annotation. Its JSON object is kept whole; the accessors read and
/// write its known keys.
struct CaptureItem: Equatable, Sendable, Identifiable {
    enum Kind: String, CaseIterable, Sendable {
        case arrow, line, rect, ellipse, pen, highlight, text, step, blur, pixelate, stamp
        /// A layer: one of the images Combine put together, its file in the
        /// capture's `layers` folder (`src`; docs/checks-and-extras.md,
        /// part 4).
        case image

        var idPrefix: String {
            switch self {
            case .arrow: "a"
            case .line: "l"
            case .rect: "r"
            case .ellipse: "e"
            case .pen: "p"
            case .highlight: "h"
            case .text: "t"
            case .step: "s"
            case .blur: "b"
            case .pixelate: "x"
            case .stamp: "k"
            case .image: "i"
            }
        }

        /// Items placed by two points (`from`, `to`).
        var isSegment: Bool { self == .arrow || self == .line }
        /// Items with `points`.
        var isPath: Bool { self == .pen || self == .highlight }
        /// Items with `x`, `y`, `width`, `height`.
        var isBox: Bool { self == .rect || self == .ellipse || self == .blur || self == .pixelate || self == .image }
        /// Items placed by their centre and `size`.
        var isMarker: Bool { self == .step || self == .stamp }
    }

    /// The stamp symbols, in the picker's order, with how they're drawn.
    static let stampSymbols: [(name: String, glyph: String)] = [
        ("check", "\u{2705}"),
        ("cross", "\u{274C}"),
        ("warning", "\u{26A0}\u{FE0F}"),
        ("question", "\u{2753}"),
        ("star", "\u{2B50}"),
        ("heart", "\u{2764}\u{FE0F}"),
        ("thumbsup", "\u{1F44D}"),
        ("eyes", "\u{1F440}"),
        ("fire", "\u{1F525}"),
        ("hundred", "\u{1F4AF}"),
    ]

    var fields: [String: SyncJSON]
    /// Set when the entry wasn't an object at all; written back as it was.
    private var other: SyncJSON?

    init(json: SyncJSON) {
        if let object = json.objectValue {
            fields = object
            other = nil
        } else {
            fields = [:]
            other = json
        }
    }

    init(id: String, kind: Kind, fields: [String: SyncJSON] = [:]) {
        var all = fields
        all["id"] = .string(id)
        all["type"] = .string(kind.rawValue)
        self.fields = all
        other = nil
    }

    var json: SyncJSON { other ?? .object(fields) }

    var id: String { fields["id"]?.stringValue ?? "" }
    var type: String { fields["type"]?.stringValue ?? "" }
    /// Nil for a type this version doesn't know: kept, not drawn.
    var kind: Kind? { other == nil ? Kind(rawValue: type) : nil }

    // MARK: Values

    func number(_ key: String) -> Double? { fields[key]?.numberValue }

    mutating func setNumber(_ key: String, _ value: Double) {
        fields[key] = CaptureDocument.number(value)
    }

    func string(_ key: String) -> String? { fields[key]?.stringValue }

    mutating func setString(_ key: String, _ value: String?) {
        fields[key] = value.map { .string($0) } ?? .null
    }

    func point(_ key: String) -> CGPoint? {
        guard let array = fields[key]?.arrayValue, array.count >= 2,
              let x = array[0].numberValue, let y = array[1].numberValue else { return nil }
        return CGPoint(x: x, y: y)
    }

    mutating func setPoint(_ key: String, _ point: CGPoint) {
        fields[key] = .array([CaptureDocument.number(point.x), CaptureDocument.number(point.y)])
    }

    var points: [CGPoint] {
        get {
            (fields["points"]?.arrayValue ?? []).compactMap { value in
                guard let pair = value.arrayValue, pair.count >= 2, let x = pair[0].numberValue, let y = pair[1].numberValue else { return nil }
                return CGPoint(x: x, y: y)
            }
        }
        set {
            fields["points"] = .array(newValue.map { .array([CaptureDocument.number($0.x), CaptureDocument.number($0.y)]) })
        }
    }

    /// `#RRGGBB`.
    var color: String {
        get { string("color") ?? "#FF3B30" }
        set { setString("color", newValue) }
    }

    /// A rectangle's or ellipse's fill colour, or nil.
    var fill: String? {
        get { string("fill") }
        set { setString("fill", newValue) }
    }

    /// The stroke's width: `width` for arrows, lines, pens and highlights.
    /// A rectangle's or ellipse's `width` is its size, so their stroke is
    /// `lineWidth` (4 when absent; docs/capture-editor.md, "Decisions").
    var strokeWidth: Double {
        get {
            switch kind {
            case .rect, .ellipse: number("lineWidth") ?? 4
            case .highlight: number("width") ?? 24
            default: number("width") ?? 4
            }
        }
        set {
            switch kind {
            case .rect, .ellipse: setNumber("lineWidth", newValue)
            default: setNumber("width", newValue)
            }
        }
    }

    /// The box of a rectangle-like item (`x`, `y`, `width`, `height`),
    /// standardized.
    var box: CGRect {
        get {
            CGRect(x: number("x") ?? 0, y: number("y") ?? 0, width: number("width") ?? 0, height: number("height") ?? 0).standardized
        }
        set {
            let rect = newValue.standardized
            setNumber("x", rect.minX)
            setNumber("y", rect.minY)
            setNumber("width", rect.width)
            setNumber("height", rect.height)
        }
    }

    /// A step's or stamp's centre.
    var center: CGPoint {
        get { CGPoint(x: number("x") ?? 0, y: number("y") ?? 0) }
        set {
            setNumber("x", newValue.x)
            setNumber("y", newValue.y)
        }
    }

    var size: Double {
        get { number("size") ?? (kind == .stamp ? 64 : 40) }
        set { setNumber("size", newValue) }
    }

    var text: String {
        get { string("text") ?? "" }
        set { setString("text", newValue) }
    }

    var fontSize: Double {
        get { number("fontSize") ?? 32 }
        set { setNumber("fontSize", newValue) }
    }

    /// A text's background box colour, or nil.
    var background: String? {
        get { string("background") }
        set { setString("background", newValue) }
    }

    var cornerRadius: Double {
        get { number("cornerRadius") ?? 0 }
        set { setNumber("cornerRadius", newValue) }
    }

    var stepNumber: Int { Int(number("number") ?? 1) }

    var symbol: String {
        get { string("symbol") ?? "check" }
        set { setString("symbol", newValue) }
    }

    var glyph: String {
        Self.stampSymbols.first { $0.name == symbol }?.glyph ?? "\u{2753}"
    }

    // MARK: Geometry

    /// Roughly where the item is, in image pixels, for selecting it and
    /// drawing its handles. A text's size depends on its font, so the
    /// caller passes how big it measures.
    func bounds(textSize: CGSize = .zero) -> CGRect {
        guard let kind else { return .null }
        switch kind {
        case .arrow, .line:
            let from = point("from") ?? .zero, to = point("to") ?? .zero
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
        case .pen, .highlight:
            let all = points
            guard let first = all.first else { return .null }
            return all.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
        case .rect, .ellipse, .blur, .pixelate, .image:
            return box
        case .text:
            return CGRect(origin: CGPoint(x: number("x") ?? 0, y: number("y") ?? 0), size: textSize)
        case .step, .stamp:
            let half = size / 2
            return CGRect(x: center.x - half, y: center.y - half, width: size, height: size)
        }
    }

    /// Moved by `delta` image pixels.
    func moved(by delta: CGVector) -> CaptureItem {
        var item = self
        guard let kind else { return item }
        switch kind {
        case .arrow, .line:
            if let from = point("from") { item.setPoint("from", CGPoint(x: from.x + delta.dx, y: from.y + delta.dy)) }
            if let to = point("to") { item.setPoint("to", CGPoint(x: to.x + delta.dx, y: to.y + delta.dy)) }
        case .pen, .highlight:
            item.points = points.map { CGPoint(x: $0.x + delta.dx, y: $0.y + delta.dy) }
        case .rect, .ellipse, .blur, .pixelate, .image, .text, .step, .stamp:
            item.setNumber("x", (number("x") ?? 0) + delta.dx)
            item.setNumber("y", (number("y") ?? 0) + delta.dy)
        }
        return item
    }

    /// Whether a click at `point` (image pixels) picks this item, with
    /// `tolerance` pixels of slack around thin strokes.
    func hitTest(_ point: CGPoint, tolerance: Double, textSize: CGSize = .zero) -> Bool {
        guard let kind else { return false }
        let slack = tolerance + strokeWidth / 2
        switch kind {
        case .arrow, .line:
            guard let from = self.point("from"), let to = self.point("to") else { return false }
            return Self.distance(from: point, toSegment: from, to) <= slack
        case .pen, .highlight:
            let all = points
            if all.count == 1 { return hypot(all[0].x - point.x, all[0].y - point.y) <= slack }
            for index in all.indices.dropFirst() where Self.distance(from: point, toSegment: all[index - 1], all[index]) <= slack {
                return true
            }
            return false
        case .rect, .ellipse:
            let rect = box
            if fill != nil || kind == .rect && rect.width * rect.height < 400 {
                return rect.insetBy(dx: -slack, dy: -slack).contains(point)
            }
            if kind == .rect {
                return rect.insetBy(dx: -slack, dy: -slack).contains(point) && !rect.insetBy(dx: slack, dy: slack).contains(point)
            }
            // An ellipse's outline: the normalized distance near 1.
            let rx = max(rect.width / 2, 1), ry = max(rect.height / 2, 1)
            let dx = (point.x - rect.midX) / rx, dy = (point.y - rect.midY) / ry
            let d = sqrt(dx * dx + dy * dy)
            return abs(d - 1) * min(rx, ry) <= slack
        case .blur, .pixelate, .image, .text, .step, .stamp:
            return bounds(textSize: textSize).insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
    }

    static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        let t = min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared, 0), 1)
        return hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy))
    }
}

// MARK: - Drawing helpers shared by the editor and the export

enum CaptureGeometry {
    /// Shift held while drawing an arrow or line: the end snapped to the
    /// nearest 45 degrees.
    static func snapped45(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return end }
        let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        let dxSnapped: CGFloat = cos(angle) * length
        let dySnapped: CGFloat = sin(angle) * length
        return CGPoint(x: start.x + dxSnapped, y: start.y + dySnapped)
    }

    /// The box between two points; with `square`, both sides the longer
    /// one's length, growing away from `start`.
    static func box(from start: CGPoint, to end: CGPoint, square: Bool) -> CGRect {
        var dx = end.x - start.x, dy = end.y - start.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        return CGRect(x: start.x, y: start.y, width: dx, height: dy).standardized
    }

    /// A freehand line smoothed: each point averaged with its neighbours
    /// (the ends stay put), then points closer than 1 px to the previous
    /// one dropped.
    static func smoothed(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var result = [points[0]]
        for index in 1..<(points.count - 1) {
            let a = points[index - 1], b = points[index], c = points[index + 1]
            result.append(CGPoint(x: (a.x + 2 * b.x + c.x) / 4, y: (a.y + 2 * b.y + c.y) / 4))
        }
        result.append(points[points.count - 1])
        var thinned = [result[0]]
        for point in result.dropFirst() {
            let last = thinned[thinned.count - 1]
            if hypot(point.x - last.x, point.y - last.y) >= 1 { thinned.append(point) }
        }
        if thinned.last != result.last { thinned.append(result[result.count - 1]) }
        return thinned
    }
}
