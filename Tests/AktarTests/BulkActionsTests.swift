import XCTest

/// Bulk actions (docs/library.md, part 3): eligibility per action and
/// kind, Delete After's mode, keys for moves, the app-mode sweep's plan.
final class BulkActionsTests: XCTestCase {
    private func destination(_ preset: ProviderPreset, durations: [Int] = []) -> BulkDestination {
        BulkDestination(id: UUID(), name: preset.rawValue, kind: preset.kind, capabilities: StorageCapabilities(preset: preset), expiryDurations: durations)
    }

    /// SCP without shell commands can't delete.
    private var scpWithoutCommands: BulkDestination {
        var scp = destination(.scp)
        scp.capabilities.delete = false
        scp.capabilities.exists = false
        return scp
    }

    private func item(_ destination: BulkDestination?, key: String = "shots/a.png", _ change: (inout BulkItem) -> Void = { _ in }) -> BulkItem {
        var item = BulkItem(id: UUID(), filename: "a.png", objectKey: key, byteSize: 10, destinationID: destination?.id ?? UUID(), destination: destination)
        change(&item)
        return item
    }

    func testRecordsThatAreGoneAreNeverEligibleForRemoteActions() {
        let s3 = destination(.cloudflareR2)
        let actions: [BulkAction] = [.copyTemporaryLinks, .downloadZip, .shareGallery, .move, .deleteAfter(7), .deleteRemote]
        for action in actions {
            XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.isTrashed = true }, for: action), .trashed)
            XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.isRemoteDeleted = true }, for: action), .deletedRemotely)
            XCTAssertEqual(BulkEligibility.reason(item(nil), for: action), .destinationGone)
        }
    }

    /// What a menu item asks: the same answer as the split's, without it.
    func testAvailabilityIsWhatTheSplitSays() {
        let r2 = destination(.cloudflareR2), http = destination(.customHTTP)
        let lists: [[BulkItem]] = [
            [], [item(r2)], [item(nil), item(r2)], [item(nil), item(http), item(http)],
            [item(r2) { $0.isEncrypted = true }, item(r2) { $0.hasSharePage = true }, item(r2) { $0.hasSharePage = true }],
        ]
        for list in lists {
            for action in [BulkAction.copyTemporaryLinks, .downloadZip, .shareGallery, .move, .deleteAfter(7), .deleteRemote, .copyTo] {
                let split = BulkEligibility.split(list, for: action)
                let answer = BulkEligibility.availability(list, for: action)
                XCTAssertEqual(answer.isAvailable, !split.eligible.isEmpty)
                if split.eligible.isEmpty { XCTAssertEqual(answer.mainReason, split.mainReason) }
            }
        }
    }

    func testTemporaryLinksNeedS3AndNoEncryption() {
        XCTAssertNil(BulkEligibility.reason(item(destination(.amazonS3)), for: .copyTemporaryLinks))
        XCTAssertEqual(BulkEligibility.reason(item(destination(.webdav)), for: .copyTemporaryLinks), .notS3)
        XCTAssertEqual(BulkEligibility.reason(item(destination(.customHTTP)), for: .copyTemporaryLinks), .notS3)
        XCTAssertEqual(BulkEligibility.reason(item(destination(.amazonS3)) { $0.isEncrypted = true }, for: .copyTemporaryLinks), .encrypted)
    }

    /// A limited key never gets a temporary link (docs/aktar-edge.md, E2):
    /// skipped as "Download limit (n)"; other actions don't mind.
    func testTemporaryLinksSkipLimitedKeys() {
        let limited = item(destination(.cloudflareR2), key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a.png")
        XCTAssertEqual(BulkEligibility.reason(limited, for: .copyTemporaryLinks), .downloadLimit)
        XCTAssertNil(BulkEligibility.reason(limited, for: .deleteRemote))
        XCTAssertNil(BulkEligibility.reason(item(destination(.cloudflareR2), key: "shots/aktar-limited/a.png"), for: .copyTemporaryLinks))
        let split = BulkEligibility.split([limited, limited, item(destination(.cloudflareR2))], for: .copyTemporaryLinks)
        XCTAssertEqual(split.eligible.count, 1)
        XCTAssertEqual(split.mainReason, .downloadLimit)
        XCTAssertEqual(split.reasonsText, "Download limit (2)")
        XCTAssertEqual(BulkReason.downloadLimit.help, "Download limit")
    }

    /// Share as Gallery skips limited records the same way: the page would
    /// show the file to every visitor (docs/aktar-edge.md, E2).
    func testGallerySkipsLimitedKeys() {
        let limited = item(destination(.cloudflareR2), key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a.png")
        XCTAssertEqual(BulkEligibility.reason(limited, for: .shareGallery), .downloadLimit)
        XCTAssertNil(BulkEligibility.reason(item(destination(.cloudflareR2)), for: .shareGallery))
        let split = BulkEligibility.split([limited, item(destination(.cloudflareR2))], for: .shareGallery)
        XCTAssertEqual(split.eligible.map(\.objectKey), ["shots/a.png"])
        XCTAssertEqual(split.reasonsText, "Download limit (1)")
        XCTAssertEqual(BulkEligibility.split([limited], for: .shareGallery).mainReason?.help, "Download limit")
    }

    func testMoveRules() {
        let s3 = destination(.cloudflareR2)
        XCTAssertNil(BulkEligibility.reason(item(s3), for: .move))
        XCTAssertNil(BulkEligibility.reason(item(destination(.sftp)), for: .move))
        XCTAssertNil(BulkEligibility.reason(item(destination(.webdav)), for: .move))
        XCTAssertNil(BulkEligibility.reason(item(destination(.ftp)), for: .move))
        XCTAssertEqual(BulkEligibility.reason(item(destination(.customHTTP)), for: .move), .customUploader)
        XCTAssertEqual(BulkEligibility.reason(item(destination(.immich)), for: .move), .customUploader)
        XCTAssertEqual(BulkEligibility.reason(item(destination(.scp)), for: .move), .cantMove)
        XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.hasSharePage = true }, for: .move), .hasSharePage)
        XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.isEncrypted = true }, for: .move), .encrypted)
        XCTAssertEqual(BulkEligibility.reason(item(s3) { $0.hasActiveShortLink = true }, for: .move), .hasShortLink)
    }

    func testZipAndGalleryAndDelete() {
        XCTAssertNil(BulkEligibility.reason(item(destination(.customHTTP)), for: .downloadZip), "fetched by its public link")
        XCTAssertEqual(BulkEligibility.reason(item(destination(.customHTTP)) { $0.hasPublicURL = false }, for: .downloadZip), .noLink)
        XCTAssertEqual(BulkEligibility.reason(item(destination(.amazonS3)) { $0.isEncrypted = true }, for: .downloadZip), .encrypted)
        XCTAssertNil(BulkEligibility.reason(item(destination(.customHTTP)), for: .shareGallery))
        XCTAssertEqual(BulkEligibility.reason(item(destination(.amazonS3)) { $0.isEncrypted = true }, for: .shareGallery), .encrypted)
        XCTAssertEqual(BulkEligibility.reason(item(destination(.customHTTP)), for: .deleteRemote), .noDeletionLink)
        XCTAssertNil(BulkEligibility.reason(item(destination(.customHTTP)) { $0.hasDeletionURL = true }, for: .deleteRemote))
        XCTAssertEqual(BulkEligibility.reason(item(scpWithoutCommands), for: .deleteRemote), .cantDelete)
    }

    func testSplitCountsReasons() {
        let s3 = destination(.cloudflareR2)
        let items = [item(s3), item(s3) { $0.hasSharePage = true }, item(s3) { $0.hasSharePage = true }, item(destination(.customHTTP))]
        let split = BulkEligibility.split(items, for: .move)
        XCTAssertEqual(split.eligible.count, 1)
        XCTAssertEqual(split.ineligible.count, 3)
        XCTAssertEqual(split.mainReason, .hasSharePage)
        XCTAssertEqual(split.reasonCounts.map(\.count), [2, 1])
    }

    func testGalleryHostIsTheDestinationWithTheMostFiles() {
        let r2 = destination(.cloudflareR2), webdav = destination(.webdav), http = destination(.customHTTP)
        let hosts = BulkEligibility.galleryHosts([item(r2), item(webdav), item(webdav), item(http), item(http), item(http)])
        XCTAssertEqual(hosts.map(\.id), [webdav.id, r2.id], "a custom uploader can't hold the page")
        XCTAssertTrue(BulkEligibility.galleryHosts([item(http)]).isEmpty)
    }

    // MARK: - Keys

    func testMovedKeysKeepTheirExpiry() {
        XCTAssertEqual(BulkKeys.movedKey("shots/a.png", toFolder: "/2026/ dec /"), "2026/dec/a.png")
        XCTAssertEqual(BulkKeys.movedKey("tmp/7d/shots/a.png", toFolder: "archive"), "tmp/7d/archive/a.png")
        XCTAssertEqual(BulkKeys.movedKey("a.png", toFolder: ""), "a.png")
        XCTAssertEqual(BulkKeys.movedKey("x/a.png", toFolder: "../.."), "a.png")
        XCTAssertEqual(BulkKeys.expiringKey("shots/a.png", days: 30), "tmp/30d/shots/a.png")
        XCTAssertEqual(BulkKeys.expiringKey("tmp/7d/shots/a.png", days: 30), "tmp/30d/shots/a.png")
        XCTAssertEqual(BulkKeys.expiringKey("tmp/7d/shots/a.png", days: 0), "shots/a.png")
    }

    func testFreeKeyNumbersTakenNames() async {
        let taken: Set<String> = ["a/b.png", "a/b-2.png"]
        let key = await BulkKeys.freeKey("a/b.png") { taken.contains($0) }
        XCTAssertEqual(key, "a/b-3.png")
        let free = await BulkKeys.freeKey("a/c.png") { taken.contains($0) }
        XCTAssertEqual(free, "a/c.png")
    }

    // MARK: - Delete After

    func testDeleteAfterPicksRuleOrAppMode() {
        let withRules = destination(.cloudflareR2, durations: [1, 7, 30])
        let noRules = destination(.cloudflareR2)
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules), days: 7), .rule(newKey: "tmp/7d/shots/a.png"))
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules), days: 14), .app, "no rule for 14 days")
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(noRules), days: 7), .app)
        // Can't move (a share page): app mode keeps the key.
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules) { $0.hasSharePage = true }, days: 7), .app)
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(destination(.webdav)), days: 7), .app)
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(destination(.customHTTP)) { $0.hasDeletionURL = true }, days: 7), .app)
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(destination(.customHTTP)), days: 7), .notPossible(.noDeletionLink))
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(scpWithoutCommands), days: 7), .notPossible(.cantDelete))
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules) { $0.isTrashed = true }, days: 7), .notPossible(.trashed))
    }

    func testDeleteAfterNever() {
        let withRules = destination(.cloudflareR2, durations: [7])
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules) { $0.expiryByApp = true; $0.expiresAt = .now }, days: 0), .clear)
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules, key: "tmp/7d/a.png"), days: 0), .rule(newKey: "a.png"))
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules), days: 0), .notPossible(.unchanged))
        XCTAssertEqual(DeleteAfterPlanner.mode(for: item(withRules, key: "tmp/7d/a.png") { $0.hasSharePage = true }, days: 0), .notPossible(.hasSharePage))
    }

    // MARK: - The sweep

    func testAppModeSweepPlan() {
        XCTAssertEqual(AppExpirySweep.plan(destination: nil, hasDeletionURL: false, hasRemoteIDs: false), .forgetRecord)
        XCTAssertEqual(AppExpirySweep.plan(destination: destination(.cloudflareR2), hasDeletionURL: false, hasRemoteIDs: false), .byKey,
                       "rules gone or not, Aktar deletes it itself")
        XCTAssertEqual(AppExpirySweep.plan(destination: destination(.customHTTP), hasDeletionURL: true, hasRemoteIDs: false), .deletionLink)
        XCTAssertEqual(AppExpirySweep.plan(destination: destination(.customHTTP), hasDeletionURL: false, hasRemoteIDs: false), .forgetRecord)
        XCTAssertEqual(AppExpirySweep.plan(destination: destination(.immich), hasDeletionURL: false, hasRemoteIDs: true), .remoteIDs)
        let written = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(AppExpirySweep.uploadedAgain(recordWrittenAt: written, objectWrittenAt: written.addingTimeInterval(30)))
        XCTAssertTrue(AppExpirySweep.uploadedAgain(recordWrittenAt: written, objectWrittenAt: written.addingTimeInterval(120)))
    }

    func testReportText() {
        var report = BulkReport(title: "Move")
        report.failed = [.init(id: UUID(), filename: "a.png", reason: "Access denied")]
        report.notStarted = [.init(id: UUID(), filename: "b.png", reason: "Not started")]
        XCTAssertEqual(report.plainText, "a.png\tAccess denied\nb.png\tNot started")
        XCTAssertFalse(report.isClean)
        struct Long: LocalizedError { var errorDescription: String? { String(repeating: "x", count: 300) + "\nsecond line" } }
        XCTAssertEqual(BulkReport.shortReason(Long()).count, 160)
    }
}
