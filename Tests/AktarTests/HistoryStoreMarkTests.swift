import SwiftData
import XCTest

/// A history file that's lost, emptied or put back from a backup while
/// `Sync.sqlite` stays (docs/history-sync.md, "A history that was
/// replaced"). A has its history on disk; B is another device.
@MainActor
final class HistoryStoreMarkTests: XCTestCase {
    private static let passphrase = "correct horse battery staple"
    private let destinationID = UUID()
    private var root: URL!

    /// One launch of the app over the files in `folder`.
    @MainActor
    private final class Launch {
        /// Kept: the context doesn't hold on to it.
        let container: ModelContainer
        let context: ModelContext
        let library: LibraryStore
        let db: SyncDatabase
        let engine: SyncEngine

        init(folder: URL, keys: MemorySyncKeyStore, storage: any SyncStorage, destination: DestinationConfig) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let schema = HistorySyncEngineTests.schema
            container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: folder.appendingPathComponent("default.store"))])
            context = container.mainContext
            library = LibraryStore(modelContext: context, isSyncEnabled: { true })
            db = SyncDatabase(url: folder.appendingPathComponent("Sync.sqlite"))
            engine = SyncEngine(db: db, history: SyncHistory(modelContext: context, library: library), keyStore: keys, storage: storage,
                                destinations: { [destination] }, deviceInfo: { (folder.lastPathComponent, "macos", "0.39.1") })
            engine.readBackDelay = .zero
        }

        var keys: [String] {
            ((try? context.fetch(FetchDescriptor<UploadRecord>())) ?? []).map(\.objectKey).sorted()
        }

        func record(_ key: String) -> UploadRecord? {
            try? context.fetch(FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.objectKey == key })).first
        }

        func delete(_ key: String) throws {
            context.delete(try XCTUnwrap(record(key)))
            try context.save()
        }
    }

    private let keysA = MemorySyncKeyStore()
    private let keysB = MemorySyncKeyStore()

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("AktarStoreMark-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bucket"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func launch(_ name: String) throws -> Launch {
        let bucket = root.appendingPathComponent("bucket")
        var config = DestinationConfig(name: "Folder", preset: .localFolder, accountID: nil, endpoint: bucket.path, region: "", bucket: "",
                                       publicBaseURL: "https://img.example.com", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: true)
        config.id = destinationID
        return try Launch(folder: root.appendingPathComponent(name), keys: name == "A" ? keysA : keysB,
                          storage: BackendSyncStorage(backend: LocalFolderBackend(config: config, root: bucket)), destination: config)
    }

    @discardableResult
    private func upload(_ key: String, on launch: Launch) throws -> UploadRecord {
        let record = UploadRecord(localFilename: key, objectKey: key, publicURLString: "https://img.example.com/\(key)", destinationID: destinationID,
                                  destinationName: "Folder", mimeType: "image/png", byteSize: 10)
        launch.context.insert(record)
        try launch.context.save()
        return record
    }

    private static let suffixes = ["", "-wal", "-shm"]

    private func files(of folder: String) -> [URL] {
        Self.suffixes.map { root.appendingPathComponent("\(folder)/default.store\($0)") }
    }

    private func removeStore() {
        for url in files(of: "A") { try? FileManager.default.removeItem(at: url) }
    }

    private func copyStore(from: String, to: String) throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent(to), withIntermediateDirectories: true)
        for (source, target) in zip(files(of: from), files(of: to)) {
            try? FileManager.default.removeItem(at: target)
            if FileManager.default.fileExists(atPath: source.path) { try FileManager.default.copyItem(at: source, to: target) }
        }
    }

    /// Three uploads from A and one from B on both, with a tag and a note.
    private func fill() async throws {
        let a = try launch("A"), b = try launch("B")
        for key in ["1.png", "2.png", "3.png"] { try upload(key, on: a) }
        let first = try XCTUnwrap(a.record("1.png"))
        let tag = try a.library.findOrCreateTag(named: "Work")
        a.library.addMembership(.tag, groupID: tag.id, uploadIDs: [first.id])
        a.library.setNote("Hello", for: first)
        _ = try await a.engine.create(passphrase: Self.passphrase, destinationID: destinationID)
        _ = try await b.engine.join(passphrase: Self.passphrase, destinationID: destinationID)
        try upload("b.png", on: b)
        _ = try await b.engine.run()
        _ = try await a.engine.run()
        XCTAssertEqual(a.keys, Self.all)
        XCTAssertEqual(b.keys, Self.all)
    }

    private static let all = ["1.png", "2.png", "3.png", "b.png"]

    /// A has everything again, and B never lost anything.
    private func assertRestored(_ expected: [String] = all, line: UInt = #line) async throws {
        let a = try launch("A"), b = try launch("B")
        _ = try await a.engine.run()
        XCTAssertEqual(a.keys, expected, line: line)
        XCTAssertFalse(a.db.index(type: "record").values.contains { $0.deleted }, line: line)
        _ = try await b.engine.run()
        XCTAssertEqual(b.keys, expected, line: line)
        let first = try XCTUnwrap(a.record("1.png"), line: line)
        XCTAssertEqual(first.note, "Hello", line: line)
        XCTAssertEqual(a.library.snapshot.tags(of: first.id).map(\.name), ["Work"], line: line)
        XCTAssertTrue(a.db.pending().isEmpty, line: line)
        // Nothing left to send.
        let again = try await a.engine.run()
        XCTAssertEqual(again.filesWritten, 0, line: line)
    }

    func testAMissingFile() async throws {
        try await fill()
        removeStore()
        try await assertRestored()
    }

    func testAnEmptyFile() async throws {
        try await fill()
        removeStore()
        XCTAssertTrue(FileManager.default.createFile(atPath: files(of: "A")[0].path, contents: Data()))
        try await assertRestored()
    }

    /// Something uploaded before the first sync with the new history is kept.
    func testANewHistoryWithAnUpload() async throws {
        try await fill()
        removeStore()
        _ = try { try upload("new.png", on: launch("A")) }()
        try await assertRestored(Self.all + ["new.png"])
    }

    func testAnOlderBackup() async throws {
        _ = try { try upload("1.png", on: launch("A")) }()
        try { try launch("A").delete("1.png") }()
        try copyStore(from: "A", to: "Backup")
        try await fill()
        try copyStore(from: "Backup", to: "A")
        try await assertRestored()
    }

    /// Values of an older copy aren't edits made here.
    func testAnOlderBackupsValuesAreNotEdits() async throws {
        try await fill()
        try copyStore(from: "A", to: "Backup")
        do {
            let a = try launch("A"), b = try launch("B")
            try upload("4.png", on: a)
            a.library.setNote("Newer", for: try XCTUnwrap(a.record("1.png")))
            _ = try await a.engine.run()
            _ = try await b.engine.run()
        }
        try copyStore(from: "Backup", to: "A")
        let a = try launch("A"), b = try launch("B")
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        for device in [a, b] {
            XCTAssertEqual(device.keys, ["1.png", "2.png", "3.png", "4.png", "b.png"])
            XCTAssertEqual(device.record("1.png")?.note, "Newer")
        }
    }

    /// Synced by a version that kept no mark, and emptied since.
    func testNoMarkYet() async throws {
        try await fill()
        do {
            let a = try launch("A")
            a.db.set("historyStore", nil as String?)
            a.db.set("historyLastRow", nil as String?)
        }
        removeStore()
        try await assertRestored()
    }

    /// The first run after the update changes nothing.
    func testNoMarkYetAndNothingLost() async throws {
        try await fill()
        let a = try launch("A")
        a.db.set("historyStore", nil as String?)
        try a.delete("2.png")
        let report = try await a.engine.run()
        XCTAssertEqual(report.filesWritten, 1)
        XCTAssertNotNil(a.db.string("historyStore"))
        let b = try launch("B")
        _ = try await b.engine.run()
        XCTAssertEqual(b.keys, ["1.png", "3.png", "b.png"])
    }

    /// The file goes away under the running app: nothing is sent until it's
    /// opened again, and then everything is back.
    func testTheFileIsGoneOrSwappedWhileOpen() async throws {
        try await fill()
        let b = try launch("B")
        do {
            let a = try launch("A")
            _ = try await a.engine.run()
            removeStore()
            await assertStops(a)
            // Another history in its place.
            _ = try { try upload("other.png", on: launch("Other")) }()
            try copyStore(from: "Other", to: "A")
            await assertStops(a)
        }
        _ = try await b.engine.run()
        XCTAssertEqual(b.keys, Self.all)
        try await assertRestored(Self.all + ["other.png"])
    }

    private func assertStops(_ launch: Launch, line: UInt = #line) async {
        let changes = launch.db.changeCount
        do {
            _ = try await launch.engine.run()
            XCTFail("expected the run to stop", line: line)
        } catch SyncFailure.storage {} catch { XCTFail("\(error)", line: line) }
        XCTAssertEqual(launch.db.changeCount, changes, line: line)
    }

    /// What's really deleted here still goes, all of it too, whichever rows
    /// it was and across launches.
    func testDeletionsStillTravel() async throws {
        try await fill()
        do {
            let a = try launch("A")
            try a.delete("3.png")
            try a.delete("b.png")
            _ = try await a.engine.run()
        }
        let b = try launch("B")
        _ = try await b.engine.run()
        XCTAssertEqual(b.keys, ["1.png", "2.png"])
        try { let a = try launch("A"); try a.delete("1.png"); try a.delete("2.png") }()
        let a = try launch("A")
        _ = try await a.engine.run()
        _ = try await b.engine.run()
        XCTAssertEqual(a.keys, [])
        XCTAssertEqual(b.keys, [])
    }

    /// Adding models, as updates do, leaves the store the same one.
    func testAMigrationKeepsTheMark() throws {
        let url = root.appendingPathComponent("migrated.store")
        var before: HistoryStoreMark?
        try {
            let old = Schema([UploadRecord.self])
            let container = try ModelContainer(for: old, configurations: [ModelConfiguration(schema: old, url: url)])
            container.mainContext.insert(UploadRecord(localFilename: "a", objectKey: "a", publicURLString: "https://x/a", destinationID: destinationID,
                                                      destinationName: "", mimeType: "", byteSize: 1))
            try container.mainContext.save()
            before = try HistoryStoreMark.read(container)
        }()
        let schema = HistorySyncEngineTests.schema
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        XCTAssertEqual(before?.lastRow, 1)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<UploadRecord>()), 1)
        XCTAssertEqual(try HistoryStoreMark.read(container), before)
    }

    func testAHistoryInMemoryHasNoMark() throws {
        let schema = HistorySyncEngineTests.schema
        XCTAssertNil(try HistoryStoreMark.read(ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])))
    }
}
