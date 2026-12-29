import AppKit
import Foundation
import ImageIO
import Observation

/// History is metadata-first: the original uploaded file is never copied
/// permanently, only a small thumbnail. They're kept next to the history
/// in Application Support rather than in Caches, which the system or a
/// cleaner app may empty: the file they were made from is usually gone,
/// so one that's deleted can't simply be made again.
///
/// Observable through `revision`, so rows show a thumbnail as soon as it's
/// made (they're made while the upload's link is already copied).
@MainActor
@Observable
final class ThumbnailStore {
    static let shared = ThumbnailStore()

    private(set) var revision = 0

    @ObservationIgnored private let directory: URL
    /// Opened, and decoded once something draws them: about a megabyte each.
    @ObservationIgnored private let images: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 32
        return cache
    }()
    /// Decoded in the background (`StoredThumbnail`), by the size they were
    /// decoded at.
    @ObservationIgnored private let decoded = Dictionary(uniqueKeysWithValues: ThumbnailSize.allCases.map { size in
        let cache = NSCache<NSUUID, NSImage>()
        cache.totalCostLimit = size.cacheLimit
        return (size, cache)
    })
    /// How often each thumbnail, and how often all of them, changed since
    /// launch.
    @ObservationIgnored private var changes: [UUID: Int] = [:]
    @ObservationIgnored private var clears = 0
    /// IDs looked up on disk with nothing there, so rows that show icons
    /// don't touch the disk on every redraw.
    @ObservationIgnored private var missing: Set<UUID> = []
    /// Width over height of the thumbnails asked about so far.
    @ObservationIgnored private var aspects: [UUID: CGFloat] = [:]

    private init() {
        let manager = FileManager.default
        directory = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.moveOldThumbnails(to: directory)
    }

    /// The thumbnail itself. It's decoded when it's first drawn: where many
    /// are on screen, `StoredThumbnail` does that in the background.
    func image(for id: UUID) -> NSImage? {
        _ = revision
        if let image = images.object(forKey: id as NSUUID) { return image }
        guard !missing.contains(id) else { return nil }
        guard let image = fileURLs(for: id).lazy.compactMap({ NSImage(contentsOf: $0) }).first else {
            missing.insert(id)
            return nil
        }
        images.setObject(image, forKey: id as NSUUID)
        return image
    }

    /// Whether there is one, without opening it.
    func hasThumbnail(_ id: UUID) -> Bool {
        _ = revision
        if images.object(forKey: id as NSUUID) != nil { return true }
        guard !missing.contains(id) else { return false }
        if Self.isThere(fileURLs(for: id)) { return true }
        missing.insert(id)
        return false
    }

    /// Goes up when the upload's own thumbnail changes.
    func version(of id: UUID) -> Int {
        _ = revision
        return clears + (changes[id] ?? 0)
    }

    /// One that was decoded before, at this size.
    func decoded(_ id: UUID, size: ThumbnailSize) -> NSImage? {
        decoded[size]?.object(forKey: id as NSUUID)
    }

    /// Decodes the thumbnail off the main thread. Nil without one, or when
    /// it changed meanwhile: whoever asked is asking again.
    func decode(_ id: UUID, size: ThumbnailSize) async -> NSImage? {
        if let image = decoded(id, size: size) { return image }
        guard !missing.contains(id) else { return nil }
        let version = version(of: id)
        guard let image = await ThumbnailDecoder.image(at: fileURLs(for: id), pixels: size.rawValue), version == self.version(of: id) else { return nil }
        let result = NSImage(cgImage: image, size: .zero)
        decoded[size]?.setObject(result, forKey: id as NSUUID, cost: image.bytesPerRow * image.height)
        return result
    }

    /// The Library was closed: nothing shows them any more.
    func releaseDecoded() {
        images.removeAllObjects()
        decoded.values.forEach { $0.removeAllObjects() }
    }

    private func forget(_ id: UUID) {
        images.removeObject(forKey: id as NSUUID)
        decoded.values.forEach { $0.removeObject(forKey: id as NSUUID) }
        aspects[id] = nil
        changes[id, default: 0] += 1
    }

    /// Width over height of a thumbnail, from its file's header: the
    /// picture itself isn't opened. Nil without one, or, unless
    /// `readingFile`, when it hasn't been asked about before.
    func aspect(for id: UUID, readingFile: Bool = true) -> CGFloat? {
        _ = revision
        if let aspect = aspects[id] { return aspect }
        guard readingFile, !missing.contains(id), let aspect = Self.aspect(of: fileURLs(for: id)) else { return nil }
        aspects[id] = aspect
        return aspect
    }

    /// Finds out `aspect` for these ahead of time, off the main thread.
    /// Whether it learned anything new.
    func readAspects(of ids: [UUID]) async -> Bool {
        let unknown = ids.filter { aspects[$0] == nil && !missing.contains($0) }.map { (id: $0, files: fileURLs(for: $0)) }
        guard !unknown.isEmpty else { return false }
        let revision = revision
        let (read, none) = await Task.detached(priority: .userInitiated) {
            var read: [UUID: CGFloat] = [:]
            var none: Set<UUID> = []
            for entry in unknown {
                if let aspect = Self.aspect(of: entry.files) {
                    read[entry.id] = aspect
                } else if !Self.isThere(entry.files) {
                    none.insert(entry.id)
                }
            }
            return (read, none)
        }.value
        // Changed meanwhile: whoever asked is asking again.
        guard revision == self.revision else { return false }
        missing.formUnion(none)
        aspects.merge(read) { _, new in new }
        return !read.isEmpty
    }

    private nonisolated static func isThere(_ files: [URL]) -> Bool {
        files.contains { Darwin.access($0.path, F_OK) == 0 }
    }

    private nonisolated static func aspect(of files: [URL]) -> CGFloat? {
        for file in files {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
                  let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 else { continue }
            return width / height
        }
        return nil
    }

    /// WebP, or PNG (made by versions before 0.13, or when WebP couldn't
    /// be encoded).
    func store(_ data: Data, for id: UUID) {
        let isWebP = ThumbnailGenerator.isWebP(data)
        let target = isWebP ? fileURLs(for: id)[0] : fileURLs(for: id)[1]
        do {
            try data.write(to: target, options: .atomic)
        } catch {
            return
        }
        try? FileManager.default.removeItem(at: isWebP ? fileURLs(for: id)[1] : fileURLs(for: id)[0])
        try? FileManager.default.removeItem(at: unavailableURL(for: id))
        forget(id)
        missing.remove(id)
        revision += 1
    }

    func remove(for id: UUID) {
        remove([id])
    }

    func remove(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids {
            for url in fileURLs(for: id) + [unavailableURL(for: id)] {
                try? FileManager.default.removeItem(at: url)
            }
            forget(id)
            missing.insert(id)
        }
        revision += 1
    }

    /// Settings > General > Clear: every thumbnail of every upload, and
    /// what couldn't be made, so it's tried again when shown.
    func removeAll() {
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] {
            try? manager.removeItem(at: directory.appendingPathComponent(name))
        }
        releaseDecoded()
        aspects = [:]
        missing = []
        clears += 1
        revision += 1
    }

    /// Space taken by the thumbnails of uploads and of bucket files.
    static func diskUsage() async -> Int64 {
        let folders = [
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Aktar/Thumbnails", isDirectory: true),
            RemoteThumbnailLoader.cacheDirectory,
        ]
        return await Task.detached(priority: .utility) {
            folders.reduce(0) { $0 + Self.size(of: $1) }
        }.value
    }

    private nonisolated static func size(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            let values = try? file.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }

    /// Remembers that no thumbnail could be made for this upload, so it
    /// isn't tried again (which could mean downloading the file).
    func markUnavailable(_ id: UUID) {
        FileManager.default.createFile(atPath: unavailableURL(for: id).path, contents: nil)
    }

    func isUnavailable(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: unavailableURL(for: id).path)
    }

    private func fileURLs(for id: UUID) -> [URL] {
        ["webp", "png"].map { directory.appendingPathComponent("\(id.uuidString).\($0)") }
    }

    private func unavailableURL(for id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).none")
    }

    /// Versions before 0.13 kept them in Caches.
    private static func moveOldThumbnails(to directory: URL) {
        let manager = FileManager.default
        let old = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        guard let names = try? manager.contentsOfDirectory(atPath: old.path) else { return }
        for name in names where name.hasSuffix(".png") {
            let target = directory.appendingPathComponent(name)
            if !manager.fileExists(atPath: target.path) {
                try? manager.moveItem(at: old.appendingPathComponent(name), to: target)
            }
        }
        try? manager.removeItem(at: old)
    }
}
