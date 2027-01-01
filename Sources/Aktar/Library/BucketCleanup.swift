import Foundation

/// Clean Up for a destination's bucket (docs/bucket-cleanup.md): what a
/// scan skips, duplicate groups, files no history knows, history records
/// whose files are gone, and the largest files. Pure, so the tests run it
/// on made-up listings; `BucketCleanupModel` does the listing and deleting.
enum BucketCleanup {
    /// Files bigger than this are never downloaded to compare them.
    static let hashCheckLimit: Int64 = 200 * 1024 * 1024
    static let largestCount = 100

    /// What the scan needs to know of a history record.
    struct RecordInfo: Equatable, Sendable {
        let id: UUID
        let objectKey: String
        let filename: String
        let sharePageKey: String?
        let contentHash: String?
        let trashKey: String?
        /// In the trash or deleted already: its key isn't expected in the
        /// listing.
        let isGone: Bool
        /// The captions beside the file (`<key>.vtt`, docs/local-transcripts.md).
        var transcriptKey: String? = nil
    }

    // MARK: - Filters

    struct Filter: Equatable, Sendable {
        var folder: String?
        var olderThanDays: Int?
        var largerThanMB: Int?
        var onlyNotInLibrary = false

        /// The files that match, the largest first.
        func matches(_ files: [BucketObject], now: Date = .now, isInLibrary: (String) -> Bool) -> [BucketObject] {
            let newest = olderThanDays.map { now.addingTimeInterval(-Double($0) * 86_400) }
            let smallest = largerThanMB.map { Int64($0) * 1_000_000 }
            return files.filter { file in
                if let folder, !file.key.hasPrefix(folder) { return false }
                if let newest, let date = file.lastModified, date > newest { return false }
                if let smallest, file.size < smallest { return false }
                if onlyNotInLibrary, isInLibrary(file.key) { return false }
                return true
            }
            .sorted { $0.size > $1.size }
        }
    }

    // MARK: - Scan

    /// Keys a scan never looks at: Aktar's own folder (request pages,
    /// gallery data, History Sync), the trash, and the bucket's thumbnail
    /// folders.
    static func isSkipped(_ key: String, thumbnailPrefixes: [String]) -> Bool {
        key.hasPrefix(".aktar/") || Trash.isTrashKey(key)
            || ThumbnailKeys.isThumbnail(key, prefixes: thumbnailPrefixes)
    }

    /// A share page's file key: "a.png.html" and "a.png.gallery.html" (and
    /// a closed one's ".closed" copy) belong to "a.png"; nil for anything
    /// that isn't a page.
    static func pageFileKey(_ key: String) -> String? {
        var key = key
        if key.hasSuffix(".closed") { key.removeLast(".closed".count) }
        guard SharePages.isPageKey(key) else { return nil }
        if key.hasSuffix(".gallery.html") { return String(key.dropLast(".gallery.html".count)) }
        return String(key.dropLast(".html".count))
    }

    /// The file captions belong to: "a.mp4.vtt" belongs to "a.mp4"; nil
    /// for anything else, and for a ".vtt" whose name has no extension
    /// left (a subtitle file someone uploaded).
    static func captionsFileKey(_ key: String) -> String? {
        guard key.hasSuffix(".vtt") else { return nil }
        let file = String(key.dropLast(".vtt".count))
        let name = file.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
        return name.contains(".") ? file : nil
    }

    /// The listing split for the sections: `files` are what duplicates,
    /// largest and totals count; `pages` are share pages and captions whose
    /// file is gone and no record knows, which only show under Orphans;
    /// `sidecars` are the pages and captions no record knows of files that
    /// are still there, by file key, which go when their file is deleted.
    static func split(_ objects: [BucketObject], thumbnailPrefixes: [String], known: Set<String>) -> (files: [BucketObject], pages: [BucketObject], sidecars: [String: [String]]) {
        let kept = objects.filter { !isSkipped($0.key, thumbnailPrefixes: thumbnailPrefixes) }
        let keys = Set(kept.map(\.key))
        var files: [BucketObject] = []
        var pages: [BucketObject] = []
        var sidecars: [String: [String]] = [:]
        for object in kept {
            guard let fileKey = pageFileKey(object.key) ?? captionsFileKey(object.key) else {
                files.append(object)
                continue
            }
            if known.contains(object.key) { continue }
            if keys.contains(fileKey) {
                sidecars[fileKey, default: []].append(object.key)
                continue
            }
            pages.append(object)
        }
        return (files, pages, sidecars)
    }

    // MARK: - Duplicates

    enum Match: Equatable, Sendable {
        /// Same size and the same plain MD5 ETag, or the same SHA-256 after
        /// Check.
        case identical
        /// Same size, nothing to compare yet.
        case sameSize
    }

    struct DuplicateGroup: Identifiable, Equatable, Sendable {
        var objects: [BucketObject]
        var match: Match

        /// The keys, which no other group shares.
        var id: String { objects.map(\.key).joined(separator: "\u{0}") }
        var size: Int64 { objects.first?.size ?? 0 }
    }

    /// The ETag as a plain MD5 (32 hex digits) or nil: a multipart upload's
    /// ETag ("...-3") isn't the MD5 of the file, and other storage gives
    /// none or its own kind.
    static func plainMD5(_ etag: String?) -> String? {
        guard var value = etag?.trimmingCharacters(in: .whitespaces) else { return nil }
        if value.hasPrefix("W/") { return nil }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard value.count == 32, value.allSatisfy(\.isHexDigit) else { return nil }
        return value.lowercased()
    }

    /// Objects of the same size, grouped. Where every one of them has a
    /// plain MD5 the MD5s decide; otherwise the size group stays one
    /// "same size" group until Check compares the bytes. Empty files are
    /// never duplicates. Biggest groups (by wasted bytes) first.
    static func duplicateGroups(_ objects: [BucketObject]) -> [DuplicateGroup] {
        let bySize = Dictionary(grouping: objects.filter { $0.size > 0 }, by: \.size)
        var groups: [DuplicateGroup] = []
        for (_, sameSize) in bySize where sameSize.count > 1 {
            let md5s = sameSize.map { plainMD5($0.etag) }
            if md5s.allSatisfy({ $0 != nil }) {
                let byMD5 = Dictionary(grouping: sameSize) { plainMD5($0.etag)! }
                for (_, same) in byMD5 where same.count > 1 {
                    groups.append(DuplicateGroup(objects: sortedByKey(same), match: .identical))
                }
            } else {
                groups.append(DuplicateGroup(objects: sortedByKey(sameSize), match: .sameSize))
            }
        }
        return groups.sorted { lhs, rhs in
            let left = lhs.size * Int64(lhs.objects.count - 1)
            let right = rhs.size * Int64(rhs.objects.count - 1)
            return left != right ? left > right : lhs.id < rhs.id
        }
    }

    private static func sortedByKey(_ objects: [BucketObject]) -> [BucketObject] {
        objects.sorted { $0.key < $1.key }
    }

    /// A "same size" group after Check: split by SHA-256 into identical
    /// groups of two or more; files that match nothing leave. Keys without
    /// a hash (too big, couldn't be read) stay unchecked together.
    static func resolve(_ group: DuplicateGroup, hashes: [String: String]) -> [DuplicateGroup] {
        guard group.match == .sameSize else { return [group] }
        var result: [DuplicateGroup] = []
        let hashed = group.objects.filter { hashes[$0.key] != nil }
        let unhashed = group.objects.filter { hashes[$0.key] == nil }
        for (_, same) in Dictionary(grouping: hashed, by: { hashes[$0.key]! }) where same.count > 1 {
            result.append(DuplicateGroup(objects: sortedByKey(same), match: .identical))
        }
        if unhashed.count > 1 {
            result.append(DuplicateGroup(objects: unhashed, match: .sameSize))
        }
        return result
    }

    /// Keys whose bytes are known without a download: a record that points
    /// at the key and kept the SHA-256 of what it uploaded.
    static func knownHashes(_ records: [RecordInfo]) -> [String: String] {
        var hashes: [String: String] = [:]
        for record in records where !record.isGone {
            if let hash = record.contentHash { hashes[record.objectKey] = hash }
        }
        return hashes
    }

    /// Select All but Newest: every key of the group but the newest, except
    /// keys a record uses, which are never picked. When all of them are
    /// used, nothing is.
    static func allButNewest(_ group: DuplicateGroup, usedKeys: Set<String>) -> Set<String> {
        let unused = group.objects.filter { !usedKeys.contains($0.key) }
        guard !unused.isEmpty else { return [] }
        // The newest stays; with no dates, the first key does.
        let newest = group.objects.max { ($0.lastModified ?? .distantPast, $1.key) < ($1.lastModified ?? .distantPast, $0.key) }
        return Set(unused.map(\.key).filter { $0 != newest?.key })
    }

    // MARK: - Orphans, missing, largest

    /// Every key some record on this device stands for: its file, its page
    /// (and the page's closed copy), its trash key, and copies on this
    /// destination made for uploads elsewhere (`mirrorKeys`).
    static func knownKeys(_ records: [RecordInfo], mirrorKeys: Set<String>) -> Set<String> {
        var keys = mirrorKeys
        for record in records {
            keys.insert(record.objectKey)
            if let page = record.sharePageKey {
                keys.insert(page)
                keys.insert(SharePages.closedKey(of: page))
            }
            if let trash = record.trashKey { keys.insert(trash) }
            if let captions = record.transcriptKey { keys.insert(captions) }
        }
        return keys
    }

    /// Files no history record knows, newest first, then the share pages
    /// left behind by a file that's gone.
    static func orphans(files: [BucketObject], pages: [BucketObject], known: Set<String>) -> [BucketObject] {
        let lone = files.filter { !known.contains($0.key) }
        return (lone + pages).sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
    }

    /// Records whose file isn't in the listing (not counting ones in the
    /// trash or deleted already).
    static func missing(_ records: [RecordInfo], listed: Set<String>) -> [RecordInfo] {
        records.filter { !$0.isGone && !listed.contains($0.objectKey) }
    }

    static func largest(_ files: [BucketObject], count: Int = largestCount) -> [BucketObject] {
        Array(files.sorted { $0.size != $1.size ? $0.size > $1.size : $0.key < $1.key }.prefix(count))
    }

    static func totalSize(_ objects: [BucketObject]) -> Int64 {
        objects.reduce(0) { $0 + $1.size }
    }

    /// The file name each used key goes by in history, for the rows.
    static func usedKeys(_ records: [RecordInfo]) -> [String: String] {
        var used: [String: String] = [:]
        for record in records where !record.isGone {
            used[record.objectKey] = record.filename
        }
        return used
    }
}
