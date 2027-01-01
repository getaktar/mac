@testable import Aktar
import XCTest

final class BucketCleanupTests: XCTestCase {
    private let md5A = "\"0123456789abcdef0123456789abcdef\""
    private let md5B = "\"fedcba9876543210fedcba9876543210\""

    private func object(_ key: String, _ size: Int64, etag: String? = nil, at seconds: TimeInterval = 0) -> BucketObject {
        BucketObject(key: key, size: size, lastModified: Date(timeIntervalSince1970: seconds), etag: etag)
    }

    private func record(_ key: String, page: String? = nil, hash: String? = nil, trash: String? = nil, gone: Bool = false) -> BucketCleanup.RecordInfo {
        BucketCleanup.RecordInfo(id: UUID(), objectKey: key, filename: (key as NSString).lastPathComponent, sharePageKey: page, contentHash: hash, trashKey: trash, isGone: gone)
    }

    // MARK: - Filters

    func testFilters() {
        let day = 86_400.0
        let now = Date(timeIntervalSince1970: 100 * day)
        let files = [
            object("a/old big.mov", 20_000_000, at: 10 * day), object("a/new.png", 10, at: 99 * day),
            object("b/old.png", 20, at: 10 * day), BucketObject(key: "b/no date", size: 30, lastModified: nil),
        ]
        func keys(_ filter: BucketCleanup.Filter) -> [String] {
            filter.matches(files, now: now) { $0 == "b/old.png" }.map(\.key)
        }
        XCTAssertEqual(keys(.init()), ["a/old big.mov", "b/no date", "b/old.png", "a/new.png"])
        XCTAssertEqual(keys(.init(folder: "b/")), ["b/no date", "b/old.png"])
        XCTAssertEqual(keys(.init(olderThanDays: 30)), ["a/old big.mov", "b/no date", "b/old.png"])
        XCTAssertEqual(keys(.init(largerThanMB: 20)), ["a/old big.mov"])
        XCTAssertEqual(keys(.init(onlyNotInLibrary: true)), ["a/old big.mov", "b/no date", "a/new.png"])
    }

    func testBenchmarkFilters() {
        let files = (0..<100_000).map { object("\($0 % 40)/file \($0).png", Int64(($0 * 7_919) % 1_000_003)) }
        let filter = BucketCleanup.Filter(folder: "1", largerThanMB: 0)
        let time = ContinuousClock().measure { _ = filter.matches(files) { _ in false } }
        print("BENCH clean up filter, 100000 files: \(time) each time it is worked out")
    }

    // MARK: - Duplicates

    func testPlainMD5ETagsDecideIdenticalGroups() {
        let groups = BucketCleanup.duplicateGroups([
            object("a.png", 100, etag: md5A),
            object("b.png", 100, etag: md5A),
            object("c.png", 100, etag: md5B),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].match, .identical)
        XCTAssertEqual(groups[0].objects.map(\.key), ["a.png", "b.png"])
    }

    func testMultipartETagsMakeASameSizeGroup() {
        XCTAssertNil(BucketCleanup.plainMD5("\"0123456789abcdef0123456789abcdef-3\""))
        XCTAssertNil(BucketCleanup.plainMD5(nil))
        XCTAssertEqual(BucketCleanup.plainMD5(md5A.uppercased()), "0123456789abcdef0123456789abcdef")
        let groups = BucketCleanup.duplicateGroups([
            object("a.mov", 500, etag: "\"0123456789abcdef0123456789abcdef-3\""),
            object("b.mov", 500, etag: md5A),
            object("c.mov", 500),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].match, .sameSize)
        XCTAssertEqual(groups[0].objects.count, 3)
    }

    func testZeroByteObjectsAreNeverGrouped() {
        XCTAssertTrue(BucketCleanup.duplicateGroups([object("a", 0), object("b", 0)]).isEmpty)
    }

    func testHashCheckSplitsSameSizeGroups() {
        let group = BucketCleanup.DuplicateGroup(objects: [object("a", 9), object("b", 9), object("c", 9), object("d", 9)], match: .sameSize)
        // a and b match, c differs, d couldn't be hashed (too big).
        let resolved = BucketCleanup.resolve(group, hashes: ["a": "h1", "b": "h1", "c": "h2"])
        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved[0].match, .identical)
        XCTAssertEqual(resolved[0].objects.map(\.key), ["a", "b"])

        let differ = BucketCleanup.resolve(group, hashes: ["a": "1", "b": "2", "c": "3", "d": "4"])
        XCTAssertTrue(differ.isEmpty)
    }

    func testRecordHashesAreUsedWithoutDownloading() {
        let hashes = BucketCleanup.knownHashes([record("a", hash: "h"), record("b"), record("c", hash: "x", gone: true)])
        XCTAssertEqual(hashes, ["a": "h"])
    }

    // MARK: - Select All but Newest

    func testSelectAllButNewestKeepsNewestAndUsedKeys() {
        let group = BucketCleanup.DuplicateGroup(objects: [
            object("old", 5, at: 1), object("used", 5, at: 2), object("mid", 5, at: 3), object("new", 5, at: 4),
        ], match: .identical)
        XCTAssertEqual(BucketCleanup.allButNewest(group, usedKeys: ["used"]), ["old", "mid"])
        // The newest one is used: the rest still go, the used one never.
        XCTAssertEqual(BucketCleanup.allButNewest(group, usedKeys: ["new"]), ["old", "used", "mid"])
    }

    func testSelectAllButNewestPicksNothingWhenEveryKeyIsUsed() {
        let group = BucketCleanup.DuplicateGroup(objects: [object("a", 5, at: 1), object("b", 5, at: 2)], match: .identical)
        XCTAssertTrue(BucketCleanup.allButNewest(group, usedKeys: ["a", "b"]).isEmpty)
    }

    // MARK: - Orphans

    func testOrphansSkipPagesThumbnailsTrashAndMirrorCopies() {
        let records = [
            record("shot.png", page: "shot.png.html"),
            record("gone.png", trash: ".aktar-trash/2026-12-01/gone.png", gone: true),
        ]
        let known = BucketCleanup.knownKeys(records, mirrorKeys: ["copies/report.pdf"])
        let listing = [
            object("shot.png", 10),
            object("shot.png.html", 1),
            object("lone.png", 10),
            object("lone.png.html", 1),              // page of a file that's still there
            object("deleted.png.gallery.html", 1),   // page left behind
            object("copies/report.pdf", 10),
            object(".aktar-trash/2026-12-01/gone.png", 10),
            object(".aktar/requests/x/index.html", 1),
            object("thumbs/shot.webp", 2),
        ]
        let split = BucketCleanup.split(listing, thumbnailPrefixes: ["thumbs/"], known: known)
        XCTAssertEqual(Set(split.files.map(\.key)), ["shot.png", "lone.png", "copies/report.pdf"])
        XCTAssertEqual(split.pages.map(\.key), ["deleted.png.gallery.html"])
        let orphans = BucketCleanup.orphans(files: split.files, pages: split.pages, known: known)
        XCTAssertEqual(Set(orphans.map(\.key)), ["lone.png", "deleted.png.gallery.html"])
    }

    /// A video's captions belong to it: neither a stray file nor a
    /// duplicate of another video's identical captions.
    func testCaptionsBelongToTheirFile() {
        var one = record("v/one.mp4")
        one.transcriptKey = "v/one.mp4.vtt"
        var gone = record("v/gone.mp4")
        gone.transcriptKey = "v/gone.mp4.vtt"
        let known = BucketCleanup.knownKeys([one, gone, record("subs/talk.vtt")], mirrorKeys: [])
        let listing = [
            object("v/one.mp4", 10),
            object("v/one.mp4.vtt", 229, etag: md5A),
            object("v/two.mp4", 20),
            object("v/two.mp4.vtt", 229, etag: md5A),
            object("v/gone.mp4.vtt", 229, etag: md5A),
            object("lost.mp4.vtt", 229, etag: md5A),
            object("subs/talk.vtt", 229, etag: md5A),
        ]
        let split = BucketCleanup.split(listing, thumbnailPrefixes: [], known: known)
        XCTAssertEqual(Set(split.files.map(\.key)), ["v/one.mp4", "v/two.mp4", "subs/talk.vtt"])
        XCTAssertEqual(split.pages.map(\.key), ["lost.mp4.vtt"])
        // Unknown captions of a file still there go with it when it's deleted.
        XCTAssertEqual(split.sidecars, ["v/two.mp4": ["v/two.mp4.vtt"]])
        XCTAssertTrue(BucketCleanup.duplicateGroups(split.files).isEmpty)
        XCTAssertEqual(BucketCleanup.captionsFileKey("a/b.mp4.vtt"), "a/b.mp4")
        XCTAssertNil(BucketCleanup.captionsFileKey("subs.vtt"))
        XCTAssertNil(BucketCleanup.captionsFileKey("a/b.mp4"))
    }

    func testPageFileKey() {
        XCTAssertEqual(BucketCleanup.pageFileKey("a.png.html"), "a.png")
        XCTAssertEqual(BucketCleanup.pageFileKey("a.png.gallery.html"), "a.png")
        XCTAssertEqual(BucketCleanup.pageFileKey("a.png.html.closed"), "a.png")
        XCTAssertNil(BucketCleanup.pageFileKey("a.png"))
    }

    // MARK: - Missing, largest

    func testMissingFilesLeaveOutTrashedAndDeletedRecords() {
        let records = [record("here.png"), record("gone.png"), record("trashed.png", gone: true)]
        let missing = BucketCleanup.missing(records, listed: ["here.png"])
        XCTAssertEqual(missing.map(\.objectKey), ["gone.png"])
    }

    func testLargestIsBiggestFirstAndCapped() {
        let files = (1...120).map { object("f\($0)", Int64($0)) }
        let largest = BucketCleanup.largest(files)
        XCTAssertEqual(largest.count, 100)
        XCTAssertEqual(largest.first?.key, "f120")
        XCTAssertEqual(BucketCleanup.totalSize(files), 7260)
    }
}
