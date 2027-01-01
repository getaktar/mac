import SwiftData
import XCTest

/// History sync between simulated devices (docs/history-sync.md,
/// "Integration"): each has its own in-memory history, Library store,
/// `Sync.sqlite` and key store, and they share a temporary folder through
/// the local folder backend, as a synced folder would.
@MainActor
final class HistorySyncEngineTests: XCTestCase {
    static let schema = Schema([UploadRecord.self, ShortLink.self, LibraryTag.self, LibraryCollection.self, LibraryMembership.self, LibraryGallery.self])
    static let passphrase = "correct horse battery staple"

    private var root: URL!
    private var devices: [Device] = []
    let destinationID = UUID()

    final class Device {
        let container: ModelContainer
        let library: LibraryStore
        let history: SyncHistory
        let db: SyncDatabase
        let keys = MemorySyncKeyStore()
        let engine: SyncEngine
        var clockOffset: TimeInterval = 0
        var removed: [UUID] = []

        @MainActor
        init(name: String, root: URL, storage: any SyncStorage, destinations: [DestinationConfig]) throws {
            container = try ModelContainer(for: HistorySyncEngineTests.schema, configurations: [ModelConfiguration(schema: HistorySyncEngineTests.schema, isStoredInMemoryOnly: true)])
            library = LibraryStore(modelContext: container.mainContext, isSyncEnabled: { true })
            history = SyncHistory(modelContext: container.mainContext, library: library)
            db = SyncDatabase(url: root.appendingPathComponent("\(name)-\(UUID().uuidString).sqlite"))
            engine = SyncEngine(db: db, history: history, keyStore: keys, storage: storage, destinations: { destinations },
                                deviceInfo: { (name, "macos", "0.28.0") })
            engine.readBackDelay = .zero
            history.onRecordRemoved = { [unowned self] id in self.removed.append(id) }
            engine.now = { [unowned self] in Date().addingTimeInterval(self.clockOffset) }
        }

        @MainActor var context: ModelContext { container.mainContext }

        @MainActor
        func records() -> [UploadRecord] {
            (try? context.fetch(FetchDescriptor<UploadRecord>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        }

        @MainActor
        func record(_ id: UUID) -> UploadRecord? { records().first { $0.id == id } }

        @MainActor
        @discardableResult
        func upload(_ key: String, destinationID: UUID, at date: Date = .now) -> UploadRecord {
            let record = UploadRecord(localFilename: (key as NSString).lastPathComponent, objectKey: key, publicURLString: "https://img.example.com/\(key)",
                                      destinationID: destinationID, destinationName: "Folder", mimeType: "image/png", byteSize: 10, createdAt: date)
            context.insert(record)
            try? context.save()
            return record
        }
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AktarSync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bucket"), withIntermediateDirectories: true)
        devices = []
    }

    override func tearDown() async throws {
        devices = []
        try? FileManager.default.removeItem(at: root)
    }

    private var bucket: URL { root.appendingPathComponent("bucket") }

    private func destination() -> DestinationConfig {
        var config = DestinationConfig(name: "Folder", preset: .localFolder, accountID: nil, endpoint: bucket.path, region: "", bucket: "",
                                       publicBaseURL: "https://img.example.com", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: true)
        config.id = destinationID
        return config
    }

    private func storage() -> any SyncStorage {
        BackendSyncStorage(backend: LocalFolderBackend(config: destination(), root: bucket))
    }

    private func makeDevice(_ name: String) throws -> Device {
        let device = try Device(name: name, root: root, storage: storage(), destinations: [destination()])
        devices.append(device)
        return device
    }

    /// A and B in one group.
    private func pair() async throws -> (Device, Device) {
        let a = try makeDevice("A")
        let b = try makeDevice("B")
        _ = try await a.engine.create(passphrase: Self.passphrase, destinationID: destinationID)
        _ = try await b.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
        return (a, b)
    }

    private func files(_ deviceID: String?, syncID: String?) -> [String] {
        guard let deviceID, let syncID else { return [] }
        let folder = bucket.appendingPathComponent(".aktar/sync/\(syncID)/\(deviceID)")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    // MARK: - Setting up

    func testCreateAndJoin() async throws {
        let a = try makeDevice("A")
        a.upload("a.png", destinationID: destinationID)
        _ = try await a.engine.create(passphrase: Self.passphrase, destinationID: destinationID)
        let read = try await a.engine.readHeader()
        let header = try XCTUnwrap(read)
        XCTAssertEqual(header.epoch, 1)
        XCTAssertEqual(header.iterations, 600_000)
        XCTAssertEqual(header.id, a.engine.syncID)
        XCTAssertEqual(a.keys.load()?.syncID, header.id)
        // The first sync wrote a snapshot and device.aks, no segments.
        XCTAssertEqual(files(a.engine.deviceID, syncID: header.id), ["device.aks", "snap-1-0000000000.aks"])

        // Starting again finds the group.
        let other = try makeDevice("Other")
        do {
            _ = try await other.engine.create(passphrase: Self.passphrase, destinationID: destinationID)
            XCTFail("expected groupExists")
        } catch SyncFailure.groupExists {}

        // Wrong passphrase.
        let b = try makeDevice("B")
        do {
            _ = try await b.engine.join(passphrase: "not the right passphrase", destinationID: destinationID)
            XCTFail("expected wrongPassphrase")
        } catch SyncFailure.wrongPassphrase {}
        XCTAssertFalse(b.engine.isEnabled)

        _ = try await b.engine.join(passphrase: "  " + Self.passphrase + "\n", destinationID: destinationID)
        XCTAssertEqual(b.records().map(\.objectKey), ["a.png"])
        XCTAssertEqual(b.records().first?.origin, a.engine.deviceID)
        XCTAssertNotEqual(a.engine.deviceID, b.engine.deviceID)
        // B knows A's name.
        XCTAssertEqual(b.db.device(try XCTUnwrap(a.engine.deviceID))?.name, "A")
    }

    func testJoinWithATransferredKey() async throws {
        let a = try makeDevice("A")
        _ = try await a.engine.create(passphrase: Self.passphrase, destinationID: destinationID)
        let material = try XCTUnwrap(a.keys.load())
        let b = try makeDevice("B")
        _ = try await b.engine.join(passphrase: nil, transferredKey: material, destinationID: destinationID)
        XCTAssertTrue(b.engine.isEnabled)
        // A key from before a passphrase change falls back to asking.
        let c = try makeDevice("C")
        var stale = material
        stale.key = Data(repeating: 1, count: 32)
        do {
            _ = try await c.engine.join(passphrase: nil, transferredKey: stale, destinationID: destinationID)
            XCTFail("expected wrongPassphrase")
        } catch SyncFailure.wrongPassphrase {}
    }

    // MARK: - Merging

    func testUploadsTagsNotesAndStarsTravel() async throws {
        let (a, b) = try await pair()
        let shot = a.upload("2026/12/shot.png", destinationID: destinationID)
        let tag = try a.library.findOrCreateTag(named: "Bug Report")
        a.library.addMembership(.tag, groupID: tag.id, uploadIDs: [shot.id])
        a.library.setStarred(true, for: [shot])
        _ = try await a.engine.run()
        _ = try await b.engine.run()

        let there = try XCTUnwrap(b.record(shot.id))
        XCTAssertEqual(there.objectKey, "2026/12/shot.png")
        XCTAssertTrue(there.isStarred)
        XCTAssertEqual(b.library.snapshot.tags(of: shot.id).map(\.name), ["Bug Report"])

        // A tag on A and a note on B: both kept.
        let tag2 = try a.library.findOrCreateTag(named: "Later")
        a.library.addMembership(.tag, groupID: tag2.id, uploadIDs: [shot.id])
        b.library.setNote("from B", for: there)
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        XCTAssertEqual(a.record(shot.id)?.note, "from B")
        XCTAssertEqual(Set(b.library.snapshot.tags(of: shot.id).map(\.name)), ["Bug Report", "Later"])
        XCTAssertEqual(Set(a.library.snapshot.tags(of: shot.id).map(\.name)), ["Bug Report", "Later"])

        // The same part on both: the later one wins.
        a.library.setNote("A first", for: try XCTUnwrap(a.record(shot.id)))
        _ = try await a.engine.run()
        try await Task.sleep(for: .milliseconds(5))
        b.library.setNote("B later", for: there)
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        XCTAssertEqual(a.record(shot.id)?.note, "B later")
        XCTAssertEqual(b.record(shot.id)?.note, "B later")

        // A tag removed on B.
        b.library.removeMembership(.tag, groupID: tag.id, uploadIDs: [shot.id])
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        XCTAssertEqual(a.library.snapshot.tags(of: shot.id).map(\.name), ["Later"])

        // Nothing changed: nothing written.
        let report = try await a.engine.run()
        XCTAssertEqual(report.filesWritten, 0)
        XCTAssertEqual(report.filesRead, 0)
    }

    /// A run that can't read the history stops like one that can't reach
    /// its storage, and the next one goes on as if nothing had happened.
    func testARunThatCantReadTheHistoryIsTriedAgain() async throws {
        struct ReadFailed: Error {}
        let (a, b) = try await pair()
        let kept = a.upload("kept.png", destinationID: destinationID)
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        XCTAssertEqual(b.records().count, 1)

        a.history.beforeFetch = { _ in throw ReadFailed() }
        do {
            _ = try await a.engine.run()
            XCTFail("expected a storage failure")
        } catch SyncFailure.storage {}
        a.history.beforeFetch = nil
        XCTAssertEqual(a.db.dirtyCount, 0)

        // B can't bring what A sent into its history: pending, not lost.
        a.upload("late.png", destinationID: destinationID)
        _ = try await a.engine.run()
        let reads = Reads()
        b.history.beforeFetch = { type in
            // The pass itself can be read; bringing the merged parts in can't.
            if type == UploadRecord.self, reads.next() > 1 { throw ReadFailed() }
        }
        do {
            _ = try await b.engine.run()
            XCTFail("expected a storage failure")
        } catch SyncFailure.storage {}
        b.history.beforeFetch = nil
        XCTAssertEqual(b.records().map(\.id), [kept.id])
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        XCTAssertEqual(b.records().count, 2)
        XCTAssertEqual(a.records().count, 2)
        XCTAssertEqual(b.db.pending().count, 0)
    }

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.withLock { count += 1; return count } }
    }

    func testDeleteWinsOverALaterEdit() async throws {
        let (a, b) = try await pair()
        let shot = a.upload("a.png", destinationID: destinationID)
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        // Removed from history on A, then edited on B.
        a.context.delete(try XCTUnwrap(a.record(shot.id)))
        try a.context.save()
        _ = try await a.engine.run()
        b.library.setNote("too late", for: try XCTUnwrap(b.record(shot.id)))
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        XCTAssertNil(a.record(shot.id))
        XCTAssertNil(b.record(shot.id))
        XCTAssertEqual(b.removed, [shot.id])
        // Only the record: the tombstone is kept for good.
        XCTAssertNotNil(b.db.rows(type: "record", id: shot.id.uuidString)["deleted"])
    }

    func testOfflineEditsOnBothThenReconnect() async throws {
        let (a, b) = try await pair()
        let one = a.upload("one.png", destinationID: destinationID)
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        // Both "offline": several edits each, no syncs.
        let two = a.upload("two.png", destinationID: destinationID)
        a.library.setStarred(true, for: [try XCTUnwrap(a.record(one.id))])
        let three = b.upload("three.png", destinationID: destinationID)
        let collection = try b.library.createCollection(named: "Trip")
        b.library.addMembership(.collection, groupID: collection.id, uploadIDs: [one.id, three.id])
        // Reconnect.
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        for device in [a, b] {
            XCTAssertEqual(Set(device.records().map(\.id)), [one.id, two.id, three.id])
            XCTAssertTrue(try XCTUnwrap(device.record(one.id)).isStarred)
            XCTAssertEqual(Set(device.library.uploadIDs(.collection, groupID: collection.id)), [one.id, three.id])
        }
    }

    func testSameNameTagsMergeIntoTheOlder() async throws {
        let (a, b) = try await pair()
        let shot = a.upload("a.png", destinationID: destinationID)
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        let older = try a.library.findOrCreateTag(named: "Bug")
        a.library.addMembership(.tag, groupID: older.id, uploadIDs: [shot.id])
        try await Task.sleep(for: .milliseconds(5))
        let newer = try b.library.findOrCreateTag(named: "bug")
        let other = b.upload("b.png", destinationID: destinationID)
        b.library.addMembership(.tag, groupID: newer.id, uploadIDs: [other.id])
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        for device in [a, b] {
            XCTAssertEqual(device.library.snapshot.tags.map(\.id), [older.id], "one tag left")
            XCTAssertEqual(Set(device.library.uploadIDs(.tag, groupID: older.id)), [shot.id, other.id])
        }
        XCTAssertEqual(a.db.rows(type: "tag", id: newer.id.uuidString)["deleted"]?.part.v?["mergedInto"]?.stringValue, older.id.uuidString)
    }

    /// Joining with history of its own: the same file on the same bucket
    /// (hand-made destinations with different ids) becomes one record.
    func testFirstSyncDedupe() async throws {
        let a = try makeDevice("A")
        let shared = a.upload("2026/12/a.png", destinationID: destinationID)
        _ = try await a.engine.create(passphrase: Self.passphrase, destinationID: destinationID)

        // B has the same bucket under another id, and the same file.
        var bConfig = destination()
        bConfig.id = UUID()
        bConfig.name = "Mine"
        let b = try Device(name: "B", root: root, storage: storage(), destinations: [bConfig])
        devices.append(b)
        let mine = b.upload("2026/12/a.png", destinationID: bConfig.id)
        let onlyB = b.upload("2026/12/b.png", destinationID: bConfig.id)
        b.library.setNote("B's note", for: mine)
        _ = try await b.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
        _ = try await a.engine.run()

        let survivor = min(shared.id.uuidString, mine.id.uuidString)
        let merged = survivor == shared.id.uuidString ? mine.id : shared.id
        for device in [a, b] {
            let ids = Set(device.records().map(\.id.uuidString))
            XCTAssertEqual(ids, [survivor, onlyB.id.uuidString])
            XCTAssertEqual(device.records().first { $0.id.uuidString == survivor }?.note, "B's note")
            XCTAssertEqual(device.db.rows(type: "record", id: merged.uuidString)["deleted"]?.part.v?["mergedInto"]?.stringValue, survivor)
        }
    }

    // MARK: - Clocks

    func testClockAheadIsMergedAndWarnedAbout() async throws {
        let (a, b) = try await pair()
        let shot = a.upload("a.png", destinationID: destinationID)
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        // B's clock is two days ahead: its edit is merged, and A warns.
        b.clockOffset = 2 * 86_400
        b.library.setNote("from the future", for: try XCTUnwrap(b.record(shot.id)))
        _ = try await b.engine.run()
        let report = try await a.engine.run()
        XCTAssertEqual(a.record(shot.id)?.note, "from the future")
        XCTAssertEqual(report.clockAhead[try XCTUnwrap(b.engine.deviceID)], 48)
        // A's own clock wasn't raised by it.
        XCTAssertLessThan(a.db.int("lastU") ?? 0, SyncHistory.ms(Date()) + 3_600_000)
    }

    /// A clock a little behind: an edit made after seeing another device's
    /// edit still orders after it.
    func testClockBehindStillOrdersAfterWhatItSaw() async throws {
        let (a, b) = try await pair()
        a.clockOffset = -30 * 60
        let fresh = a.upload("fresh.png", destinationID: destinationID)
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        b.library.setNote("B now", for: try XCTUnwrap(b.record(fresh.id)))
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        XCTAssertEqual(a.record(fresh.id)?.note, "B now")
        a.library.setNote("A after seeing B", for: try XCTUnwrap(a.record(fresh.id)))
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        XCTAssertEqual(b.record(fresh.id)?.note, "A after seeing B")
    }

    // MARK: - Damage and versions

    func testInterruptedAndDamagedFiles() async throws {
        let (a, b) = try await pair()
        let syncID = try XCTUnwrap(a.engine.syncID)
        let aID = try XCTUnwrap(a.engine.deviceID)
        let folder = bucket.appendingPathComponent(".aktar/sync/\(syncID)/\(aID)")
        a.upload("one.png", destinationID: destinationID)
        _ = try await a.engine.run()
        let segment = folder.appendingPathComponent("s-1-0000000001.aks")
        let good = try Data(contentsOf: segment)

        // Cut short: B doesn't advance past it, and reads it once whole.
        try good.prefix(good.count - 1).write(to: segment)
        _ = try await b.engine.run()
        XCTAssertTrue(b.records().isEmpty)
        try good.write(to: segment)
        _ = try await b.engine.run()
        XCTAssertEqual(b.records().map(\.objectKey), ["one.png"])

        // A flipped bit in a later segment, with one after it.
        a.upload("two.png", destinationID: destinationID)
        _ = try await a.engine.run()
        a.upload("three.png", destinationID: destinationID)
        _ = try await a.engine.run()
        let second = folder.appendingPathComponent("s-1-0000000002.aks")
        var flipped = try Data(contentsOf: second)
        flipped[40] ^= 1
        try flipped.write(to: second)
        _ = try await b.engine.run()
        XCTAssertEqual(b.records().map(\.objectKey), ["one.png"], "stops at the damaged one while it's new")
        // Over an hour later it's skipped; the gap is reported.
        b.clockOffset = 2 * 3600
        let report = try await b.engine.run()
        XCTAssertEqual(Set(b.records().map(\.objectKey)), ["one.png", "three.png"])
        XCTAssertEqual(report.damaged, [aID])

        // A temporary file left behind and a conflict copy are ignored.
        try Data("x".utf8).write(to: folder.appendingPathComponent(".s-1-0000000009.aks.tmp-abcd1234"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("s-1-0000000003 (conflicted copy).aks"))
        _ = try await b.engine.run()
    }

    func testNewerFilesAreNotSkipped() async throws {
        let (a, b) = try await pair()
        let syncID = try XCTUnwrap(a.engine.syncID)
        let aID = try XCTUnwrap(a.engine.deviceID)
        let key = try XCTUnwrap(a.keys.load()?.key)
        let folder = bucket.appendingPathComponent(".aktar/sync/\(syncID)/\(aID)")
        // Version byte 2.
        var bytes = try SyncCrypto.seal(key: key, path: "\(syncID)/\(aID)/s-1-0000000001.aks", type: .segment, epoch: 1, json: Data("{}".utf8))
        bytes[4] = 2
        try bytes.write(to: folder.appendingPathComponent("s-1-0000000001.aks"))
        var report = try await b.engine.run()
        XCTAssertTrue(report.newer)
        XCTAssertNil(b.db.seen(device: aID, epoch: 1).map(\.seq).flatMap { $0 > 0 ? $0 : nil })
        // `v: 2` inside.
        let json = SyncJSON.object(["v": 2, "type": "segment", "device": .string(aID), "seq": 1, "epoch": 1, "entities": [:]]).canonicalData
        try SyncCrypto.seal(key: key, path: "\(syncID)/\(aID)/s-1-0000000001.aks", type: .segment, epoch: 1, json: json)
            .write(to: folder.appendingPathComponent("s-1-0000000001.aks"))
        report = try await b.engine.run()
        XCTAssertTrue(report.newer)
    }

    /// Unknown entity types, parts and fields survive a read, a local edit
    /// and a snapshot.
    func testLenientDataSurvives() async throws {
        let (a, b) = try await pair()
        let syncID = try XCTUnwrap(a.engine.syncID)
        let key = try XCTUnwrap(a.keys.load()?.key)
        // A "newer app" device writes a segment by hand.
        let future = "FFFFFFFF-0000-4000-8000-000000000009"
        let recordID = UUID().uuidString
        let file: SyncJSON = ["objectKey": "f.png", "publicURL": "https://img.example.com/f.png", "destinationID": .string(destinationID.uuidString),
                              "createdAt": 1_796_000_000_000, "localFilename": "f.png", "futureField": ["nested": true]]
        let entities: [String: [SyncJSON]] = [
            "record": [["id": .string(recordID), "parts": ["file": ["u": 5, "d": .string(future), "v": file], "sparkle": ["u": 5, "d": .string(future), "v": 42]]]],
            "gadget": [["id": "G1", "parts": ["info": ["u": 5, "d": .string(future), "v": "x"]]]],
        ]
        let contents = SyncFileContents(type: "segment", device: future, seq: 1, epoch: 1, at: 5, covers: [:], entities: entities)
        let folder = bucket.appendingPathComponent(".aktar/sync/\(syncID)/\(future)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try SyncCrypto.seal(key: key, path: "\(syncID)/\(future)/s-1-0000000001.aks", type: .segment, epoch: 1, json: contents.json())
            .write(to: folder.appendingPathComponent("s-1-0000000001.aks"))
        _ = try await a.engine.run()
        let record = try XCTUnwrap(a.record(try XCTUnwrap(UUID(uuidString: recordID))))
        XCTAssertEqual(record.objectKey, "f.png")
        // A local edit of the file keeps the unknown field.
        record.localFilename = "renamed.png"
        try a.context.save()
        _ = try await a.engine.run()
        let v = try XCTUnwrap(a.db.rows(type: "record", id: recordID)["file"]?.part.v)
        XCTAssertEqual(v["localFilename"]?.stringValue, "renamed.png")
        XCTAssertEqual(v["futureField"]?["nested"]?.boolValue, true)
        XCTAssertEqual(a.db.rows(type: "record", id: recordID)["sparkle"]?.part.v, 42)
        // B, through A's snapshot (a compaction), has everything.
        a.engine.segmentsPerSnapshot = 1
        a.library.setNote("x", for: record)
        _ = try await a.engine.run()
        let c = try makeDevice("C")
        // Only A's snapshot is read on C's first sync; the hand-written
        // device folder is read too, so remove it to prove the snapshot
        // carries the data.
        try FileManager.default.removeItem(at: folder)
        _ = try await c.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
        XCTAssertEqual(c.db.rows(type: "gadget", id: "G1")["info"]?.part.v, "x")
        XCTAssertEqual(c.db.rows(type: "record", id: recordID)["file"]?.part.v?["futureField"]?["nested"]?.boolValue, true)
        XCTAssertEqual(c.record(try XCTUnwrap(UUID(uuidString: recordID)))?.localFilename, "renamed.png")
        _ = b
    }

    // MARK: - Clones, compaction

    func testCloneTakesANewDeviceID() async throws {
        let (a, b) = try await pair()
        a.upload("a.png", destinationID: destinationID)
        _ = try await a.engine.run()
        // C is a copy of A's data folder: same state, same key.
        let c = try makeDevice("C")
        try FileManager.default.removeItem(at: c.db.url)
        try FileManager.default.copyItem(at: a.db.url, to: c.db.url)
        for suffix in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: a.db.url.path + suffix) {
            try? FileManager.default.removeItem(atPath: c.db.url.path + suffix)
            try FileManager.default.copyItem(atPath: a.db.url.path + suffix, toPath: c.db.url.path + suffix)
        }
        let cloned = SyncDatabase(url: c.db.url)
        XCTAssertEqual(cloned.string("deviceID"), a.engine.deviceID)
        try c.keys.save(try XCTUnwrap(a.keys.load()))
        // And its history (Migration Assistant copies both).
        for original in a.records() {
            let value = SyncHistory.fileValue(original)
            let copy = UploadRecord(id: original.id, localFilename: "", objectKey: "", publicURLString: "", destinationID: destinationID,
                                    destinationName: "", mimeType: "", byteSize: 0)
            c.context.insert(copy)
            SyncHistory.apply(file: value, to: copy, required: try XCTUnwrap(SyncHistory.required(value)))
        }
        try c.context.save()
        let config = destination()
        let cEngine = SyncEngine(db: cloned, history: c.history, keyStore: c.keys, storage: storage(), destinations: { [config] }, deviceInfo: { ("C", "macos", "0.28.0") })
        // A writes on.
        a.upload("b.png", destinationID: destinationID)
        _ = try await a.engine.run()
        let report = try await cEngine.run()
        XCTAssertTrue(report.clone)
        XCTAssertNotEqual(cEngine.deviceID, a.engine.deviceID)
        XCTAssertEqual(Set(c.records().map(\.objectKey)), ["a.png", "b.png"])
        // A isn't affected.
        let again = try await a.engine.run()
        XCTAssertFalse(again.clone)
        _ = b
    }

    func testCompactionAndCatchingUpThroughTheSnapshot() async throws {
        let (a, _) = try await pair()
        a.engine.segmentsPerSnapshot = 3
        for index in 0..<5 {
            a.upload("f\(index).png", destinationID: destinationID)
            _ = try await a.engine.run()
        }
        let names = files(a.engine.deviceID, syncID: a.engine.syncID)
        XCTAssertEqual(names.filter { $0.hasPrefix("snap-") }.count, 1, "one snapshot: the previous one is deleted")
        // A late joiner reads the snapshot and the segments after it.
        let c = try makeDevice("C")
        _ = try await c.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
        XCTAssertEqual(c.records().count, 5)

        // Self-healing: A's snapshot deleted by hand is written again.
        let folder = bucket.appendingPathComponent(".aktar/sync/\(try XCTUnwrap(a.engine.syncID))/\(try XCTUnwrap(a.engine.deviceID))")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasPrefix("snap-") {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        _ = try await a.engine.run()
        XCTAssertEqual(files(a.engine.deviceID, syncID: a.engine.syncID).filter { $0.hasPrefix("snap-") }.count, 1)
    }

    func testSegmentsSplitAtOneMegabyte() async throws {
        let (a, b) = try await pair()
        for index in 0..<2_600 {
            let record = UploadRecord(localFilename: String(repeating: "n", count: 300) + "\(index)", objectKey: "k\(index)", publicURLString: "https://img.example.com/k\(index)",
                                      destinationID: destinationID, destinationName: "Folder", mimeType: "image/png", byteSize: 1)
            a.context.insert(record)
        }
        try a.context.save()
        let report = try await a.engine.run()
        XCTAssertGreaterThanOrEqual(report.filesWritten, 2)
        _ = try await b.engine.run()
        XCTAssertEqual(b.records().count, 2_600)
    }

    // MARK: - Managing

    func testPassphraseChangeAndRejoin() async throws {
        let (a, b) = try await pair()
        a.upload("a.png", destinationID: destinationID)
        _ = try await a.engine.run()
        let newPassphrase = "another long passphrase"
        do {
            try await a.engine.changePassphrase(current: "wrong passphrase here", new: newPassphrase)
            XCTFail("expected wrongPassphrase")
        } catch SyncFailure.wrongPassphrase {}
        try await a.engine.changePassphrase(current: Self.passphrase, new: newPassphrase)
        XCTAssertEqual(a.engine.epoch, 2)
        let changed = try await a.engine.readHeader()
        XCTAssertEqual(changed?.epoch, 2)
        // Old-epoch files are gone.
        XCTAssertTrue(files(a.engine.deviceID, syncID: a.engine.syncID).allSatisfy { !$0.hasPrefix("s-1-") && !$0.hasPrefix("snap-1-") })
        XCTAssertTrue(files(b.engine.deviceID, syncID: b.engine.syncID).allSatisfy { !$0.hasPrefix("s-1-") && !$0.hasPrefix("snap-1-") })

        // B, which was offline, made a change meanwhile and is asked.
        b.upload("b.png", destinationID: destinationID)
        do {
            _ = try await b.engine.run()
            XCTFail("expected passphraseChanged")
        } catch SyncFailure.passphraseChanged {}
        do {
            _ = try await b.engine.rejoin(passphrase: Self.passphrase)
            XCTFail("expected wrongPassphrase")
        } catch SyncFailure.wrongPassphrase {}
        _ = try await b.engine.rejoin(passphrase: newPassphrase)
        XCTAssertEqual(Set(b.records().map(\.objectKey)), ["a.png", "b.png"])
        _ = try await a.engine.run()
        XCTAssertEqual(Set(a.records().map(\.objectKey)), ["a.png", "b.png"])
    }

    func testRemoveDeviceTurnOffAndReset() async throws {
        let (a, b) = try await pair()
        let bID = try XCTUnwrap(b.engine.deviceID)
        a.engine.removeDevice(bID)
        _ = try await a.engine.run()
        do {
            _ = try await b.engine.run()
            XCTFail("expected removed")
        } catch SyncFailure.removed(let by) {
            XCTAssertEqual(by, "A")
        }

        // Turn off: device.aks says it left; local state goes.
        let c = try makeDevice("C")
        _ = try await c.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
        let cID = try XCTUnwrap(c.engine.deviceID)
        await c.engine.turnOff()
        XCTAssertFalse(c.engine.isEnabled)
        XCTAssertNil(c.keys.load())
        _ = try await a.engine.run()
        XCTAssertEqual(a.db.device(cID)?.left, true)

        // Reset: everything under .aktar/sync/ goes; others see it.
        try await a.engine.reset()
        XCTAssertFalse(FileManager.default.fileExists(atPath: bucket.appendingPathComponent(".aktar/sync/sync.json").path))
        let d = try makeDevice("D")
        _ = try await d.engine.create(passphrase: Self.passphrase, destinationID: destinationID)
        let e = try makeDevice("E")
        _ = try await e.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
        try await d.engine.reset()
        do {
            _ = try await e.engine.run()
            XCTFail("expected reset")
        } catch SyncFailure.reset {}
    }

    func testMissingHeaderWithOwnFilesIsAStorageError() async throws {
        let (_, b) = try await pair()
        let syncID = try XCTUnwrap(b.engine.syncID)
        let bID = try XCTUnwrap(b.engine.deviceID)
        // Only sync.json gone (a wrong endpoint or a proxy answering 404):
        // B's own files are still there, so it's not a reset.
        let sync = bucket.appendingPathComponent(".aktar/sync")
        try FileManager.default.removeItem(at: sync.appendingPathComponent("sync.json"))
        do {
            _ = try await b.engine.run()
            XCTFail("expected storage")
        } catch SyncFailure.storage(let message) {
            XCTAssertTrue(message.contains("sync.json"), message)
        }
        XCTAssertTrue(b.engine.isEnabled)
        XCTAssertEqual(b.keys.load()?.syncID, syncID)
        XCTAssertEqual(b.engine.deviceID, bID)
        XCTAssertFalse(files(bID, syncID: syncID).isEmpty)
    }

    func testMissingHeaderAndOwnFolderIsAReset() async throws {
        let (_, b) = try await pair()
        let syncID = try XCTUnwrap(b.engine.syncID)
        let bID = try XCTUnwrap(b.engine.deviceID)
        let sync = bucket.appendingPathComponent(".aktar/sync")
        try FileManager.default.removeItem(at: sync.appendingPathComponent("sync.json"))
        try FileManager.default.removeItem(at: sync.appendingPathComponent("\(syncID)/\(bID)"))
        do {
            _ = try await b.engine.run()
            XCTFail("expected reset")
        } catch SyncFailure.reset {}
    }

    func testHeaderNewerVersionWritesNothing() async throws {
        let a = try makeDevice("A")
        let header = bucket.appendingPathComponent(".aktar/sync/sync.json")
        try FileManager.default.createDirectory(at: header.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"aktarSync":2,"id":"x"}"#.utf8).write(to: header)
        do {
            _ = try await a.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
            XCTFail("expected newerHeader")
        } catch SyncFailure.newerHeader {}
        try Data(#"{"aktarSync":1,"id":5}"#.utf8).write(to: header)
        do {
            _ = try await a.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
            XCTFail("expected damagedHeader")
        } catch SyncFailure.damagedHeader {}
    }

    func testProbe() async throws {
        let a = try makeDevice("A")
        try await a.engine.probe()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bucket.appendingPathComponent(".aktar/sync").path), [])
    }
}
