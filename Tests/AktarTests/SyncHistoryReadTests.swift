import SwiftData
import XCTest

/// Reading the history for a sync (docs/history-sync.md): a history that
/// can't be read must never look like one whose uploads were deleted, and
/// reading it in the background must find what reading it here finds.
@MainActor
final class SyncHistoryReadTests: XCTestCase {
    private struct ReadFailed: Error {}

    private var container: ModelContainer!
    private var history: SyncHistory!
    private var root: URL!
    private var db: SyncDatabase!
    private let bucket = UUID()
    private let now: Int64 = 1_798_700_000_000

    override func setUp() async throws {
        let schema = HistorySyncEngineTests.schema
        container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        history = SyncHistory(modelContext: container.mainContext, library: nil)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AktarSyncRead-\(UUID().uuidString)", isDirectory: true)
        db = SyncDatabase(url: root.appendingPathComponent("Sync.sqlite"))
    }

    override func tearDown() async throws {
        history = nil
        db = nil
        container = nil
        try? FileManager.default.removeItem(at: root)
    }

    private var context: ModelContext { container.mainContext }

    private func syncContext(_ db: SyncDatabase? = nil) -> SyncHistory.Context {
        SyncHistory.Context(db: db ?? self.db, deviceID: "device-a", clock: SyncClock(lastU: 0), now: now, destinations: [])
    }

    @discardableResult
    private func upload(_ key: String) -> UploadRecord {
        let record = UploadRecord(localFilename: key, objectKey: key, publicURLString: "https://img.example.com/\(key)", destinationID: bucket,
                                  destinationName: "R2", mimeType: "image/png", byteSize: 10, createdAt: Date(timeIntervalSince1970: 1_798_000_000))
        context.insert(record)
        return record
    }

    /// An upload with a link, a tag and a collection.
    private func fill() throws -> UploadRecord {
        let record = upload("a.png")
        record.note = "Hello"
        record.noteUpdatedAt = Date(timeIntervalSince1970: 1_798_000_100)
        let tag = LibraryTag(name: "Work", now: Date(timeIntervalSince1970: 1_798_000_000))
        let collection = LibraryCollection(name: "Trip", now: Date(timeIntervalSince1970: 1_798_000_000))
        context.insert(tag)
        context.insert(collection)
        context.insert(ShortLink(uploadID: record.id, provider: "dub", providerName: "Dub", providerId: nil, domain: nil,
                                 shortUrl: "https://dub.sh/a", targetUrl: record.publicURLString))
        context.insert(LibraryMembership(kind: .tag, groupID: tag.id, uploadID: record.id, now: .now))
        context.insert(LibraryMembership(kind: .collection, groupID: collection.id, uploadID: record.id, now: .now))
        try context.save()
        return record
    }

    /// Everything stored except the stamps' times, which depend on the
    /// order things were read in.
    private func contents(_ db: SyncDatabase) -> [String] {
        ["record", "tag", "collection", "membership", "destination"].flatMap { type -> [String] in
            let index = db.index(type: type)
            return index.keys.flatMap { id in
                db.rows(type: type, id: id).map { name, row in
                    "\(type) \(id) \(name) d=\(row.part.d) v=\(row.part.v?.canonicalString ?? "nil") k=\((index[id]?.k[name] ?? nil) ?? "nil")"
                }
            }
        }.sorted()
    }

    // MARK: - A history that can't be read

    private nonisolated static let models: [any PersistentModel.Type] = [
        UploadRecord.self, ShortLink.self, LibraryTag.self, LibraryCollection.self, LibraryMembership.self,
    ]

    func testAFailedFetchStampsNothing() async throws {
        let record = try fill()
        var sync = syncContext()
        XCTAssertEqual(try history.detectChanges(&sync), 7)
        let stored = contents(db)
        let changes = db.changeCount
        // An edit and a real deletion wait to be found.
        record.note = "Changed"
        let other = upload("b.png")
        try context.save()
        for model in Self.models {
            let failing = ObjectIdentifier(model)
            history.beforeFetch = { type in if ObjectIdentifier(type) == failing { throw ReadFailed() } }
            let before = sync.clock
            XCTAssertThrowsError(try history.detectChanges(&sync), "\(model)")
            do {
                try await history.detectChangesInBackground(&sync)
                XCTFail("expected \(model) to fail in the background")
            } catch is ReadFailed {}
            XCTAssertEqual(sync.clock.lastU, before.lastU)
            XCTAssertEqual(db.changeCount, changes, "\(model)")
            XCTAssertEqual(contents(db), stored, "\(model)")
        }
        // Read again: only what really changed.
        history.beforeFetch = nil
        XCTAssertEqual(try history.detectChanges(&sync), 2)
        XCTAssertFalse(db.index(type: "record").values.contains { $0.deleted })
        context.delete(other)
        try context.save()
        XCTAssertEqual(try history.detectChanges(&sync), 1)
        XCTAssertEqual(db.index(type: "record")[other.id.uuidString]?.deleted, true)
    }

    func testAFailedFetchAddsNoDuplicates() throws {
        // More than 20, so that one fetch looks all of them up.
        let records = (0..<30).map { upload("\($0).png") }
        try context.save()
        var sync = syncContext()
        XCTAssertEqual(try history.detectChanges(&sync), 30)
        let entities = db.entities(type: "record")
        for entity in entities { db.addPending(type: entity.type, id: entity.id) }
        let stored = contents(db)

        history.beforeFetch = { _ in throw ReadFailed() }
        XCTAssertThrowsError(try history.project(entities, db: db, deviceID: "device-a"))
        XCTAssertThrowsError(try history.projectPending(db: db, deviceID: "device-a"))
        history.beforeFetch = nil
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<UploadRecord>()), records.count)
        XCTAssertEqual(db.pending().count, 30)
        XCTAssertEqual(contents(db), stored)

        // A few at a time, each looked up on its own.
        history.beforeFetch = { _ in throw ReadFailed() }
        XCTAssertThrowsError(try history.project(Array(entities.prefix(3)), db: db, deviceID: "device-a"))
        history.beforeFetch = nil
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<UploadRecord>()), records.count)
        XCTAssertEqual(db.pending().count, 30)

        try history.projectPending(db: db, deviceID: "device-a")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<UploadRecord>()), records.count)
        XCTAssertTrue(db.pending().isEmpty)
    }

    func testAThrowingTransactionIsRolledBack() {
        db.set("kept", "1")
        XCTAssertThrowsError(try db.transaction {
            db.set("lost", "1")
            db.transaction { db.set("lost too", "1") }
            throw ReadFailed()
        })
        XCTAssertEqual(db.string("kept"), "1")
        XCTAssertNil(db.string("lost"))
        XCTAssertNil(db.string("lost too"))
        db.transaction { db.set("after", "1") }
        XCTAssertEqual(db.string("after"), "1")
    }

    // MARK: - In the background

    func testTheBackgroundFindsTheSame() async throws {
        let first = try fill()
        for index in 0..<50 { upload("\(index).png") }
        try context.save()
        let other = SyncDatabase(url: root.appendingPathComponent("Other.sqlite"))
        let twin = SyncHistory(modelContext: ModelContext(container), library: nil)
        func compare(_ step: String) async throws {
            var here = syncContext()
            var there = syncContext(other)
            let count = try await history.detectChangesInBackground(&here)
            XCTAssertEqual(count, try twin.detectChanges(&there), step)
            XCTAssertEqual(contents(db), contents(other), step)
            XCTAssertEqual(here.clock.lastU, there.clock.lastU, step)
        }
        try await compare("first")
        // Edits, not saved yet: the scan saves them first.
        first.note = "Again"
        first.starredAt = .now
        first.starUpdatedAt = .now
        try context.fetch(FetchDescriptor<LibraryTag>()).first?.deletedAt = .now
        if let gone = try context.fetch(FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.objectKey == "7.png" })).first { context.delete(gone) }
        try context.save()
        try await compare("edits")
        try await compare("nothing new")
    }

    /// Something saved while the background reads isn't missed, and is
    /// never stamped with what it was before.
    func testAChangeWhileReadingIsStampedAsItIsNow() async throws {
        let record = try fill()
        var sync = syncContext()
        try history.detectChanges(&sync)
        let edits = Edits { [context] in
            record.localFilename = "renamed-\($0).png"
            try? context.save()
        }
        history.beforeFetch = { type in
            // Off the main actor: the edit goes in between two fetches.
            guard type == LibraryMembership.self, !Thread.isMainThread else { return }
            DispatchQueue.main.sync { MainActor.assumeIsolated { edits.make() } }
        }
        try await history.detectChangesInBackground(&sync)
        XCTAssertEqual(edits.count, 2)
        let file = db.rows(type: "record", id: record.id.uuidString)["file"]?.part.v
        XCTAssertEqual(file?["localFilename"]?.stringValue, "renamed-2.png")
        history.beforeFetch = nil
        XCTAssertEqual(try history.detectChanges(&sync), 0)
    }

    func testSyncTurnedOffWhileReadingStampsNothing() async throws {
        _ = try fill()
        var sync = syncContext()
        db.set("enabled", "1")
        let db = db!
        history.beforeFetch = { type in if type == LibraryMembership.self { db.wipe() } }
        do {
            try await history.detectChangesInBackground(&sync)
            XCTFail("expected DatabaseChanged")
        } catch is SyncHistory.DatabaseChanged {}
        XCTAssertEqual(contents(db), [])
    }

    @MainActor
    private final class Edits {
        private(set) var count = 0
        private let edit: (Int) -> Void
        init(_ edit: @escaping (Int) -> Void) { self.edit = edit }
        func make() {
            count += 1
            edit(count)
        }
    }

    /// How long the main actor is kept busy by a pass that finds nothing,
    /// the usual one. Printed, not asserted.
    func testBenchmarkAPassOverALargeHistory() async throws {
        for index in 0..<5_000 { upload("\(index).png") }
        try context.save()
        var sync = syncContext()
        try history.detectChanges(&sync)
        let clock = ContinuousClock()
        let here = try clock.measure { XCTAssertEqual(try history.detectChanges(&sync), 0) }
        // The longest gap between two turns of the main actor.
        var longest = Duration.zero
        var last = clock.now
        let ticker = Task { @MainActor in
            while !Task.isCancelled {
                await Task.yield()
                longest = max(longest, last.duration(to: clock.now))
                last = clock.now
            }
        }
        let start = clock.now
        last = start
        let found = try await history.detectChangesInBackground(&sync)
        let total = start.duration(to: clock.now)
        ticker.cancel()
        XCTAssertEqual(found, 0)
        print("BENCH sync pass, 5000 uploads: main actor before \(here), after longest stall \(longest), whole pass \(total)")
    }
}
