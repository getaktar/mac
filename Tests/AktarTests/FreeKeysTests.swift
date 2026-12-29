import XCTest

/// Names for files dropped into a bucket's folder.
final class FreeKeysTests: XCTestCase {
    /// A bucket that counts what it's asked.
    private actor Bucket {
        let keys: Set<String>
        var pageSize = 1000
        var listingFails = false
        /// A file system: "A.png" and "a.png" are the same file.
        var ignoresCase = false
        private(set) var lists = 0
        private(set) var asked: [String] = []

        init(_ keys: Set<String>, pageSize: Int = 1000, listingFails: Bool = false, ignoresCase: Bool = false) {
            self.keys = keys
            self.pageSize = pageSize
            self.listingFails = listingFails
            self.ignoresCase = ignoresCase
        }

        func list(_ prefix: String) throws -> BucketListing {
            lists += 1
            if listingFails { throw URLError(.timedOut) }
            var folders = Set<String>(), objects: [BucketObject] = []
            for key in keys.sorted() where key.hasPrefix(prefix) {
                let rest = key.dropFirst(prefix.count)
                if let slash = rest.firstIndex(of: "/") {
                    folders.insert(prefix + rest[...slash])
                } else {
                    objects.append(BucketObject(key: key, size: 1, lastModified: nil))
                }
            }
            return BucketListing(prefix: prefix, folders: folders.sorted(), objects: Array(objects.prefix(pageSize)),
                                 nextContinuationToken: objects.count > pageSize ? "more" : nil)
        }

        func exists(_ key: String) -> Bool {
            asked.append(key)
            return ignoresCase ? keys.contains { $0.lowercased() == key.lowercased() } : keys.contains(key)
        }
    }

    private func keys(_ bucket: Bucket, _ files: [String], root: String? = nil, claimed: Set<String> = []) async throws -> [String] {
        let free = FreeKeys(list: { try await bucket.list($0) }, exists: { await bucket.exists($0) })
        let wanted = files.map { path -> FreeKeys.File in
            let folder = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
            return FreeKeys.File(folder: folder, name: String(path.dropFirst(folder.count)))
        }
        return try await free.keys(for: wanted, root: root, claimed: claimed)
    }

    private func photos(_ folder: String, _ count: Int = 20) -> [String] { (0..<count).map { "\(folder)\($0).png" } }

    func testANewFolderTakesOneRequest() async throws {
        let bucket = Bucket(["other/0.png"])
        let files = photos("Photos/") + photos("Photos/sub/")
        let result = try await keys(bucket, files, root: "Photos/")
        XCTAssertEqual(result, files)
        let (lists, asked) = await (bucket.lists, bucket.asked)
        XCTAssertEqual(lists, 1)
        XCTAssertEqual(asked, [])
    }

    func testTakenNamesGetANumber() async throws {
        let bucket = Bucket(["Photos/3.png", "Photos/3 2.png", "Photos/5.png"])
        let files = photos("Photos/")
        let result = try await keys(bucket, files, root: "Photos/")
        var expected = files
        expected[3] = "Photos/3 3.png"
        expected[5] = "Photos/5 2.png"
        XCTAssertEqual(result, expected)
        let asked = await bucket.asked
        XCTAssertEqual(Set(asked), ["Photos/3.png", "Photos/3 2.png", "Photos/5.png"])
    }

    func testOnlyTheStorageKnowsIfTwoSpellingsAreOneFile() async throws {
        let files = photos("") + ["Photo.png", "notes"]
        let apart = try await keys(Bucket(["photo.png", "notes/a.txt"]), files)
        XCTAssertEqual(apart, files)
        let same = try await keys(Bucket(["photo.png"], ignoresCase: true), files)
        XCTAssertEqual(same, photos("") + ["Photo 2.png", "notes"])
    }

    func testAFolderWithMoreThanAPageIsAsked() async throws {
        let bucket = Bucket(Set(photos("a/", 30)), pageSize: 10)
        let result = try await keys(bucket, ["a/29.png"] + (100..<110).map { "a/\($0).png" })
        XCTAssertEqual(result.first, "a/29 2.png")
        XCTAssertEqual(result.last, "a/109.png")
    }

    func testAFailedListingAsksForEach() async throws {
        let bucket = Bucket(["Photos/3.png"], listingFails: true)
        let result = try await keys(bucket, photos("Photos/"), root: "Photos/")
        XCTAssertEqual(result[3], "Photos/3 2.png")
        let asked = await bucket.asked.count
        XCTAssertEqual(asked, 21)
    }

    func testSameNamesInOneDropAndEarlierOnes() async throws {
        let result = try await keys(Bucket([]), ["a.png", "a.png", "b", "b", "c.png"], claimed: ["c.png"])
        XCTAssertEqual(result, ["a.png", "a 2.png", "b", "b 2", "c 2.png"])
    }

    func testHiddenFilesAreAlwaysAsked() async throws {
        let bucket = Bucket(["x/.env"])
        let result = try await keys(bucket, photos("x/") + ["x/.env"])
        XCTAssertEqual(result.last, "x/.env 2")
    }
}
