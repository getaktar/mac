import XCTest

/// Statistics and the cost estimate (docs/library.md, part 4), and the
/// price data in docs/s3-providers.json.
final class LibraryStatsTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    // MARK: - The formula

    func testCostFormulaCases() {
        let r2 = StoragePrice(currency: "USD", perGBMonth: 0.015, freeGB: 10)
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 5 * gb, price: r2), 0, accuracy: 1e-9, "inside the free tier")
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 110 * gb, price: r2), 1.5, accuracy: 1e-9)

        let spaces = StoragePrice(currency: "USD", unit: "GiB", perGBMonth: 0.02, includedGB: 250, baseMonthly: 5)
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 0, price: spaces), 5, accuracy: 1e-9, "base fee")
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 350 * 1_073_741_824, price: spaces), 7, accuracy: 1e-9, "GiB units")

        let wasabi = StoragePrice(currency: "USD", perGBMonth: 0.00799, minimumBilledGB: 1000, minimumDays: 90)
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 10 * gb, price: wasabi), 7.99, accuracy: 1e-9, "minimum billed")

        let storj = StoragePrice(currency: "USD", perGBMonth: 0.007, minimumMonthly: 5)
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 100 * gb, price: storj), 5, accuracy: 1e-9, "minimum monthly")
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 1000 * gb, price: storj), 7, accuracy: 1e-9)

        let filebase = StoragePrice(currency: "USD", perGBMonth: 0.015, freePlanGB: 5, includedGB: 500, baseMonthly: 7.5)
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 4 * gb, price: filebase), 0, accuracy: 1e-9, "free plan")
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 600 * gb, price: filebase), 9, accuracy: 1e-9)

        let hetzner = StoragePrice(currency: "EUR", perGBMonth: 0.00635, includedGB: 1000, baseMonthly: 6.49)
        XCTAssertEqual(CostEstimator.monthlyCost(storedBytes: 2000 * gb, price: hetzner), 12.84, accuracy: 1e-9)
    }

    func testFreeTierIsSharedPerAccountAndSplitBySize() {
        let price = StoragePrice(currency: "USD", perGBMonth: 0.015, freeGB: 10)
        let key = CostEstimator.accountKey(preset: .cloudflareR2, s3Provider: nil, endpoint: "https://abc123.r2.cloudflarestorage.com", accessKeyID: "k1")
        let sameAccountOtherKey = CostEstimator.accountKey(preset: .cloudflareR2, s3Provider: nil, endpoint: "abc123.r2.cloudflarestorage.com/", accessKeyID: "k2")
        XCTAssertEqual(key, sameAccountOtherKey, "R2 groups by the account id in the endpoint")
        let other = CostEstimator.accountKey(preset: .cloudflareR2, s3Provider: nil, endpoint: "https://zzz.r2.cloudflarestorage.com", accessKeyID: "k1")
        XCTAssertNotEqual(key, other)
        XCTAssertNotEqual(
            CostEstimator.accountKey(preset: .amazonS3, s3Provider: nil, endpoint: "s3.amazonaws.com", accessKeyID: "A"),
            CostEstimator.accountKey(preset: .amazonS3, s3Provider: nil, endpoint: "s3.amazonaws.com", accessKeyID: "B"),
            "other kinds group by endpoint and access key"
        )

        let a = UUID(), b = UUID(), c = UUID()
        let costs = CostEstimator.estimate([
            .init(destinationID: a, accountKey: key, storedBytes: 30 * gb, price: price),
            .init(destinationID: b, accountKey: key, storedBytes: 10 * gb, price: price),
            .init(destinationID: c, accountKey: other, storedBytes: 30 * gb, price: price),
        ])
        // One account: 40 GB, 10 free, 30 * 0.015 = 0.45, split 3:1.
        XCTAssertEqual(costs[a] ?? -1, 0.3375, accuracy: 1e-9)
        XCTAssertEqual(costs[b] ?? -1, 0.1125, accuracy: 1e-9)
        XCTAssertEqual(costs[c] ?? -1, 0.3, accuracy: 1e-9)
    }

    func testOverrideIsPerDestinationAndUnknownHasNoCost() {
        let a = UUID(), b = UUID()
        let costs = CostEstimator.estimate([
            .init(destinationID: a, accountKey: "x", storedBytes: 100 * gb, price: PriceOverride(perGBMonth: 0.01, currency: "EUR", baseMonthly: 2).price, isOverride: true),
            .init(destinationID: b, accountKey: "x", storedBytes: 100 * gb, price: nil),
        ])
        XCTAssertEqual(costs[a] ?? -1, 3, accuracy: 1e-9)
        XCTAssertNil(costs[b])
    }

    // MARK: - Price data

    func testBundledPricesDecodeAndOldFieldsStillRead() throws {
        XCTAssertEqual(S3Providers.all.count, 14, "the provider list still decodes")
        XCTAssertEqual(S3Providers.prices.pricesAsOf, "2026-12-06")
        let r2 = try XCTUnwrap(CostEstimator.listPrice(preset: .cloudflareR2, s3Provider: nil))
        XCTAssertEqual(r2.perGBMonth, 0.0185)
        XCTAssertNotNil(r2.note, "says until when the old price holds")
        XCTAssertEqual(r2.freeGB, 10)
        XCTAssertNil(CostEstimator.listPrice(preset: .webdav, s3Provider: nil))
        XCTAssertNil(CostEstimator.listPrice(preset: .customS3, s3Provider: nil))
        XCTAssertNil(CostEstimator.listPrice(preset: .customS3, s3Provider: "synology-c2"), "price null is unknown")
        let wasabi = try XCTUnwrap(CostEstimator.listPrice(preset: .customS3, s3Provider: "wasabi"))
        XCTAssertEqual(wasabi.minimumBilledGB, 1000)
        XCTAssertEqual(wasabi.minimumDays, 90)
        XCTAssertEqual(CostEstimator.listPrice(preset: .customS3, s3Provider: "ovhcloud")?.unit, "GiB")
        XCTAssertEqual(CostEstimator.listPrice(preset: .customS3, s3Provider: "hetzner")?.currency, "EUR")
        // A file without the price keys reads as before.
        let old = Data(#"{"schemaVersion":1,"providers":[{"id":"x","name":"X","endpoint":"https://x","regions":[],"defaultRegion":"auto","pathStyle":true,"publicURL":null,"lifecycle":false,"publicBuckets":"no","docs":"https://x"}]}"#.utf8)
        XCTAssertEqual(S3Providers.decode(old).first?.id, "x")
        XCTAssertNil(S3Providers.decode(old).first?.price)
    }

    // MARK: - Statistics

    private func item(_ name: String, destination: UUID, key: String? = nil, size: Int64, created: Date, written: Date? = nil,
                      expires: Date? = nil, deleted: Bool = false, trashed: Bool = false, mime: String = "image/png",
                      source: LibraryStatistics.Source = .byHand) -> LibraryStatistics.Item {
        LibraryStatistics.Item(id: UUID(), filename: name, destinationID: destination, destinationName: "R2", objectKey: key ?? name,
                               mimeType: mime, byteSize: size, createdAt: created, writtenAt: written ?? created, expiresAt: expires,
                               remoteDeletedAt: deleted ? created : nil, isTrashed: trashed, source: source)
    }

    func testUploadedAndStoredNow() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let day: TimeInterval = 86_400
        let r2 = UUID()
        let items = [
            item("a.png", destination: r2, size: 100, created: now - 2 * day),
            item("old.png", destination: r2, key: "same.png", size: 50, created: now - 400 * day),
            item("new.png", destination: r2, key: "same.png", size: 60, created: now - 10 * day),
            item("gone.png", destination: r2, size: 70, created: now - 5 * day, deleted: true),
            item("expired.png", destination: r2, size: 80, created: now - 5 * day, expires: now - day),
            item("trash.png", destination: r2, size: 90, created: now - day, trashed: true),
            item("doc.pdf", destination: r2, size: 1000, created: now - 20 * day, mime: "application/pdf", source: .watchedFolders),
        ]
        let all = LibraryStatistics.compute(items, range: .allTime, now: now)
        XCTAssertEqual(all.uploads.count, 6, "not the trashed one, including deleted and expired")
        XCTAssertEqual(all.uploads.bytes, 100 + 50 + 60 + 70 + 80 + 1000)
        XCTAssertEqual(all.storedNow.count, 3, "not deleted, expired or superseded")
        XCTAssertEqual(all.storedNow.bytes, 100 + 60 + 1000)
        XCTAssertEqual(all.largest.first?.filename, "doc.pdf")
        XCTAssertEqual(all.byKind[.pdf]?.count, 1)
        XCTAssertEqual(all.bySource[.watchedFolders]?.bytes, 1000)
        XCTAssertEqual(all.months.count, 12)

        let recent = LibraryStatistics.compute(items, range: .last30Days, now: now)
        XCTAssertEqual(recent.uploads.count, 5)
        XCTAssertEqual(recent.storedNow.bytes, all.storedNow.bytes, "range doesn't apply to stored now")
    }

    func testFileKinds() {
        XCTAssertEqual(LibraryFileKind.of(mimeType: "image/heic"), .image)
        XCTAssertEqual(LibraryFileKind.of(mimeType: "video/mp4"), .video)
        XCTAssertEqual(LibraryFileKind.of(mimeType: "audio/mpeg"), .audio)
        XCTAssertEqual(LibraryFileKind.of(mimeType: "application/pdf"), .pdf)
        XCTAssertEqual(LibraryFileKind.of(mimeType: "text/plain; charset=utf-8"), .text)
        XCTAssertEqual(LibraryFileKind.of(mimeType: "application/x-7z-compressed"), .archive)
        XCTAssertEqual(LibraryFileKind.of(mimeType: "application/octet-stream"), .other)
    }

    func testAktarOwnKeys() {
        let prefixes = [".aktar/thumbnails/"]
        XCTAssertTrue(BucketCount.isAktarOwn(".aktar/thumbnails/a.png.webp", thumbnailPrefixes: prefixes))
        XCTAssertTrue(BucketCount.isAktarOwn(".aktar-trash/2026-12-01/a.png", thumbnailPrefixes: prefixes))
        XCTAssertTrue(BucketCount.isAktarOwn("galleries/abc.gallery.html", thumbnailPrefixes: prefixes))
        XCTAssertFalse(BucketCount.isAktarOwn("shots/a.png", thumbnailPrefixes: prefixes))
    }

    // MARK: - Gallery data from existing uploads

    func testGalleryFilesFromExistingUploads() async throws {
        let r2 = BulkDestination(id: UUID(), name: "R2", kind: .s3, capabilities: StorageCapabilities(preset: .cloudflareR2), expiryDurations: [])
        let http = BulkDestination(id: UUID(), name: "Imgur", kind: .http, capabilities: StorageCapabilities(preset: .customHTTP), expiryDurations: [])
        let signedUntil = Date(timeIntervalSince1970: 2_000_000_000)
        let fileExpiry = Date(timeIntervalSince1970: 1_900_000_000)
        let members = [
            LibraryGalleryBuilder.Member(id: UUID(), name: "a.png", size: 10, mimeType: "image/png", destination: r2, objectKey: "shots/a.png",
                                         publicURL: "https://cdn/shots/a.png", thumbnailURL: nil, expiresAt: fileExpiry),
            LibraryGalleryBuilder.Member(id: UUID(), name: "b.jpg", size: 20, mimeType: "image/jpeg; charset=binary", destination: http, objectKey: "",
                                         publicURL: "https://i.imgur.com/b.jpg", thumbnailURL: "https://i.imgur.com/bs.jpg", expiresAt: nil),
        ]
        let (files, expiries) = try await LibraryGalleryBuilder.files(
            members,
            keyLink: { member in (URL(string: "https://signed/\(member.objectKey)?X-Amz-Signature=1")!, signedUntil) },
            bucketThumbnail: { member in URL(string: "https://signed/.aktar/thumbnails/\(member.objectKey).webp") }
        )
        XCTAssertEqual(files.map(\.url), ["https://signed/shots/a.png?X-Amz-Signature=1", "https://i.imgur.com/b.jpg"])
        XCTAssertEqual(files.map(\.thumb), ["https://signed/.aktar/thumbnails/shots/a.png.webp", "https://i.imgur.com/bs.jpg"])
        XCTAssertEqual(files[1].type, "image/jpeg")
        XCTAssertEqual(UploadManagerPageExpiry.earliest(expiries), fileExpiry)
        XCTAssertEqual(LibraryGalleryBuilder.title(members), "a.png +1")
        let key = LibraryGalleryBuilder.pageKey(code: "ABCDEFGHIJKLMNOPQRSTUV", deleteAfterDays: 7)
        XCTAssertEqual(key, "tmp/7d/galleries/ABCDEFGHIJKLMNOPQRSTUV.gallery.html")
        XCTAssertEqual(LibraryGalleryBuilder.pageKey(code: "X", deleteAfterDays: nil), "galleries/X.gallery.html")
        // Encrypted uploads are left out before this (eligibility).
        var encrypted = BulkItem(id: UUID(), filename: "c", objectKey: "c", byteSize: 1, destinationID: r2.id, destination: r2)
        encrypted.isEncrypted = true
        XCTAssertEqual(BulkEligibility.reason(encrypted, for: .shareGallery), .encrypted)
    }
}

/// The page's `expires` rule as `UploadManager.pageExpiry` has it.
enum UploadManagerPageExpiry {
    static func earliest(_ dates: [Date?]) -> Date? { dates.compactMap { $0 }.min() }
}
