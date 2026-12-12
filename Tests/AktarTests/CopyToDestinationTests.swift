import XCTest

/// Copy and move to another destination (the Library's Board drag and the
/// Storage map's Move to): which uploads can be read back, and that the
/// ones already in the target are left out.
final class CopyToDestinationTests: XCTestCase {
    private func destination(_ preset: ProviderPreset) -> BulkDestination {
        BulkDestination(id: UUID(), name: preset.rawValue, kind: preset.kind, capabilities: StorageCapabilities(preset: preset), expiryDurations: [])
    }

    private func item(_ destination: BulkDestination?, _ change: (inout BulkItem) -> Void = { _ in }) -> BulkItem {
        var item = BulkItem(id: UUID(), filename: "a.png", objectKey: "shots/a.png", byteSize: 10, destinationID: destination?.id ?? UUID(), destination: destination)
        change(&item)
        return item
    }

    func testFilesThatCanBeReadBackCanBeCopied() {
        for preset in [ProviderPreset.amazonS3, .cloudflareR2, .webdav, .sftp, .ftp] {
            XCTAssertNil(BulkEligibility.reason(item(destination(preset)), for: .copyTo), "\(preset)")
        }
        XCTAssertNil(BulkEligibility.reason(item(destination(.customHTTP)), for: .copyTo), "fetched by its public link")
    }

    func testFilesThatCantBeReadBackAreRefused() {
        let s3 = destination(.amazonS3)
        XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.isEncrypted = true }, for: .copyTo), .encrypted)
        XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.isTrashed = true }, for: .copyTo), .trashed)
        XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.isRemoteDeleted = true }, for: .copyTo), .deletedRemotely)
        XCTAssertEqual(BulkEligibility.reason(item(nil), for: .copyTo), .destinationGone)
        XCTAssertEqual(BulkEligibility.reason(item(destination(.customHTTP)) { $0.hasPublicURL = false }, for: .copyTo), .noLink)
    }

    func testUploadsAlreadyInTheTargetAreLeftOut() {
        let source = destination(.amazonS3)
        let target = destination(.cloudflareR2)
        let moving = item(source)
        let encrypted = item(source) { $0.isEncrypted = true }
        let alreadyThere = item(target)
        let split = BulkEligibility.copySplit([moving, encrypted, alreadyThere], to: target.id)
        XCTAssertEqual(split.eligible.map(\.id), [moving.id])
        XCTAssertEqual(split.ineligible.map(\.item.id), [encrypted.id])
        XCTAssertEqual(split.ineligible.map(\.reason), [.encrypted])
        XCTAssertTrue(BulkEligibility.copySplit([alreadyThere], to: target.id).eligible.isEmpty)
        XCTAssertTrue(BulkEligibility.copySplit([alreadyThere], to: target.id).ineligible.isEmpty)
    }
}
