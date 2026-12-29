import AppKit
import ImageIO
import SwiftUI

/// How large a thumbnail is decoded, its longer side in pixels. They're
/// stored at up to 512 (`ThumbnailGenerator.maxPixelSize`); a list row shows
/// a sixth of that.
enum ThumbnailSize: Int, CaseIterable {
    case small = 128, medium = 256, full = 512

    /// The smallest that's sharp on a Retina screen where the thumbnail is
    /// shown `side` points wide. One that's cropped to fill its frame is
    /// larger than the frame.
    init(side: CGFloat, fills: Bool) {
        let pixels = side * 2 * (fills ? 1.5 : 1)
        self = Self.allCases.first { CGFloat($0.rawValue) >= pixels } ?? .full
    }

    /// What's kept decoded, in bytes: a few screens of each.
    var cacheLimit: Int {
        switch self {
        case .small: 16 << 20
        case .medium: 48 << 20
        case .full: 96 << 20
        }
    }
}

/// Decodes pictures off the main thread.
enum ThumbnailDecoder {
    /// The first of `files` there is.
    static func image(at files: [URL], pixels: Int) async -> CGImage? {
        await decoded { files.lazy.compactMap { CGImageSourceCreateWithURL($0 as CFURL, nil).flatMap { make($0, pixels: pixels) } }.first }
    }

    static func image(from data: Data, pixels: Int) async -> CGImage? {
        await decoded { CGImageSourceCreateWithData(data as CFData, nil).flatMap { make($0, pixels: pixels) } }
    }

    /// Not started any more once the task that asked is cancelled: a fast
    /// scroll passes hundreds.
    private static func decoded(_ make: @escaping @Sendable () -> CGImage?) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let task = Task.detached(priority: .userInitiated) { Task.isCancelled ? nil : make() }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private static func make(_ source: CGImageSource, pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }
}

/// Outside `StoredThumbnail`: nested in it, it would depend on its `Content`.
enum StoredThumbnailPhase {
    case image(Image)
    /// There is one, it's being decoded.
    case loading
    case none
}

/// An upload's thumbnail (`ThumbnailStore`) where many are on screen: it's
/// decoded in the background, at the size it's shown at. Drawing the stored
/// picture itself decodes it on the main thread, 3 ms each, which made
/// scrolling through a grid of them stutter.
struct StoredThumbnail<Content: View>: View {
    let id: UUID
    let size: ThumbnailSize
    @ViewBuilder let content: (StoredThumbnailPhase) -> Content

    @State private var last: Loaded?

    private struct Key: Hashable {
        let id: UUID
        let size: ThumbnailSize
        let version: Int
    }

    private struct Loaded {
        let key: Key
        /// Nil: it couldn't be decoded.
        let image: NSImage?
    }

    var body: some View {
        let store = ThumbnailStore.shared
        let key = Key(id: id, size: size, version: store.version(of: id))
        content(phase(key))
            .task(id: key) {
                guard last?.key != key, store.hasThumbnail(id) else { return }
                let image = await store.decode(id, size: size)
                if !Task.isCancelled { last = Loaded(key: key, image: image) }
            }
    }

    private func phase(_ key: Key) -> StoredThumbnailPhase {
        let store = ThumbnailStore.shared
        if let image = store.decoded(id, size: size) { return .image(Image(nsImage: image)) }
        // Kept while the size changes: a smaller one until the larger is there.
        if let last, last.key.id == key.id, last.key.version == key.version {
            if let image = last.image { return .image(Image(nsImage: image)) }
            if last.key == key { return .none }
        }
        return store.hasThumbnail(id) ? .loading : .none
    }
}
