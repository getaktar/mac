import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A text or logo drawn on photos before they're uploaded (docs/watermark.md),
/// part of a destination's image processing.
struct Watermark: Codable, Hashable {
    enum Position: String, Codable, CaseIterable, Identifiable {
        case topLeft, topRight, bottomLeft, bottomRight, center
        var id: String { rawValue }
    }

    static let opacityOptions = [30, 50, 80, 100]
    static let scaleOptions = [10, 20, 30]
    static let maxTextLength = 100

    var text: String?
    /// A logo PNG is kept on this Mac (`WatermarkLogo`); never transferred.
    var logo: Bool?
    var position: Position = .bottomRight
    var opacity: Int = 50
    var scale: Int = 20

    init(text: String? = nil, logo: Bool? = nil, position: Position = .bottomRight, opacity: Int = 50, scale: Int = 20) {
        self.text = text
        self.logo = logo
        self.position = position
        self.opacity = opacity
        self.scale = scale
    }

    /// Text trimmed to at most 100 characters; nil when empty.
    var cleanText: String? {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(Self.maxTextLength))
    }

    /// Neither text nor a logo: off.
    var isEmpty: Bool { cleanText == nil && logo != true }

    static func nearest(_ value: Int, in options: [Int]) -> Int {
        options.min { abs($0 - value) < abs($1 - value) } ?? options[0]
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = (try? container.decodeIfPresent(String.self, forKey: .text)) ?? nil
        logo = (try? container.decodeIfPresent(Bool.self, forKey: .logo)) ?? nil
        position = ((try? container.decodeIfPresent(String.self, forKey: .position)) ?? nil).flatMap(Position.init(rawValue:)) ?? .bottomRight
        opacity = Self.nearest(((try? container.decodeIfPresent(Int.self, forKey: .opacity)) ?? nil) ?? 50, in: Self.opacityOptions)
        scale = Self.nearest(((try? container.decodeIfPresent(Int.self, forKey: .scale)) ?? nil) ?? 20, in: Self.scaleOptions)
    }

    // MARK: - Drawing

    /// Where the mark goes: its size and origin in a `width` x `height`
    /// photo (CoreGraphics coordinates, origin at the bottom left).
    static func frame(markWidth: Double, markHeight: Double, imageWidth: Double, imageHeight: Double, position: Position) -> CGRect {
        let margin = min(imageWidth, imageHeight) * 0.03
        let x: Double
        let y: Double
        switch position {
        case .topLeft: x = margin; y = imageHeight - margin - markHeight
        case .topRight: x = imageWidth - margin - markWidth; y = imageHeight - margin - markHeight
        case .bottomLeft: x = margin; y = margin
        case .bottomRight: x = imageWidth - margin - markWidth; y = margin
        case .center: x = (imageWidth - markWidth) / 2; y = (imageHeight - markHeight) / 2
        }
        return CGRect(x: x, y: y, width: markWidth, height: markHeight)
    }

    private static func isOpaque(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: true
        default: false
        }
    }

    /// `image` with the mark drawn on it; nil when it couldn't be drawn.
    /// `logo` is used when `logo` is on and the file could be read.
    func draw(on image: CGImage, logo logoImage: CGImage?) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: Self.isOpaque(image) ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = Double(width)
        let h = Double(height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        context.setAlpha(CGFloat(opacity) / 100)
        let fraction = Double(scale) / 100
        if logo == true, let logoImage, logoImage.width > 0, logoImage.height > 0 {
            let ratio = Double(logoImage.height) / Double(logoImage.width)
            var markWidth = w * fraction
            var markHeight = markWidth * ratio
            if markHeight > h * fraction {
                markHeight = h * fraction
                markWidth = markHeight / ratio
            }
            context.interpolationQuality = .high
            context.draw(logoImage, in: Self.frame(markWidth: markWidth, markHeight: markHeight, imageWidth: w, imageHeight: h, position: position))
        } else if let text = cleanText {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 100, nil)
                ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 100, nil)
            let measured = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(
                NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font])
            ), nil, nil, nil)
            guard measured > 0 else { return nil }
            let size = min(100 * (w * fraction) / measured, h * 0.08)
            let sized = CTFontCreateCopyWithAttributes(font, size, nil, nil)
            let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .init(kCTFontAttributeName as String): sized,
                .init(kCTForegroundColorAttributeName as String): white,
            ]))
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let lineWidth = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let frame = Self.frame(markWidth: lineWidth, markHeight: Double(ascent + descent), imageWidth: w, imageHeight: h, position: position)
            context.setShadow(offset: CGSize(width: 0, height: -size * 0.04), blur: size * 0.25,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6))
            context.textPosition = CGPoint(x: frame.minX, y: frame.minY + descent)
            CTLineDraw(line, context)
        } else {
            return nil
        }
        return context.makeImage()
    }
}

/// A destination's watermark logo, kept on this Mac only.
enum WatermarkLogo {
    static let maxSide = 1024

    static func url(for destinationID: UUID) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar/Watermarks", isDirectory: true)
            .appendingPathComponent(destinationID.uuidString + ".png")
    }

    static func image(for destinationID: UUID) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url(for: destinationID) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Saves a PNG or JPEG as the logo, at most 1024 px on its longest side.
    static func save(from file: URL, for destinationID: UUID) throws {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxSide,
              ] as CFDictionary) else { throw LogoError() }
        let target = url(for: destinationID)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw LogoError() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw LogoError() }
    }

    static func remove(for destinationID: UUID) {
        try? FileManager.default.removeItem(at: url(for: destinationID))
    }

    struct LogoError: LocalizedError {
        var errorDescription: String? { String(localized: "That image couldn't be read. Choose a PNG or JPEG.") }
    }
}
