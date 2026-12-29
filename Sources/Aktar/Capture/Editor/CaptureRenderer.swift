import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// `#RRGGBB` colours as the document stores them.
enum CaptureColor {
    /// The eight presets, red first (the default).
    static let presets = ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#007AFF", "#AF52DE", "#000000", "#FFFFFF"]
    static let defaultColor = "#FF3B30"
    /// Stroke widths offered, 4 the default.
    static let widths: [Double] = [2, 4, 8]

    static func components(_ hex: String) -> (r: Int, g: Int, b: Int)? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = Int(text, radix: 16) else { return nil }
        return ((value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF)
    }

    static func hex(r: Int, g: Int, b: Int) -> String {
        String(format: "#%02X%02X%02X", min(max(r, 0), 255), min(max(g, 0), 255), min(max(b, 0), 255))
    }

    static func cgColor(_ hex: String?, alpha: CGFloat = 1) -> CGColor? {
        guard let hex, let c = components(hex) else { return nil }
        return CGColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: alpha)
    }

    static func nsColor(_ hex: String?) -> NSColor? {
        guard let hex, let c = components(hex) else { return nil }
        return NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }

    static func hex(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        return hex(r: Int((rgb.redComponent * 255).rounded()), g: Int((rgb.greenComponent * 255).rounded()), b: Int((rgb.blueComponent * 255).rounded()))
    }

    /// White or black, whichever reads better on `hex`.
    static func contrasting(_ hex: String) -> CGColor {
        guard let c = components(hex) else { return CGColor(gray: 1, alpha: 1) }
        let luma = 0.299 * Double(c.r) + 0.587 * Double(c.g) + 0.114 * Double(c.b)
        return luma > 170 ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 1, alpha: 1)
    }
}

/// Reading and writing capture images.
enum CaptureImageIO {
    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: true] as CFDictionary)
    }

    static func load(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// `scale` 2 (a Retina capture) is written as 144 DPI, as macOS's own
    /// screenshots are, so the image shows at its size in points.
    static func data(_ image: CGImage, type: UTType = .png, quality: Double = 0.9, scale: Double = 1) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [:]
        if type == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        if scale != 1 {
            properties[kCGImagePropertyDPIWidth] = 72 * scale
            properties[kCGImagePropertyDPIHeight] = 72 * scale
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// A PNG that `data` made at some scale, without the chunks that say the
    /// scale (`pHYs`, and the resolution again in `eXIf`). The pixels and
    /// their color space stay. Nil when it isn't a PNG.
    static func pngWithoutScale(_ png: Data) -> Data? {
        let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let png = Data(png)
        guard png.starts(with: signature) else { return nil }
        var result = signature
        result.reserveCapacity(png.count)
        var at = 8
        while at + 12 <= png.count {
            let length = png[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
            let end = at + 12 + length
            guard end <= png.count else { return nil }
            let kind = String(decoding: png[at + 4..<at + 8], as: UTF8.self)
            if kind != "pHYs", kind != "eXIf" { result.append(png[at..<end]) }
            if kind == "IEND" { return result }
            at = end
        }
        return nil
    }

    static func write(_ image: CGImage, to url: URL, type: UTType = .png, scale: Double = 1) throws {
        guard let data = data(image, type: type, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: url, options: .atomic)
    }

    /// Pixels per point, from the file's DPI (72 = 1); 1 when it has none.
    static func scale(of url: URL) -> Double {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let dpi = properties[kCGImagePropertyDPIWidth] as? Double, dpi > 0 else { return 1 }
        return (dpi / 72 * 100).rounded() / 100
    }

    /// A small preview (longest side `maxPixels`) without decoding the
    /// whole file.
    static func thumbnail(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The image with its longest side at most `maxPixels`.
    static func scaled(_ image: CGImage, maxPixels: Int) -> CGImage? {
        let factor = min(1, Double(maxPixels) / Double(max(image.width, image.height, 1)))
        guard let context = context(width: Int((Double(image.width) * factor).rounded()), height: Int((Double(image.height) * factor).rounded())) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        return context.makeImage()
    }

    /// An sRGB, 8-bit RGBA context (premultiplied), top row first in memory.
    static func context(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: max(width, 1), height: max(height, 1), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// The image redrawn in sRGB, 8-bit RGBA: what the overlay shows and
    /// samples colours from, and what's saved.
    static func normalized(_ image: CGImage) -> CGImage? {
        guard let context = context(width: image.width, height: image.height) else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}

/// Draws a document: the image, cropped, with its items in order, then the
/// backdrop around it. The export and the editor's view both use it, so
/// what's seen is what goes up.
///
/// Blur and pixelate replace the pixels under them with ones computed from
/// what was drawn so far (the image and the items before them), copied
/// over (not blended), on whole pixels covering the item's box, so the
/// export never holds the original pixels there.
enum CaptureRenderer {
    /// Everything around the content, for the editor's view: the backdrop
    /// with the frame's shadow and outside border. It stays the same while
    /// an item is drawn or moved, so the view keeps it and only the content
    /// is drawn again.
    struct Surround {
        fileprivate let canvas: CaptureDocument.Canvas
        fileprivate let backdrop: Backdrop?
        fileprivate let border: CaptureBorder?
        fileprivate let shadow: CaptureShadow?
        fileprivate let scale: Double
        fileprivate let picture: CGImage
        /// What the blurred backdrop was made from (it's made of the
        /// content): the document and the item left out. Nil for the others.
        fileprivate let blurredFrom: (document: CaptureDocument, skipping: String?)?

        fileprivate func fits(_ document: CaptureDocument, scale: Double) -> Bool {
            canvas == document.canvas && backdrop == document.backdrop && border == document.border && shadow == document.shadow && self.scale == scale
        }

        /// Whether it looks as if made for this very document.
        func isExact(for document: CaptureDocument, skipping skippedID: String?) -> Bool {
            guard let blurredFrom else { return true }
            return blurredFrom.document == document && blurredFrom.skipping == skippedID
        }
    }

    /// `render` for the editor's view, with the surround kept in
    /// `surround`. While `dragging`, a blurred backdrop stays as it was
    /// before the drag.
    static func renderView(_ document: CaptureDocument, image: CGImage, scale: Double, skipping skippedID: String?, layers: [String: CGImage],
                           dragging: Bool, surround: inout Surround?) -> CGImage? {
        guard document.backdrop != nil || document.border != nil || document.shadow != nil else {
            surround = nil
            return render(document, image: image, scale: scale, skipping: skippedID, layers: layers)
        }
        guard let content = renderContent(document, image: image, scale: scale, skipping: skippedID, layers: layers) else { return nil }
        let frame = Frame(document, content: content, scale: scale)
        if let kept = surround, kept.fits(document, scale: scale), dragging || kept.isExact(for: document, skipping: skippedID) {
            // Kept from the last time.
        } else {
            guard let context = CaptureImageIO.context(width: frame.width, height: frame.height) else { return nil }
            frame.drawSurround(content, in: context)
            guard let picture = context.makeImage() else { return nil }
            surround = Surround(canvas: document.canvas, backdrop: document.backdrop, border: document.border, shadow: document.shadow, scale: scale,
                                picture: picture, blurredFrom: document.backdrop?.kind == .blurred ? (document, skippedID) : nil)
        }
        guard let surround, let context = CaptureImageIO.context(width: frame.width, height: frame.height) else { return nil }
        context.saveGState()
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(surround.picture, in: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        context.restoreGState()
        frame.drawContent(content, in: context)
        return context.makeImage()
    }

    /// Gaussian radius and block size, in image pixels.
    static let blurRadius: Double = 12
    static let pixelBlock: Double = 12

    private static let ciContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
    ])

    /// The export: the canvas at `scale` (1 = image pixels).
    /// `layers`: the images of `image` items by their `src` (Combine).
    static func render(_ document: CaptureDocument, image: CGImage, scale: Double = 1, skipping skippedID: String? = nil, layers: [String: CGImage] = [:]) -> CGImage? {
        guard let content = renderContent(document, image: image, scale: scale, skipping: skippedID, layers: layers) else { return nil }
        guard document.backdrop != nil || document.border != nil || document.shadow != nil else { return content }
        let frame = Frame(document, content: content, scale: scale)
        guard let context = CaptureImageIO.context(width: frame.width, height: frame.height) else { return nil }
        frame.drawSurround(content, in: context)
        frame.drawContent(content, in: context)
        return context.makeImage()
    }

    /// The crop with the items on it, without the backdrop.
    static func renderContent(_ document: CaptureDocument, image: CGImage, scale: Double = 1, skipping skippedID: String? = nil, layers: [String: CGImage] = [:]) -> CGImage? {
        let crop = document.crop ?? document.imageRect
        let width = Int((crop.width * scale).rounded()), height = Int((crop.height * scale).rounded())
        guard width > 0, height > 0, let context = CaptureImageIO.context(width: width, height: height) else { return nil }
        // Image pixels, top left origin.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.interpolationQuality = scale >= 1 ? .none : .high
        drawFlipped(image, in: CGRect(x: 0, y: 0, width: document.imageWidth, height: document.imageHeight), context: context)
        context.interpolationQuality = .high
        for item in document.drawnItems where item.id != skippedID {
            if item.kind == .image {
                // A layer (Combine): its image in its box.
                if let layer = layers[item.string("src") ?? ""] { drawFlipped(layer, in: item.box, context: context) }
                continue
            }
            draw(item, in: context, scale: scale, crop: crop, deviceHeight: height)
        }
        return context.makeImage()
    }

    /// Draws one item into a context set up in image pixels (top left
    /// origin). `crop` and `deviceHeight` place blur and pixelate patches.
    static func draw(_ item: CaptureItem, in context: CGContext, scale: Double, crop: CGRect, deviceHeight: Int) {
        guard let kind = item.kind else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let color = CaptureColor.cgColor(item.color) ?? CGColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch kind {
        case .arrow, .line:
            guard let from = item.point("from"), let to = item.point("to") else { return }
            drawSegment(from: from, to: to, width: item.strokeWidth, arrow: kind == .arrow, color: color, context: context)
        case .rect, .ellipse:
            let box = item.box
            let path = kind == .rect
                ? CGPath(roundedRect: box, cornerWidth: min(item.cornerRadius, box.width / 2), cornerHeight: min(item.cornerRadius, box.height / 2), transform: nil)
                : CGPath(ellipseIn: box, transform: nil)
            if let fill = CaptureColor.cgColor(item.fill) {
                context.addPath(path)
                context.setFillColor(fill)
                context.fillPath()
            }
            context.addPath(path)
            context.setStrokeColor(color)
            context.setLineWidth(item.strokeWidth)
            context.strokePath()
        case .pen, .highlight:
            let points = item.points
            guard !points.isEmpty else { return }
            context.addPath(smoothPath(points))
            context.setLineWidth(item.strokeWidth)
            if kind == .highlight {
                context.setBlendMode(.multiply)
                context.setLineCap(.square)
                context.setStrokeColor(color.copy(alpha: 0.55) ?? color)
            } else {
                context.setStrokeColor(color)
            }
            context.strokePath()
        case .text:
            drawText(item, context: context)
        case .step:
            let rect = item.bounds()
            context.setFillColor(color)
            context.fillEllipse(in: rect)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(max(item.size / 16, 1.5))
            context.strokeEllipse(in: rect.insetBy(dx: item.size / 32, dy: item.size / 32))
            let font = NSFont.systemFont(ofSize: item.size * 0.52, weight: .bold)
            drawCentered("\(item.stepNumber)", font: font, color: NSColor(cgColor: CaptureColor.contrasting(item.color)) ?? .white, in: rect, context: context)
        case .stamp:
            let font = NSFont.systemFont(ofSize: item.size * 0.8)
            drawCentered(item.glyph, font: font, color: .black, in: item.bounds(), context: context)
        case .blur, .pixelate:
            let block = max(item.number("block") ?? pixelBlock, 1)
            replacePatch(item.box, pixelate: kind == .pixelate, block: block, context: context, scale: scale, crop: crop, deviceHeight: deviceHeight)
        case .image:
            // Drawn by `renderContent`, which has the layers.
            break
        }
    }

    // MARK: - Shapes

    static func drawSegment(from: CGPoint, to: CGPoint, width: Double, arrow: Bool, color: CGColor, context: CGContext) {
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(width)
        let length = hypot(to.x - from.x, to.y - from.y)
        guard arrow, length > 0 else {
            context.move(to: from)
            context.addLine(to: to)
            context.strokePath()
            return
        }
        let head = min(max(width * 4, 16), length)
        let angle = atan2(to.y - from.y, to.x - from.x)
        let spread: CGFloat = .pi / 7
        // Typed steps: Xcode 26.3 finds cos/sin ambiguous in one expression.
        let back: CGFloat = head * 0.8
        let cosAngle: CGFloat = cos(angle)
        let sinAngle: CGFloat = sin(angle)
        let base = CGPoint(x: to.x - cosAngle * back, y: to.y - sinAngle * back)
        context.move(to: from)
        context.addLine(to: base)
        context.strokePath()
        context.move(to: to)
        let left: CGFloat = angle - spread
        let right: CGFloat = angle + spread
        let cosLeft: CGFloat = cos(left)
        let sinLeft: CGFloat = sin(left)
        let cosRight: CGFloat = cos(right)
        let sinRight: CGFloat = sin(right)
        let leftX = cosLeft * head, leftY = sinLeft * head
        let rightX = cosRight * head, rightY = sinRight * head
        context.addLine(to: CGPoint(x: to.x - leftX, y: to.y - leftY))
        context.addLine(to: CGPoint(x: to.x - rightX, y: to.y - rightY))
        context.closePath()
        context.fillPath()
    }

    /// A line through the points, curved through the midpoints.
    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: first)
            return path
        }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }
        for index in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[index].x + points[index + 1].x) / 2, y: (points[index].y + points[index + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[index])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    // MARK: - Text

    static func textFont(_ item: CaptureItem) -> NSFont {
        NSFont.systemFont(ofSize: item.fontSize, weight: .semibold)
    }

    /// The text's box (with its background's padding), in image pixels.
    static func textSize(_ item: CaptureItem) -> CGSize {
        let text = item.text.isEmpty ? " " : item.text
        let attributed = NSAttributedString(string: text, attributes: [.font: textFont(item)])
        let size = attributed.boundingRect(with: CGSize(width: 100_000, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let pad = textPadding(item)
        return CGSize(width: ceil(size.width) + 2 * pad, height: ceil(size.height) + 2 * pad)
    }

    static func textPadding(_ item: CaptureItem) -> Double { (item.fontSize * 0.3).rounded() }

    private static func drawText(_ item: CaptureItem, context: CGContext) {
        let origin = CGPoint(x: item.number("x") ?? 0, y: item.number("y") ?? 0)
        let size = textSize(item)
        let box = CGRect(origin: origin, size: size)
        if let background = CaptureColor.cgColor(item.background) {
            let radius = item.fontSize * 0.2
            context.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.setFillColor(background)
            context.fillPath()
        }
        let pad = textPadding(item)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: textFont(item),
            .foregroundColor: CaptureColor.nsColor(item.color) ?? NSColor.white,
        ]
        withAppKit(context) {
            NSAttributedString(string: item.text, attributes: attributes)
                .draw(with: box.insetBy(dx: pad, dy: pad), options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    private static func drawCentered(_ text: String, font: NSFont, color: NSColor, in rect: CGRect, context: CGContext) {
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let size = attributed.size()
        let origin = CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2)
        withAppKit(context) {
            attributed.draw(at: origin)
        }
    }

    /// AppKit's string drawing in a context whose user space is flipped
    /// (top left origin).
    private static func withAppKit(_ context: CGContext, _ body: () -> Void) {
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body()
        NSGraphicsContext.current = previous
    }

    // MARK: - Blur and pixelate

    /// The device pixels the patch for `box` covers: every pixel the box
    /// touches, clipped to the context.
    static func patchRect(_ box: CGRect, scale: Double, crop: CGRect, deviceWidth: Int, deviceHeight: Int) -> CGRect {
        let device = CGRect(x: (box.minX - crop.minX) * scale, y: (box.minY - crop.minY) * scale, width: box.width * scale, height: box.height * scale)
        let whole = CGRect(x: floor(device.minX), y: floor(device.minY), width: ceil(device.maxX) - floor(device.minX), height: ceil(device.maxY) - floor(device.minY))
        return whole.intersection(CGRect(x: 0, y: 0, width: deviceWidth, height: deviceHeight))
    }

    private static func replacePatch(_ box: CGRect, pixelate: Bool, block: Double, context: CGContext, scale: Double, crop: CGRect, deviceHeight: Int) {
        let rect = patchRect(box.standardized, scale: scale, crop: crop, deviceWidth: context.width, deviceHeight: deviceHeight)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1, let snapshot = context.makeImage(),
              let region = snapshot.cropping(to: rect) else { return }
        let patch = pixelate
            ? pixelated(region, block: max(Int((block * scale).rounded()), 1))
            : blurred(region, radius: blurRadius * scale)
        guard let patch else { return }
        // Device space, bottom left origin, for the copy.
        context.saveGState()
        context.concatenate(context.ctm.inverted())
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(patch, in: CGRect(x: rect.minX, y: CGFloat(deviceHeight) - rect.maxY, width: rect.width, height: rect.height))
        context.restoreGState()
    }

    /// Gaussian blur of `image`, its edges extended so they don't fade.
    static func blurred(_ image: CGImage, radius: Double) -> CGImage? {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        return ciContext.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    /// Blocks of `block` pixels, each the average of its pixels, counted
    /// from the patch's top left corner.
    static func pixelated(_ image: CGImage, block: Int) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CaptureImageIO.context(width: width, height: height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let bytesPerRow = context.bytesPerRow
        let pixels = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
        var top = 0
        while top < height {
            let bottom = min(top + block, height)
            var left = 0
            while left < width {
                let right = min(left + block, width)
                var sum = [0, 0, 0, 0]
                for y in top..<bottom {
                    for x in left..<right {
                        let offset = y * bytesPerRow + x * 4
                        for c in 0..<4 { sum[c] += Int(pixels[offset + c]) }
                    }
                }
                let count = (bottom - top) * (right - left)
                let average = sum.map { UInt8(($0 + count / 2) / count) }
                for y in top..<bottom {
                    for x in left..<right {
                        let offset = y * bytesPerRow + x * 4
                        for c in 0..<4 { pixels[offset + c] = average[c] }
                    }
                }
                left = right
            }
            top = bottom
        }
        return context.makeImage()
    }

    // MARK: - Backdrop

    /// The content in its canvas: a backdrop, or (docs/checks-and-extras.md,
    /// part 4) a border and/or a shadow alone on a transparent canvas.
    /// Device space, bottom left origin.
    private struct Frame {
        let width: Int
        let height: Int
        let backdrop: Backdrop?
        let border: CaptureBorder?
        let shadow: (offset: CGSize, blur: Double, opacity: Double)?
        let contentRect: CGRect
        let radius: Double
        let outside: Double
        let scale: Double

        init(_ document: CaptureDocument, content: CGImage, scale: Double) {
            let canvas = document.canvas
            self.scale = scale
            backdrop = document.backdrop
            border = document.border
            width = Int((Double(canvas.width) * scale).rounded())
            height = Int((Double(canvas.height) * scale).rounded())
            contentRect = CGRect(
                x: Double(canvas.contentX) * scale,
                y: Double(height) - (Double(canvas.contentY) * scale) - Double(content.height),
                width: Double(content.width), height: Double(content.height)
            )
            outside = Double(canvas.outsideBorder) * scale
            if let backdrop {
                shadow = backdrop.shadow ? (offset: CGSize(width: 0, height: -12 * scale), blur: 40 * scale, opacity: 0.4) : nil
                radius = Double(backdrop.cornerRadius) * scale
            } else {
                // The document's offsets are y down; device space is y up.
                shadow = document.shadow.map { (offset: CGSize(width: $0.offsetX * scale, height: -$0.offsetY * scale), blur: $0.blur * scale, opacity: $0.opacity) }
                radius = (document.border?.cornerRadius ?? 0) * scale
            }
        }

        private func rounded(_ rect: CGRect, _ r: Double) -> CGPath {
            let r = max(min(r, rect.width / 2, rect.height / 2), 0)
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }

        private var framePath: CGPath { rounded(contentRect.insetBy(dx: -outside, dy: -outside), radius) }
        private var color: CGColor { border.flatMap { CaptureColor.cgColor($0.color) } ?? CGColor(gray: 0, alpha: 1) }

        /// What's around the content: the backdrop, then the frame (the
        /// content, grown by an outside border) with its shadow.
        func drawSurround(_ content: CGImage, in context: CGContext) {
            if let backdrop {
                drawBackdrop(backdrop, content: content, in: context)
            } else {
                context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            }
            if let shadow {
                context.saveGState()
                context.setShadow(offset: shadow.offset, blur: shadow.blur, color: CGColor(gray: 0, alpha: shadow.opacity))
                context.addPath(framePath)
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fillPath()
                context.restoreGState()
            }
            if outside > 0 {
                context.saveGState()
                context.addPath(framePath)
                context.setFillColor(color)
                context.fillPath()
                context.restoreGState()
            }
        }

        private func drawBackdrop(_ backdrop: Backdrop, content: CGImage, in context: CGContext) {
            let full = CGRect(x: 0, y: 0, width: width, height: height)
            switch backdrop.kind {
            case .solid:
                context.setFillColor(CaptureColor.cgColor(backdrop.colors.first) ?? CGColor(gray: 0.95, alpha: 1))
                context.fill(full)
            case .gradient:
                let colors = backdrop.colors.compactMap { CaptureColor.cgColor($0) }
                let stops = colors.count >= 2 ? colors : colors + [CGColor(gray: 0.2, alpha: 1)] + (colors.isEmpty ? [CGColor(gray: 0.6, alpha: 1)] : [])
                if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops as CFArray, locations: nil) {
                    let (start, end) = gradientLine(angle: backdrop.angle, size: full.size)
                    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            case .blurred:
                // The content scaled to fill the canvas, blurred hard.
                let fill = max(full.width / CGFloat(content.width), full.height / CGFloat(content.height))
                let size = CGSize(width: CGFloat(content.width) * fill, height: CGFloat(content.height) * fill)
                if let small = CaptureImageIO.context(width: width, height: height) {
                    small.interpolationQuality = .medium
                    small.draw(content, in: CGRect(x: (full.width - size.width) / 2, y: (full.height - size.height) / 2, width: size.width, height: size.height))
                    if let filled = small.makeImage(), let blurred = blurred(filled, radius: 40 * scale) {
                        context.draw(blurred, in: full)
                    }
                }
            }
        }

        /// The content clipped to its corners, and an inside border.
        func drawContent(_ content: CGImage, in context: CGContext) {
            let contentPath = outside > 0 ? rounded(contentRect, radius - outside) : framePath
            context.saveGState()
            context.addPath(contentPath)
            context.clip()
            context.draw(content, in: contentRect)
            if let border, border.position == .inside {
                // Twice the width, clipped: the inner half shows.
                context.addPath(contentPath)
                context.setStrokeColor(color)
                context.setLineWidth(Double(border.pixels) * 2 * scale)
                context.strokePath()
            }
            context.restoreGState()
        }
    }

    /// CSS angles: 0 points up, 90 right, 135 to the bottom right; the line
    /// is long enough for the corners to get the end colours. In device
    /// space (y up).
    static func gradientLine(angle degrees: Double, size: CGSize) -> (CGPoint, CGPoint) {
        let a = degrees * .pi / 180
        let sinA: CGFloat = sin(a)
        let cosA: CGFloat = cos(a)
        let direction = CGVector(dx: sinA, dy: cosA)
        let length: CGFloat = abs(size.width * sinA) + abs(size.height * cosA)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return (
            CGPoint(x: center.x - direction.dx * length / 2, y: center.y - direction.dy * length / 2),
            CGPoint(x: center.x + direction.dx * length / 2, y: center.y + direction.dy * length / 2)
        )
    }

    // MARK: - Helpers

    /// Draws a CGImage upright in a context whose user space is flipped.
    static func drawFlipped(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }
}
