import AppKit
import ImageIO

/// The pictures the previews show: decoded in the background at about the
/// size they're shown at, and the last few of them kept. A view that gets
/// the file itself decodes it on the main thread when it first draws it, a
/// sixth of a second and 59 MB for a 5K screenshot, and going back to one
/// downloaded it again (`URLCache` keeps nothing larger than a megabyte).
@MainActor
enum PreviewImages {
    /// The longer side in pixels for the details, which show a picture 320
    /// points high.
    static let detailPixels = 2048

    /// The longer side in pixels where a picture gets the whole window.
    static var windowPixels: Int {
        let screens = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }
        return max(detailPixels, Int(screens.max() ?? 0))
    }

    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()

    /// `key` names the file and its version, not its link: a presigned one
    /// is different every time.
    static func cached(_ key: String, pixels: Int) -> NSImage? {
        cache.object(forKey: "\(pixels) \(key)" as NSString)
    }

    static func keep(_ image: NSImage, for key: String, pixels: Int) {
        let size = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0
        cache.setObject(image, forKey: "\(pixels) \(key)" as NSString, cost: size * 4)
    }

    /// The Library was closed.
    static func release() { cache.removeAllObjects() }

    /// The picture in `data`, its longer side at most `pixels`. Nil when it
    /// can't be read, or is too large to decode safely.
    static func decode(_ data: Data, pixels: Int) async -> NSImage? {
        let decoded = await Task.detached(priority: .userInitiated) { Self.picture(data, pixels: pixels) }.value
        switch decoded {
        case .picture(let image): return NSImage(cgImage: image, size: .zero)
        // A drawing (SVG): made when it's drawn, at any size.
        case .other: return NSImage(data: data)
        case .none: return nil
        }
    }

    private enum Decoded: Sendable {
        case picture(CGImage)
        /// Not a format ImageIO reads.
        case other
        case none
    }

    private nonisolated static func picture(_ data: Data, pixels: Int) -> Decoded {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return .other }
        // An icon file has the same picture in several sizes.
        var (index, longest) = (0, 0)
        for candidate in 0..<min(CGImageSourceGetCount(source), 32) {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, candidate, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else { continue }
            if ImagePixelLimit.isTooLarge(width: width, height: height) { return .none }
            if max(width, height) > longest { (index, longest) = (candidate, max(width, height)) }
        }
        let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
        return image.map(Decoded.picture) ?? .none
    }
}
