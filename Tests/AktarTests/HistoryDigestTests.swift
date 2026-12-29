import SwiftData
import XCTest

/// What the Finder extension's index and the widgets read from the history
/// in the background (docs/checks-and-extras.md, parts 5 and 6).
@MainActor
final class HistoryDigestTests: XCTestCase {
    private var container: ModelContainer!
    private let now = Date(timeIntervalSince1970: 1_796_904_000)
    private let bucket = UUID()

    override func setUp() async throws {
        let schema = LibraryStoreTests.schema
        container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }

    @discardableResult
    private func upload(_ name: String, bytes: Int = 10, daysAgo: Double = 0, destination: UUID? = nil,
                        change: (UploadRecord) -> Void = { _ in }) -> UploadRecord {
        let record = UploadRecord(localFilename: name, objectKey: name, publicURLString: "https://cdn.example.com/\(name)",
                                  destinationID: destination ?? bucket, destinationName: "R2", mimeType: "image/png", byteSize: bytes,
                                  createdAt: now.addingTimeInterval(-daysAgo * 86_400))
        change(record)
        container.mainContext.insert(record)
        return record
    }

    private func shorten(_ record: UploadRecord, _ url: String, daysAgo: Double, status: ShortLinkStatus = .active, expiresAt: Date? = nil) {
        let link = ShortLink(uploadID: record.id, provider: "dub", providerName: "Dub", providerId: nil, domain: nil, shortUrl: url,
                             targetUrl: record.publicURLString, createdAt: now.addingTimeInterval(-daysAgo * 86_400), expiresAt: expiresAt)
        link.status = status
        container.mainContext.insert(link)
    }

    /// Read in a context of its own, as the app does.
    private func localFiles(_ paths: [UUID: String]) async throws -> HistoryDigest.LocalFiles {
        try container.mainContext.save()
        let now = now
        return await HistoryDigest.read(container) { HistoryDigest.localFiles(paths, in: $0, now: now) }
    }

    func testLocalFilesHaveTheirNewestShortLink() async throws {
        let plain = upload("plain.png", daysAgo: 2)
        let short = upload("short.png")
        shorten(short, "https://dub.sh/old", daysAgo: 3)
        shorten(short, "https://dub.sh/new", daysAgo: 1)
        shorten(short, "https://dub.sh/deleted", daysAgo: 0, status: .deleted)
        shorten(short, "https://dub.sh/expired", daysAgo: 0, expiresAt: now.addingTimeInterval(-1))
        let found = try await localFiles([plain.id: "/Users/a/plain.png", short.id: "/Users/a/short.png"])
        XCTAssertEqual(found.missing, [])
        let entries = Dictionary(uniqueKeysWithValues: found.files.map { ($0.entry.path, $0) })
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries["/Users/a/plain.png"]?.entry, FinderIndex.Entry(
            path: "/Users/a/plain.png", state: .uploaded, id: plain.id.uuidString, link: "https://cdn.example.com/plain.png",
            shortLink: nil, temporaryLinks: false, date: plain.createdAt))
        XCTAssertEqual(entries["/Users/a/plain.png"]?.destinationID, bucket)
        XCTAssertEqual(entries["/Users/a/short.png"]?.entry.shortLink, "https://dub.sh/new")
    }

    func testLocalFilesLeaveOutWhatIsGone() async throws {
        let there = upload("there.png") { $0.expiresAt = self.now.addingTimeInterval(60) }
        let trashed = upload("trashed.png") { $0.trashedAt = self.now }
        let deleted = upload("deleted.png") { $0.remoteDeletedAt = self.now }
        let expired = upload("expired.png") { $0.expiresAt = self.now.addingTimeInterval(-60) }
        upload("from elsewhere.png")
        let removed = UUID()
        let paths = Dictionary(uniqueKeysWithValues: [there.id, trashed.id, deleted.id, expired.id, removed].map { ($0, "/Users/a/\($0)") })
        let found = try await localFiles(paths)
        XCTAssertEqual(found.files.map(\.entry.id), [there.id.uuidString])
        // Only what isn't in the history at all: a restored upload gets its
        // badge back.
        XCTAssertEqual(found.missing, [removed])
    }

    func testLimitedAndEncryptedUploadsGetNoTemporaryLinks() async throws {
        let limited = upload("limited.png") { $0.edgeLimit = 3 }
        let encrypted = upload("encrypted.png") { $0.encryptionKey = "key" }
        let found = try await localFiles([limited.id: "/Users/a/limited.png", encrypted.id: "/Users/a/encrypted.png"])
        XCTAssertEqual(found.files.count, 2)
        XCTAssertTrue(found.files.allSatisfy { $0.destinationID == nil })
    }

    func testRecentUploads() async throws {
        for day in 0..<6 { upload("\(day).png", daysAgo: Double(day)) }
        upload("trashed.png") { $0.trashedAt = self.now }
        try container.mainContext.save()
        let recent = await HistoryDigest.read(container) { HistoryDigest.recentUploads(4, in: $0) }
        XCTAssertEqual(recent.map(\.name), ["0.png", "1.png", "2.png", "3.png"])
        XCTAssertEqual(recent.first?.link, "https://cdn.example.com/0.png")
        XCTAssertEqual(recent.first?.destination, "R2")
    }

    func testTotalsOfTheMonthAndWhatIsStored() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let day = calendar.component(.day, from: now)
        let other = UUID()
        upload("today.png", bytes: 100)
        upload("last month.png", bytes: 1_000, daysAgo: Double(day) + 1)
        // Gone from the bucket by now, and uploaded this month.
        upload("expired.png", bytes: 10) { $0.expiresAt = self.now.addingTimeInterval(-60) }
        upload("trashed.png", bytes: 7) { $0.trashedAt = self.now }
        upload("deleted.png", bytes: 7) { $0.remoteDeletedAt = self.now }
        upload("elsewhere.png", bytes: 5, destination: other)
        try container.mainContext.save()
        let now = now
        let totals = await HistoryDigest.read(container) { [calendar] in HistoryDigest.totals(in: $0, now: now, calendar: calendar) }
        XCTAssertEqual(totals[bucket], HistoryDigest.Totals(files: 2, bytes: 110, stored: 1_100))
        XCTAssertEqual(totals[other], HistoryDigest.Totals(files: 1, bytes: 5, stored: 5))
    }
}
