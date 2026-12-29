import SwiftData
import XCTest

/// The Library's data (docs/library.md, part 1 and "Shared rules for the
/// new data"): folding, name rules and limits, membership uniqueness and
/// tombstones, star and note stamps, the purge and the sync hook.
@MainActor
final class LibraryStoreTests: XCTestCase {
    static let schema = Schema([UploadRecord.self, ShortLink.self, LibraryTag.self, LibraryCollection.self, LibraryMembership.self, LibraryGallery.self])

    private var container: ModelContainer!
    private var store: LibraryStore!
    private var syncOn = false

    override func setUp() async throws {
        container = try ModelContainer(for: Self.schema, configurations: [ModelConfiguration(schema: Self.schema, isStoredInMemoryOnly: true)])
        syncOn = false
        store = LibraryStore(modelContext: container.mainContext, isSyncEnabled: { [unowned self] in syncOn })
    }

    private func record(_ name: String = "shot.png") -> UploadRecord {
        let record = UploadRecord(localFilename: name, objectKey: name, publicURLString: "https://cdn.example.com/\(name)",
                                  destinationID: UUID(), destinationName: "R2", mimeType: "image/png", byteSize: 10)
        container.mainContext.insert(record)
        return record
    }

    // MARK: - Folding

    func testFoldVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "library-fold-vectors", withExtension: "json"))
        struct File: Decodable {
            struct Vector: Decodable { let input: String; let folded: String }
            let vectors: [Vector]
        }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        XCTAssertGreaterThan(file.vectors.count, 20)
        for vector in file.vectors {
            XCTAssertEqual(LibraryFolding.fold(vector.input), vector.folded, "fold(\(vector.input))")
        }
    }

    func testTurkishFoldsTogether() {
        XCTAssertEqual(LibraryFolding.fold("İstanbul"), LibraryFolding.fold("ISTANBUL"))
        XCTAssertEqual(LibraryFolding.fold("Çalışma"), "calisma")
    }

    /// Plain ASCII takes a shorter way (`foldASCII`). A combining mark is
    /// dropped, so with one the same text goes the long way round.
    func testASCIIFoldsTheSameBothWays() {
        let texts = (0..<128).map { value in
            let character = String(UnicodeScalar(UInt8(value)))
            return "\(character)Shot\(character)\(character)A B\(character)"
        } + ["", " ", "  two  words ", "https://CDN.example.com/2026/12/A%20b.PNG?x=1", "\r\nline\r\n\tTab"]
        for text in texts {
            XCTAssertEqual(LibraryFolding.fold(text), LibraryFolding.fold(text + "\u{301}"), "fold(\(text.debugDescription))")
        }
    }

    // MARK: - Names

    func testNameRules() {
        XCTAssertThrowsError(try LibraryError.validatedName("   ", kind: .tag)) { XCTAssertEqual($0 as? LibraryError, .emptyName) }
        XCTAssertThrowsError(try LibraryError.validatedName(String(repeating: "a", count: 41), kind: .tag)) {
            XCTAssertEqual($0 as? LibraryError, .nameTooLong(40))
        }
        XCTAssertNoThrow(try LibraryError.validatedName(String(repeating: "a", count: 60), kind: .collection))
        XCTAssertThrowsError(try LibraryError.validatedName(String(repeating: "a", count: 61), kind: .collection))
        XCTAssertThrowsError(try LibraryError.validatedName("say \"hi\"", kind: .tag)) { XCTAssertEqual($0 as? LibraryError, .invalidCharacters) }
        XCTAssertThrowsError(try LibraryError.validatedName("a\u{7}b", kind: .tag))
        XCTAssertEqual(try LibraryError.validatedName("  Bug Report ", kind: .tag), "Bug Report")
    }

    func testTagsAreUniqueByFoldedNameAndKeepTheirSpelling() throws {
        let first = try store.findOrCreateTag(named: "Bug Report")
        let again = try store.findOrCreateTag(named: "  bug   REPORT")
        XCTAssertEqual(first.id, again.id)
        XCTAssertEqual(store.snapshot.tags.map(\.name), ["Bug Report"])
        XCTAssertEqual(first.foldedName, "bug report")
        _ = try store.createCollection(named: "Design")
        XCTAssertThrowsError(try store.createCollection(named: "design")) { XCTAssertEqual($0 as? LibraryError, .nameTaken("design")) }
    }

    func testTagLimitPerUpload() throws {
        let upload = record()
        for index in 0..<20 { _ = try store.addTags(named: ["t\(index)"], to: [upload.id]) }
        XCTAssertEqual(store.snapshot.tagIDs(of: upload.id).count, 20)
        let skipped = try store.addTags(named: ["one more"], to: [upload.id])
        XCTAssertEqual(skipped, [upload.id])
        XCTAssertEqual(store.snapshot.tagIDs(of: upload.id).count, 20)
    }

    // MARK: - Memberships

    func testMembershipIsOneRowAndComesBackAfterRemoval() throws {
        let upload = record()
        let tag = try store.findOrCreateTag(named: "Bug")
        XCTAssertEqual(store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id]).added, [upload.id])
        XCTAssertEqual(store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id]).unchanged, [upload.id])
        XCTAssertEqual(store.removeMembership(.tag, groupID: tag.id, uploadIDs: [upload.id]), [upload.id])
        XCTAssertTrue(store.snapshot.tagIDs(of: upload.id).isEmpty)
        let row = try XCTUnwrap(store.membershipRow(.tag, groupID: tag.id, uploadID: upload.id))
        XCTAssertNotNil(row.removedAt, "a removal is a tombstone")
        store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id])
        let rows = try container.mainContext.fetch(FetchDescriptor<LibraryMembership>())
        XCTAssertEqual(rows.count, 1, "(kind, groupID, uploadID) stays one row")
        XCTAssertNil(rows[0].removedAt)
    }

    /// More uploads than one fetch asks for, some of them twice, already in
    /// or taken out before.
    func testManyMembershipsAtOnce() throws {
        let ids = (0..<(ModelContext.idsPerFetch + 20)).map { record("\($0).png").id }
        let collection = try store.createCollection(named: "All")
        store.addMembership(.collection, groupID: collection.id, uploadIDs: Array(ids[0..<10]))
        store.removeMembership(.collection, groupID: collection.id, uploadIDs: Array(ids[0..<5]))
        let result = store.addMembership(.collection, groupID: collection.id, uploadIDs: ids + [ids[7], ids[600 % ids.count]])
        XCTAssertEqual(result.added, Array(ids[0..<5]) + Array(ids[10...]))
        XCTAssertEqual(result.unchanged, Array(ids[5..<10]) + [ids[7], ids[600 % ids.count]])
        XCTAssertEqual(Set(store.uploadIDs(.collection, groupID: collection.id)), Set(ids))
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<LibraryMembership>()), ids.count)
        XCTAssertEqual(store.removeMembership(.collection, groupID: collection.id, uploadIDs: ids), ids)
        XCTAssertTrue(store.uploadIDs(.collection, groupID: collection.id).isEmpty)
    }

    func testUploadsByIDKeepTheirOrder() {
        let records = (0..<(ModelContext.idsPerFetch * 2 + 3)).map { record("\($0).png") }
        let asked = records.shuffled()
        XCTAssertEqual(container.mainContext.uploads(ids: asked.map(\.id)).map(\.id), asked.map(\.id))
        XCTAssertEqual(container.mainContext.uploads(ids: [UUID(), records[3].id, UUID(), records[1].id]).map(\.localFilename), ["3.png", "1.png"])
        XCTAssertEqual(container.mainContext.uploads(ids: [records[2].id]).map(\.localFilename), ["2.png"])
        XCTAssertTrue(container.mainContext.uploads(ids: []).isEmpty)
    }

    /// Stars and notes aren't part of the snapshot, so it stays; what shows
    /// the Library still updates.
    func testAStarKeepsTheSnapshotAndCountsAsAChange() throws {
        let upload = record()
        let tag = try store.findOrCreateTag(named: "Bug")
        store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id])
        let revision = store.revision
        store.setStarred(true, for: [upload])
        XCTAssertGreaterThan(store.revision, revision)
        XCTAssertEqual(store.snapshot.tagNames(of: upload.id), ["bug"])
        XCTAssertEqual(try store.rename(.tag, id: tag.id, to: "Defect"), .renamed)
        XCTAssertEqual(store.snapshot.tagNames(of: upload.id), ["defect"])
    }

    func testCollectionsListNewestAddedFirst() throws {
        let a = record("a.png"), b = record("b.png")
        let collection = try store.createCollection(named: "Q4 launch")
        store.addMembership(.collection, groupID: collection.id, uploadIDs: [a.id], now: Date(timeIntervalSince1970: 100))
        store.addMembership(.collection, groupID: collection.id, uploadIDs: [b.id], now: Date(timeIntervalSince1970: 200))
        XCTAssertEqual(store.uploadIDs(.collection, groupID: collection.id), [b.id, a.id])
    }

    func testDeleteTagTombstonesItAndItsMemberships() throws {
        let upload = record()
        let tag = try store.findOrCreateTag(named: "Bug")
        store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id])
        store.delete(.tag, id: tag.id)
        XCTAssertTrue(store.snapshot.tags.isEmpty)
        XCTAssertTrue(store.snapshot.tagIDs(of: upload.id).isEmpty)
        let tags = try container.mainContext.fetch(FetchDescriptor<LibraryTag>())
        XCTAssertEqual(tags.count, 1)
        XCTAssertNotNil(tags[0].deletedAt)
        XCTAssertNotNil(try XCTUnwrap(store.membershipRow(.tag, groupID: tag.id, uploadID: upload.id)).removedAt)
        // A new tag with the same name is a new id.
        XCTAssertNotEqual(try store.findOrCreateTag(named: "bug").id, tag.id)
    }

    func testRenameToAnExistingNameAsksToMerge() throws {
        let a = record("a.png"), b = record("b.png")
        let bug = try store.findOrCreateTag(named: "Bug")
        let defect = try store.findOrCreateTag(named: "Defect")
        store.addMembership(.tag, groupID: bug.id, uploadIDs: [a.id])
        store.addMembership(.tag, groupID: defect.id, uploadIDs: [a.id, b.id])
        XCTAssertEqual(try store.rename(.tag, id: bug.id, to: "BUG"), .renamed)
        XCTAssertEqual(store.tag(id: bug.id)?.name, "BUG")
        XCTAssertEqual(try store.rename(.tag, id: defect.id, to: "bug"), .needsMerge(into: bug.id))
        store.merge(.tag, from: defect.id, into: bug.id)
        XCTAssertNil(store.tag(id: defect.id))
        XCTAssertEqual(Set(store.uploadIDs(.tag, groupID: bug.id)), [a.id, b.id])
    }

    // MARK: - With the rest of the app

    func testRemovedRecordTombstonesItsMemberships() throws {
        let upload = record()
        let tag = try store.findOrCreateTag(named: "Bug")
        let collection = try store.createCollection(named: "Design")
        store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id])
        store.addMembership(.collection, groupID: collection.id, uploadIDs: [upload.id])
        var changes: [LibraryChange] = []
        store.onChange = { changes.append($0) }
        store.recordRemoved(upload.id)
        XCTAssertTrue(store.snapshot.tagIDs(of: upload.id).isEmpty)
        XCTAssertTrue(store.snapshot.collectionIDs(of: upload.id).isEmpty)
        XCTAssertEqual(changes, [.recordRemoved(upload.id)])
    }

    func testTrashedRecordKeepsItsMembershipsButIsNotCounted() throws {
        let upload = record()
        let tag = try store.findOrCreateTag(named: "Bug")
        store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id])
        upload.trashedAt = .now
        upload.starredAt = .now
        XCTAssertEqual(store.snapshot.tagIDs(of: upload.id), [tag.id], "kept for a restore")
        XCTAssertEqual(store.snapshot.count(.tag, groupID: tag.id, visible: []), 0)
        upload.trashedAt = nil
        XCTAssertEqual(store.snapshot.count(.tag, groupID: tag.id, visible: [upload.id]), 1)
    }

    func testStarAndNoteHaveTheirOwnStamps() {
        let upload = record()
        let t1 = Date(timeIntervalSince1970: 1_000)
        store.setStarred(true, for: [upload], now: t1)
        XCTAssertEqual(upload.starredAt, t1)
        XCTAssertEqual(upload.starUpdatedAt, t1)
        XCTAssertNil(upload.noteUpdatedAt)
        let t2 = Date(timeIntervalSince1970: 2_000)
        store.setNote("  look at the header  ", for: upload, now: t2)
        XCTAssertEqual(upload.note, "  look at the header  ")
        XCTAssertEqual(upload.noteUpdatedAt, t2)
        XCTAssertEqual(upload.starUpdatedAt, t1)
        store.setNote(String(repeating: "x", count: 2_500), for: upload)
        XCTAssertEqual(upload.note?.count, 2_000)
        store.setNote("   ", for: upload)
        XCTAssertNil(upload.note, "empty clears")
        store.setStarred(false, for: [upload], now: t2)
        XCTAssertNil(upload.starredAt)
        XCTAssertEqual(upload.starUpdatedAt, t2)
    }

    func testPurgeDropsOldTombstonesUnlessSyncIsOn() throws {
        let upload = record()
        let tag = try store.findOrCreateTag(named: "Old")
        store.addMembership(.tag, groupID: tag.id, uploadIDs: [upload.id])
        let longAgo = Date.now.addingTimeInterval(-200 * 86_400)
        store.delete(.tag, id: tag.id, now: longAgo)
        let recent = try store.findOrCreateTag(named: "Recent")
        store.delete(.tag, id: recent.id)

        syncOn = true
        XCTAssertEqual(store.purgeTombstones(), 0, "history sync keeps tombstones")
        syncOn = false
        XCTAssertEqual(store.purgeTombstones(), 2, "the old tag and its membership")
        let left = try container.mainContext.fetch(FetchDescriptor<LibraryTag>())
        XCTAssertEqual(left.map(\.name), ["Recent"])
    }

    // MARK: - The store on disk

    /// Opening a store written without the Library's models (as 0.27.0
    /// wrote it: records and short links) adds them as a lightweight
    /// migration and reads every record back.
    func testStoreWithoutLibraryModelsOpens() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("library-migration-\(UUID().uuidString).store")
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }
        let old = Schema([UploadRecord.self, ShortLink.self])
        let ids: [UUID]
        do {
            let container = try ModelContainer(for: old, configurations: [ModelConfiguration(schema: old, url: url)])
            let records = (0..<5).map { index in
                UploadRecord(localFilename: "\(index).png", objectKey: "\(index).png", publicURLString: "https://x/\(index).png",
                             destinationID: UUID(), destinationName: "R2", mimeType: "image/png", byteSize: index)
            }
            records.forEach(container.mainContext.insert)
            try container.mainContext.save()
            ids = records.map(\.id)
        }
        let container = try ModelContainer(for: Self.schema, configurations: [ModelConfiguration(schema: Self.schema, url: url)])
        let read = try container.mainContext.fetch(FetchDescriptor<UploadRecord>())
        XCTAssertEqual(Set(read.map(\.id)), Set(ids))
        XCTAssertTrue(read.allSatisfy { $0.starredAt == nil && $0.note == nil && $0.expiryByApp == nil })
        let store = LibraryStore(modelContext: container.mainContext, isSyncEnabled: { false })
        _ = try store.findOrCreateTag(named: "new")
        XCTAssertEqual(store.snapshot.tags.count, 1)
    }
}
