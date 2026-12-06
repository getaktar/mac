import XCTest

/// A folder on this Mac as a destination (docs/more-destinations.md, "Local
/// folder"), on a temporary folder instead of a bookmarked one.
final class LocalFolderBackendTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AktarLocal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func backend(publicBaseURL: String = "") -> LocalFolderBackend {
        let config = DestinationConfig(
            name: "Folder", preset: .localFolder, accountID: nil, endpoint: root.path, region: "", bucket: "",
            publicBaseURL: publicBaseURL, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
        return LocalFolderBackend(config: config, root: root)
    }

    func testUploadCopiesThroughAPartFile() async throws {
        let file = try makeTempFile(named: "a.png", contents: Data("one".utf8))
        let result = try await backend().upload(fileURL: file, objectKey: "2026/a b.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        let target = root.appendingPathComponent("2026/a b.png")
        XCTAssertEqual(try Data(contentsOf: target), Data("one".utf8))
        XCTAssertEqual(result.publicURL, target)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("2026").path), ["a b.png"])
        // Without a Public Base URL the link is the file's own.
        XCTAssertEqual(result.publicURL.scheme, "file")
        XCTAssertFalse(backend().config.capabilities.keyLinks)
        XCTAssertFalse(backend().config.capabilities.sharePages)
    }

    func testOnlyIfNewRenamesExclusively() async throws {
        let first = try makeTempFile(named: "a.txt", contents: Data("first".utf8))
        let second = try makeTempFile(named: "a.txt", contents: Data("second".utf8))
        _ = try await backend().upload(fileURL: first, objectKey: "a.txt", contentType: "text/plain", onlyIfNew: true, progress: nil)
        do {
            _ = try await backend().upload(fileURL: second, objectKey: "a.txt", contentType: "text/plain", onlyIfNew: true, progress: nil)
            XCTFail("expected alreadyExists")
        } catch StorageError.alreadyExists {}
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8), "first")
        // The part file went with the failure.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["a.txt"])
        // Replace File writes over it.
        _ = try await backend().upload(fileURL: second, objectKey: "a.txt", contentType: "text/plain", onlyIfNew: false, progress: nil)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8), "second")
    }

    func testPublicBaseURLLinks() async throws {
        let file = try makeTempFile(named: "a.png", contents: Data("x".utf8))
        let backend = backend(publicBaseURL: "https://files.example.com")
        let result = try await backend.upload(fileURL: file, objectKey: "a b.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.publicURL.absoluteString, "https://files.example.com/a%20b.png")
        XCTAssertTrue(backend.config.capabilities.keyLinks)
        XCTAssertTrue(backend.config.capabilities.sharePages)
    }

    func testListingLeavesOutDotAndPartFilesAndShowsICloudPlaceholders() async throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("1".utf8).write(to: root.appendingPathComponent("a.png"))
        try Data("2".utf8).write(to: root.appendingPathComponent(".DS_Store"))
        try Data("3".utf8).write(to: root.appendingPathComponent(".b.png.aktar-part"))
        try Data("4".utf8).write(to: root.appendingPathComponent(".c.pdf.icloud"))
        try Data("5".utf8).write(to: root.appendingPathComponent("sub/d.txt"))
        let listing = try await backend().list(prefix: "", continuationToken: nil)
        XCTAssertEqual(listing.folders, ["sub/"])
        XCTAssertEqual(listing.objects.map(\.key), ["a.png", "c.pdf"])
        let all = try await backend().listRecursively(prefix: "", continuationToken: nil)
        XCTAssertEqual(all.objects.map(\.key).sorted(), ["a.png", "c.pdf", "sub/d.txt"])
        let info = try await backend().objectInfo(key: "sub/d.txt")
        XCTAssertEqual(info?.size, 1)
        let missing = try await backend().objectExists(key: "nope.png")
        XCTAssertFalse(missing)
    }

    func testDeleteCopyAndMove() async throws {
        try Data("x".utf8).write(to: root.appendingPathComponent("a.png"))
        try await backend().copy(from: "a.png", to: "b/a.png")
        try await backend().move(from: "a.png", to: "c/a.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("b/a.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("c/a.png").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("a.png").path))
        // A folder only goes when it's empty; a missing file is done.
        try await backend().delete(objectKey: "b/")
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("b/a.png").path))
        try await backend().delete(objectKey: "b/a.png")
        try await backend().delete(objectKey: "b/a.png")
        try await backend().delete(objectKey: "b/")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("b").path))
    }

    func testKeysCantLeaveTheFolder() async throws {
        let file = try makeTempFile(named: "a.png", contents: Data("x".utf8))
        for key in ["../a.png", "a/../../b.png", "/etc/x", "a//b.png", "a\\b.png"] {
            do {
                _ = try await backend().upload(fileURL: file, objectKey: key, contentType: "image/png", onlyIfNew: false, progress: nil)
                XCTFail(key)
            } catch {}
        }
        XCTAssertTrue(REST.isSafeKey("a/b/c.png"))
        XCTAssertTrue(REST.isSafeKey("a/b/"))
    }

    func testWatchedFolderOverlap() {
        XCTAssertTrue(LocalFolderBackend.overlapsWatchedFolder("/Users/me/Desktop/Shots", watched: ["/Users/me/Desktop"]))
        XCTAssertTrue(LocalFolderBackend.overlapsWatchedFolder("/Users/me/Desktop", watched: ["/Users/me/Desktop/Shots"]))
        XCTAssertFalse(LocalFolderBackend.overlapsWatchedFolder("/Users/me/Desktop2", watched: ["/Users/me/Desktop"]))
        XCTAssertFalse(LocalFolderBackend.overlapsWatchedFolder("/Users/me/Sites", watched: []))
        XCTAssertTrue(LocalFolderBackend.isSyncedFolder("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Aktar"))
    }

    func testAFolderThatIsGoneSaysChooseAgain() async {
        let config = DestinationConfig(
            name: "Gone", preset: .localFolder, accountID: nil, endpoint: "/nonexistent/aktar-\(UUID().uuidString)", region: "", bucket: "",
            publicBaseURL: "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
        do {
            _ = try await LocalFolderBackend(config: config).list(prefix: "", continuationToken: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Choose the folder again"))
        }
    }
}
