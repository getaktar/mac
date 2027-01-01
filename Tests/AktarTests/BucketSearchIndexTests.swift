import XCTest

final class BucketSearchIndexTests: XCTestCase {
    private func object(_ key: String) -> BucketObject { BucketObject(key: key, size: 1, lastModified: nil) }

    private func listing(_ keys: [String], folders: [String] = [], more: Bool = true) -> BucketListing {
        BucketListing(prefix: "", folders: folders, objects: keys.map(object), nextContinuationToken: more ? "more" : nil)
    }

    private func pages(_ count: Int, of size: Int = 1_000) -> [BucketListing] {
        (0..<count).map { page in
            listing((0..<size).map { "20\(20 + page % 7)/\(page)/album \(($0 / 50))/IMG_\(page * size + $0).png" }, more: page < count - 1)
        }
    }

    /// What pages bring one by one is what a search over all of it finds.
    func testPagesAddUpToAFullSearch() {
        for query in ["img_10", "ALBUM 1", "2023", "png", "nothing", "3"] {
            var index = BucketSearchIndex(prefix: "")
            var shown = BucketSearchIndex.Found()
            for listing in pages(12, of: 200) {
                let found = index.add(BucketSearchIndex.page(listing, under: "", hidden: [], query: query))
                shown.objects += found.objects
                shown.folders = BucketSearchIndex.merge(shown.folders, found.folders)
            }
            XCTAssertTrue(index.isComplete)
            XCTAssertEqual(shown, index.search(query, limit: .max), query)
            XCTAssertEqual(index.search(query, limit: 5).objects, Array(shown.objects.prefix(5)))
        }
    }

    func testFoldersAndWhatIsHidden() {
        var index = BucketSearchIndex(prefix: "a/")
        let found = index.add(BucketSearchIndex.page(
            listing(["a/b/c/file.png", "a/b/c/other.png", "a/file.png", "a/.thumbs/file.png", Trash.prefix + "file.png"], folders: ["a/files/", "a/.thumbs/"], more: false),
            under: "a/", hidden: ["a/.thumbs/"], query: "file"
        ))
        XCTAssertEqual(found.objects.map(\.key), ["a/b/c/file.png", "a/file.png"])
        XCTAssertEqual(found.folders, ["a/files/"])
        XCTAssertEqual(index.folders, ["a/b/", "a/b/c/", "a/files/"])
        XCTAssertEqual(index.objects.count, 3)
        // The same folder on the next page isn't new.
        XCTAssertEqual(index.add(BucketSearchIndex.page(listing(["a/files/x"]), under: "a/", hidden: [], query: "file")).folders, [])
    }

    func testChanges() {
        var index = BucketSearchIndex(prefix: "")
        _ = index.add(BucketSearchIndex.page(listing(["a.png", "b.png", "c.png"]), under: "", hidden: [], query: ""))
        index.add(object("a.png"))
        index.add(object("new/d.png"))
        index.remove(["b.png", "not there"])
        XCTAssertEqual(index.objects.map(\.key), ["c.png", "a.png", "new/d.png"])
        XCTAssertEqual(index.folders, ["new/"])
        index.add(folder: "empty/")
        XCTAssertEqual(index.search("empty", limit: 10).folders, ["empty/"])
    }

    func testMerge() {
        XCTAssertEqual(BucketSearchIndex.merge([], ["a"]), ["a"])
        XCTAssertEqual(BucketSearchIndex.merge(["b", "d"], ["a", "c", "e"]), ["a", "b", "c", "d", "e"])
    }

    /// Printed, not asserted. "Before" is how the browser did it: every page
    /// matched all folders again, and each deletion went through the index.
    func testBenchmark() {
        let query = "img_1"
        let pages = pages(100)
        let clock = ContinuousClock()
        var folders = Set<String>()
        var results: [String] = []
        let before = clock.measure {
            for page in pages {
                for object in page.objects { folders.formUnion(BucketSearchIndex.folders(containing: object.key, under: "")) }
                _ = page.objects.filter { $0.name.localizedStandardContains(query) }
                results = folders.filter { BucketSearchIndex.displayName(ofFolder: $0).localizedStandardContains(query) }.sorted()
            }
        }
        var index = BucketSearchIndex(prefix: "")
        var background = Duration.zero, main = Duration.zero
        for listing in pages {
            var page: BucketSearchIndex.Page?
            background += clock.measure { page = BucketSearchIndex.page(listing, under: "", hidden: [], query: query) }
            main += clock.measure { _ = index.add(page!) }
        }
        XCTAssertEqual(results, index.search(query, limit: 10).folders)
        let full = clock.measure { _ = index.search(query, limit: 2_000) }
        let nothing = clock.measure { _ = index.search("zzz", limit: 2_000) }
        let gone = Set(index.objects.prefix(200).map(\.key))
        var one = index.objects, together = index
        let each = clock.measure { for key in gone { one.removeAll { $0.key == key } } }
        let batch = clock.measure { together.remove(gone) }
        XCTAssertEqual(one.count, together.objects.count)
        print("BENCH bucket search, 100 pages of 1000: main thread before \(before), after \(main) (background \(background))")
        print("BENCH bucket search, new query over 100000 keys: \(full), without a match \(nothing), on the main thread before, in the background after")
        print("BENCH bucket search, 200 deletions from 100000 keys: before \(each), after \(batch) per batch")
    }
}
