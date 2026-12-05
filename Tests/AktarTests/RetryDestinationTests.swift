import XCTest

/// docs/capture-and-instant-links.md, "Retry after editing the
/// destination": a job that starts again takes its destination as it is
/// now, and keeps its copied link only while that link still opens the
/// file there.
final class RetryDestinationTests: XCTestCase {
    private static let credentials = StorageCredentials(accessKeyId: "AKIAEXAMPLE", secretAccessKey: "secret", sessionToken: nil)

    private static func destination(
        id: UUID = UUID(),
        preset: ProviderPreset = .minIO,
        endpoint: String = "https://s3.example.com",
        bucket: String = "shots",
        publicBaseURL: String = "https://files.example.com",
        pathStyle: Bool = true
    ) -> DestinationConfig {
        var config = DestinationConfig(
            name: "D", preset: preset, endpoint: endpoint, region: "us-east-1", bucket: bucket,
            publicBaseURL: publicBaseURL, objectPathTemplate: "{short}.{ext}", forcePathStyle: pathStyle, isDefault: false
        )
        config.id = id
        return config
    }

    private static func early(_ link: String, key: String = "aB3dE5f.png", pageKey: String? = nil, temporary: Bool = false) -> EarlyLink {
        EarlyLink(
            objectKey: key, link: URL(string: link)!, temporaryExpiresAt: temporary ? Date.now.addingTimeInterval(3600) : nil,
            copiedText: link, pageKey: pageKey
        )
    }

    // MARK: - Keep or drop the copied link

    func testSamePublicLinkIsKept() {
        let destination = Self.destination()
        XCTAssertTrue(Self.early("https://files.example.com/aB3dE5f.png").stillMatches(destination))
        // A trailing slash on the base makes the same link.
        var slashed = destination
        slashed.publicBaseURL = "https://files.example.com/"
        XCTAssertTrue(Self.early("https://files.example.com/aB3dE5f.png").stillMatches(slashed))
        // Only the link matters: a new endpoint behind the same public URL keeps it.
        var moved = destination
        moved.endpoint = "https://s3.other.example.com"
        XCTAssertTrue(Self.early("https://files.example.com/aB3dE5f.png").stillMatches(moved))
    }

    func testChangedPublicURLDropsTheLink() {
        var destination = Self.destination()
        destination.publicBaseURL = "https://cdn.example.com/shots"
        XCTAssertFalse(Self.early("https://files.example.com/aB3dE5f.png").stillMatches(destination))
    }

    func testSharePageLinkIsComparedForThePage() {
        let page = SharePages.pageKey(forFileKey: "aB3dE5f.png")
        let link = PublicURLResolver.resolve(baseURL: "https://files.example.com", objectKey: page)!.absoluteString
        XCTAssertTrue(Self.early(link, pageKey: page).stillMatches(Self.destination()))
        XCTAssertFalse(Self.early(link, pageKey: page).stillMatches(Self.destination(publicBaseURL: "https://new.example.com")))
    }

    func testTemporaryLinksAreComparedWithoutTheirSignature() async throws {
        var destination = Self.destination()
        destination.temporaryLink = .hour
        let signed = try await S3Provider(config: destination, credentials: Self.credentials).temporaryURL(for: "aB3dE5f.png", expiresIn: 3600)
        XCTAssertTrue(Self.early(signed.absoluteString, temporary: true).stillMatches(destination))

        // Another bucket, endpoint or addressing style: the signed link points elsewhere.
        var otherBucket = destination
        otherBucket.bucket = "other"
        XCTAssertFalse(Self.early(signed.absoluteString, temporary: true).stillMatches(otherBucket))
        var otherEndpoint = destination
        otherEndpoint.endpoint = "https://s3.new.example.com"
        XCTAssertFalse(Self.early(signed.absoluteString, temporary: true).stillMatches(otherEndpoint))

        // Virtual hosted links too.
        var hosted = Self.destination(endpoint: "s3.us-east-1.amazonaws.com", pathStyle: false)
        hosted.temporaryLink = .day
        let hostedLink = try await S3Provider(config: hosted, credentials: Self.credentials).temporaryURL(for: "aB3dE5f.png", expiresIn: 60)
        XCTAssertTrue(Self.early(hostedLink.absoluteString, temporary: true).stillMatches(hosted))

        // Temporary links turned off (or on): the copied kind of link isn't the one it would get.
        XCTAssertFalse(Self.early(signed.absoluteString, temporary: true).stillMatches(Self.destination()))
        XCTAssertFalse(Self.early("https://files.example.com/aB3dE5f.png").stillMatches(destination))
    }

    func testCustomUploaderNeverKeepsAnEarlyLink() {
        let destination = Self.destination(preset: .customHTTP)
        XCTAssertFalse(Self.early("https://files.example.com/aB3dE5f.png").stillMatches(destination))
    }

    // MARK: - Which destination

    func testRetryTakesTheDestinationAsItIsNow() {
        let id = UUID()
        let snapshot = Self.destination(id: id, publicBaseURL: "https://old.example.com")
        let current = Self.destination(id: id, publicBaseURL: "https://new.example.com")
        let others = [Self.destination(), current]

        let plain = RetryDestination.plan(snapshot: snapshot, destinations: others, earlyLink: nil)
        XCTAssertEqual(plain.destination.publicBaseURL, "https://new.example.com")
        XCTAssertTrue(plain.keepsEarlyLink)

        let pinned = RetryDestination.plan(snapshot: snapshot, destinations: others, earlyLink: Self.early("https://old.example.com/aB3dE5f.png"))
        XCTAssertEqual(pinned.destination.publicBaseURL, "https://new.example.com")
        XCTAssertFalse(pinned.keepsEarlyLink)

        var renamed = snapshot
        renamed.name = "Renamed"
        let same = RetryDestination.plan(snapshot: snapshot, destinations: [renamed], earlyLink: Self.early("https://old.example.com/aB3dE5f.png"))
        XCTAssertEqual(same.destination.name, "Renamed")
        XCTAssertTrue(same.keepsEarlyLink)
    }

    func testRemovedDestinationKeepsTheSnapshot() {
        let snapshot = Self.destination(publicBaseURL: "https://old.example.com")
        let plan = RetryDestination.plan(snapshot: snapshot, destinations: [Self.destination()], earlyLink: Self.early("https://old.example.com/aB3dE5f.png"))
        XCTAssertEqual(plan.destination, snapshot)
        XCTAssertTrue(plan.keepsEarlyLink)
    }

    // MARK: - Outbox

    /// An upload continued from the outbox reads its file from there: its
    /// pin goes, its file stays, and a new pin reuses that file.
    @MainActor
    func testUnpinKeepsAFileReadFromTheOutbox() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RetryDestinationTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outbox = UploadOutbox(directory: root.appendingPathComponent("Outbox", isDirectory: true))
        let source = root.appendingPathComponent("shot.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("png".utf8).write(to: source)

        let id = UUID()
        var entry = OutboxEntry(
            id: id, destinationID: UUID(), originalFilename: "shot.png", storedName: "shot.png", expiryDays: nil,
            shortLinkOverride: nil, earlyLink: Self.early("https://files.example.com/aB3dE5f.png"), firstAttemptAt: .now, failure: nil
        )
        let saved = await outbox.save(entry, file: source)
        XCTAssertTrue(saved)
        let kept = outbox.fileURL(for: entry)

        outbox.unpin(id, keepingFile: kept)
        XCTAssertFalse(outbox.contains(id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))

        entry.earlyLink = Self.early("https://new.example.com/second.png", key: "second.png")
        let pinnedAgain = await outbox.save(entry, file: kept)
        XCTAssertTrue(pinnedAgain)
        XCTAssertEqual(outbox.load().map(\.entry.earlyLink.objectKey), ["second.png"])

        // A file from elsewhere: the whole entry goes.
        outbox.unpin(id, keepingFile: source)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }
}
