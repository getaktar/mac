import SwiftData
import XCTest

final class HashTimingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AktarHash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testOnlyWaitsWhenItHasTo() {
        let plain = HashTiming(inPath: false, isWatched: false, isReplace: false, isMultipart: false, canAskStorage: true, mayBeThere: false)
        XCTAssertFalse(plain.waits)
        for change: (inout HashTiming) -> Void in [
            { $0.inPath = true }, { $0.isWatched = true }, { $0.isReplace = true }, { $0.isMultipart = true },
            { $0.canAskStorage = false }, { $0.mayBeThere = true },
        ] {
            var timing = plain
            change(&timing)
            XCTAssertTrue(timing.waits)
        }
    }

    /// Only an earlier upload that could be this file makes it wait.
    @MainActor
    func testEarlierUploadsOfTheSameSize() throws {
        let schema = HistorySyncEngineTests.schema
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let bucket = UUID()
        func add(_ size: Int, hash: String?, destination: UUID? = nil, change: (UploadRecord) -> Void = { _ in }) {
            let record = UploadRecord(localFilename: "a", objectKey: UUID().uuidString, publicURLString: "", destinationID: destination ?? bucket,
                                      destinationName: "", mimeType: "", byteSize: size, createdAt: .now)
            record.contentHash = hash
            change(record)
            context.insert(record)
        }
        func waits(_ size: Int64) -> Bool { context.mayHaveUploaded(byteSize: size, destinationID: bucket) }
        XCTAssertFalse(waits(10))
        add(10, hash: nil)
        add(10, hash: "x", destination: UUID())
        add(10, hash: "x") { $0.trashedAt = .now }
        add(10, hash: "x") { $0.remoteDeletedAt = .now }
        add(11, hash: "x")
        XCTAssertFalse(waits(10))
        XCTAssertTrue(waits(11))
        add(10, hash: "y")
        XCTAssertTrue(waits(10))
        XCTAssertFalse(waits(12))
        // No size in history: it could be any file.
        add(0, hash: "z")
        XCTAssertTrue(waits(12))
    }

    func testTheSameHashAsBefore() async throws {
        let url = try file("a.bin", Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }))
        let expected = try ContentHasher.hashes(of: url, md5: false, sha256: true).sha256
        let hash = await ParallelHash(of: url).value()
        XCTAssertNotNil(hash)
        XCTAssertEqual(hash, expected)
    }

    func testAFileWrittenToMeanwhileHasNoHash() async throws {
        let original = Data(repeating: 1, count: 100_000)
        // More bytes, as many bytes, another file in its place, none.
        let changes: [(URL) throws -> Void] = [
            { url in
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data([2]))
                try handle.close()
            },
            { url in
                let handle = try FileHandle(forWritingTo: url)
                try handle.write(contentsOf: Data([2]))
                try handle.close()
            },
            { try Data(repeating: 2, count: 100_000).write(to: $0, options: .atomic) },
            { try FileManager.default.removeItem(at: $0) },
        ]
        for (index, change) in changes.enumerated() {
            let url = try file("\(index).bin", original)
            let hash = ParallelHash(of: url)
            try change(url)
            let value = await hash.value()
            XCTAssertNil(value, "\(index)")
        }
    }

    /// Written to with its date put back, as some tools do.
    func testAChangeWithItsOldDateIsSeen() async throws {
        let url = try file("a.bin", Data(repeating: 1, count: 1_000))
        let date = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
        let hash = ParallelHash(of: url)
        try Data(repeating: 2, count: 1_000).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let value = await hash.value()
        XCTAssertNil(value)
    }

    func testAFileThatIsntThere() async {
        let value = await ParallelHash(of: folder.appendingPathComponent("no.bin")).value()
        XCTAssertNil(value)
    }
}
