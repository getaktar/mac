import Foundation

/// The keys a bucket search has listed so far. S3 can't search, so names are
/// matched here; matching (with the locale's rules) is what takes time, and
/// it's done off the main thread on plain values.
struct BucketSearchIndex: Sendable {
    let prefix: String
    private(set) var objects: [BucketObject] = []
    private(set) var folders: Set<String> = []
    private(set) var nextContinuationToken: String?
    private(set) var isComplete = false

    struct Found: Sendable, Equatable {
        var objects: [BucketObject] = []
        /// Sorted.
        var folders: [String] = []
    }

    /// One page of the listing, already matched.
    struct Page: Sendable {
        fileprivate let objects: [BucketObject]
        fileprivate let folders: Set<String>
        fileprivate let found: Found
        fileprivate let nextContinuationToken: String?
    }

    init(prefix: String) {
        self.prefix = prefix
    }

    /// Everything listed that matches `query`.
    func search(_ query: String, limit: Int) -> Found {
        Found(
            objects: Array(objects.lazy.filter { $0.name.localizedStandardContains(query) }.prefix(limit)),
            folders: folders.filter { Self.displayName(ofFolder: $0).localizedStandardContains(query) }.sorted()
        )
    }

    /// `hidden`: the folders a browser never shows (thumbnails, sync).
    static func page(_ listing: BucketListing, under prefix: String, hidden: [String], query: String) -> Page {
        let objects = listing.objects.filter { !ThumbnailKeys.isThumbnail($0.key, prefixes: hidden) && !Trash.isTrashKey($0.key) }
        var folders = Set(listing.folders.filter { !ThumbnailKeys.isHiddenFolder($0, prefixes: hidden) && !Trash.isTrashKey($0) })
        // Neighbours in a listing are mostly in the same folder.
        var last: Substring?
        for object in objects {
            let folder = object.key.lastIndex(of: "/").map { object.key[...$0] }
            if folder == last { continue }
            last = folder
            folders.formUnion(Self.folders(containing: object.key, under: prefix))
        }
        let found = Found(
            objects: objects.filter { $0.name.localizedStandardContains(query) },
            folders: folders.filter { displayName(ofFolder: $0).localizedStandardContains(query) }.sorted()
        )
        return Page(objects: objects, folders: folders, found: found, nextContinuationToken: listing.nextContinuationToken)
    }

    /// Adds the page and gives what `search` would find now that it didn't
    /// before.
    mutating func add(_ page: Page) -> Found {
        var found = page.found
        found.folders.removeAll(where: folders.contains)
        objects += page.objects
        folders.formUnion(page.folders)
        nextContinuationToken = page.nextContinuationToken
        isComplete = page.nextContinuationToken == nil
        return found
    }

    /// Puts an object uploaded meanwhile last, in place of one with its key.
    mutating func add(_ object: BucketObject) {
        objects.removeAll { $0.key == object.key }
        objects.append(object)
        folders.formUnion(Self.folders(containing: object.key, under: prefix))
    }

    mutating func add(folder: String) {
        folders.insert(folder)
    }

    mutating func remove(_ keys: Set<String>) {
        objects.removeAll { keys.contains($0.key) }
    }

    /// Two sorted lists as one.
    static func merge(_ a: [String], _ b: [String]) -> [String] {
        guard !a.isEmpty, !b.isEmpty else { return a + b }
        var result: [String] = []
        result.reserveCapacity(a.count + b.count)
        var (i, j) = (0, 0)
        while i < a.count, j < b.count {
            if b[j] < a[i] { result.append(b[j]); j += 1 } else { result.append(a[i]); i += 1 }
        }
        return result + a[i...] + b[j...]
    }

    static func displayName(ofFolder folder: String) -> String {
        String(folder.dropLast().split(separator: "/", omittingEmptySubsequences: false).last ?? "")
    }

    /// The folders between `prefix` and `key`, e.g. "a/" and "a/b/" for
    /// "a/b/c.png" under the bucket root.
    static func folders(containing key: String, under prefix: String) -> [String] {
        guard key.hasPrefix(prefix) else { return [] }
        var result: [String] = []
        var running = prefix
        let components = key.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).dropLast()
        for component in components {
            running += component + "/"
            result.append(running)
        }
        return result
    }
}
