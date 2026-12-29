import XCTest

/// Download as ZIP's writer (docs/library.md, 3.3): STORE, UTF-8 names,
/// data descriptors, ZIP64, repeated names; checked with `unzip -t` and
/// `zipinfo`.
final class ZipStreamWriterTests: XCTestCase {
    private func temp(_ name: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)-\(name)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func write(_ files: [(String, Data)], to url: URL, chunk: Int = 7) throws {
        let writer = try ZipStreamWriter(url: url)
        for (name, data) in files {
            try writer.beginEntry(name: name, modified: Date(timeIntervalSince1970: 1_780_000_000), sizeHint: UInt64(data.count))
            var offset = 0
            while offset < data.count {
                let end = min(offset + chunk, data.count)
                try writer.write(chunk: data.subdata(in: offset..<end))
                offset = end
            }
            try writer.finishEntry()
        }
        XCTAssertEqual(try writer.close(), files.count)
    }

    func testStoredArchiveWithUTF8NamesPassesUnzip() throws {
        let url = temp("a.zip")
        var names = ZipEntryNames()
        let files = [
            (names.unique("Ekran Görüntüsü.png"), Data(repeating: 0xAB, count: 1000)),
            (names.unique("ekran görüntüsü.png"), Data("second".utf8)),
            (names.unique("notes.txt"), Data()),
            (names.unique("../../etc/passwd"), Data("safe".utf8)),
            (names.unique("日本語/テスト.txt"), Data("テスト".utf8)),
        ]
        XCTAssertEqual(files.map(\.0), ["Ekran Görüntüsü.png", "ekran görüntüsü (2).png", "notes.txt", "etc/passwd", "日本語/テスト.txt"])
        try write(files, to: url)
        let test = try run("/usr/bin/unzip", ["-t", url.path])
        XCTAssertEqual(test.status, 0, test.output)
        XCTAssertTrue(test.output.contains("No errors detected"), test.output)
        let info = try run("/usr/bin/zipinfo", ["-v", url.path])
        XCTAssertTrue(info.output.contains("stored"), info.output)
        XCTAssertFalse(info.output.contains("deflated"))
        // Extract and compare.
        let folder = temp("out")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(try run("/usr/bin/ditto", ["-x", "-k", url.path, folder.path]).status, 0)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Ekran Görüntüsü.png")), files[0].1)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("日本語/テスト.txt"), encoding: .utf8), "テスト")
    }

    /// A folder uploaded as a ZIP: tools that read an archive from front to
    /// back find the sizes before the data.
    func testSizesInTheHeaders() throws {
        for threshold: UInt64 in [0xFFFF_FFFF, 100] {
            ZipStreamWriter.zip64Threshold = threshold
            defer { ZipStreamWriter.zip64Threshold = 0xFFFF_FFFF }
            let url = temp("sizes.zip")
            let writer = try ZipStreamWriter(url: url, sizesInHeader: true)
            let photo = Data(repeating: 7, count: 1000)
            for (name, data, mode) in [("a/foto.jpg", photo, UInt16(0o644)), ("a/run.sh", Data("echo hi".utf8), 0o755), ("a/çöp", Data(), 0o644)] {
                try writer.beginEntry(name: name, sizeHint: UInt64(data.count), mode: mode)
                try writer.write(chunk: data)
                try writer.finishEntry()
            }
            try writer.close()

            let bytes = [UInt8](try Data(contentsOf: url))
            XCTAssertEqual(bytes[6] & 0x08, 0, "no descriptor")
            if threshold > 1000 { XCTAssertEqual(Array(bytes[18..<26]), [0xE8, 3, 0, 0, 0xE8, 3, 0, 0]) }
            let test = try run("/usr/bin/unzip", ["-t", url.path])
            XCTAssertEqual(test.status, 0, test.output)
            // Reads the headers in front of the files only.
            let folder = temp("out")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            XCTAssertEqual(try run("/usr/bin/bsdtar", ["-xf", url.path, "-C", folder.path]).status, 0)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("a/foto.jpg")), photo)
            XCTAssertTrue(FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent("a/run.sh").path))
            XCTAssertFalse(FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent("a/foto.jpg").path))
        }
    }

    func testAFolderOfPhotosIsStoredAndOneOfTextIsCompressed() async throws {
        let folder = temp("Album")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let photo = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        try photo.write(to: folder.appendingPathComponent("1.jpg"))
        try photo.write(to: folder.appendingPathComponent("sub/2.JPG"))
        try Data("#!/bin/sh\n".utf8).write(to: folder.appendingPathComponent("run.sh"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("run.sh").path)
        let name = folder.lastPathComponent

        let zip = try await FolderUpload.zip(folder, imageMetadata: .keepAll)
        addTeardownBlock { FolderUpload.removeZip(zip) }
        XCTAssertEqual(zip.lastPathComponent, name + ".zip")
        XCTAssertFalse(try run("/usr/bin/zipinfo", ["-v", zip.path]).output.contains("deflated"))
        let out = temp("out")
        XCTAssertEqual(try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path]).status, 0)
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent(name + "/sub/2.JPG")), photo)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: out.appendingPathComponent(name + "/run.sh").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: zip.deletingLastPathComponent().path), [name + ".zip"])

        try Data(repeating: 65, count: 300_000).write(to: folder.appendingPathComponent("log.txt"))
        let compressed = try await FolderUpload.zip(folder, imageMetadata: .keepAll)
        addTeardownBlock { FolderUpload.removeZip(compressed) }
        XCTAssertLessThan(try Data(contentsOf: compressed).count, 450_000)
    }

    func testDiscardedEntryIsLeftOut() throws {
        let url = temp("b.zip")
        let writer = try ZipStreamWriter(url: url)
        try writer.beginEntry(name: "ok.txt", sizeHint: 2)
        try writer.write(chunk: Data("ok".utf8))
        try writer.finishEntry()
        try writer.beginEntry(name: "failed.bin", sizeHint: 100)
        try writer.write(chunk: Data(repeating: 1, count: 50))
        try writer.discardEntry()
        try writer.beginEntry(name: "after.txt", sizeHint: 5)
        try writer.write(chunk: Data("after".utf8))
        try writer.finishEntry()
        XCTAssertEqual(try writer.close(), 2)
        let test = try run("/usr/bin/unzip", ["-t", url.path])
        XCTAssertEqual(test.status, 0, test.output)
        XCTAssertFalse(test.output.contains("failed.bin"))
        XCTAssertTrue(test.output.contains("after.txt"))
    }

    /// ZIP64 records, as written past 4 GB: the threshold is lowered so the
    /// test doesn't write 4 GB; the records are the same.
    func testZip64RecordsPassUnzip() throws {
        let original = ZipStreamWriter.zip64Threshold
        ZipStreamWriter.zip64Threshold = 1_000
        defer { ZipStreamWriter.zip64Threshold = original }
        let url = temp("c.zip")
        try write([
            ("big.bin", Data(repeating: 7, count: 5_000)),
            ("after-offset.bin", Data(repeating: 8, count: 10)),
            ("small.txt", Data("hi".utf8)),
        ], to: url, chunk: 999)
        let test = try run("/usr/bin/unzip", ["-t", url.path])
        XCTAssertEqual(test.status, 0, test.output)
        let bytes = try Data(contentsOf: url)
        XCTAssertNotNil(bytes.range(of: Data([0x50, 0x4B, 0x06, 0x06])), "ZIP64 end of central directory")
        XCTAssertNotNil(bytes.range(of: Data([0x50, 0x4B, 0x06, 0x07])), "ZIP64 locator")
        let info = try run("/usr/bin/zipinfo", ["-v", url.path])
        XCTAssertTrue(info.output.contains("5000 bytes"), info.output)
    }

    func testFileGrowingPastFourGigabytesWithoutZip64Fails() throws {
        let original = ZipStreamWriter.zip64Threshold
        ZipStreamWriter.zip64Threshold = 100
        defer { ZipStreamWriter.zip64Threshold = original }
        let writer = try ZipStreamWriter(url: temp("d.zip"))
        try writer.beginEntry(name: "a", sizeHint: 10)
        XCTAssertThrowsError(try writer.write(chunk: Data(repeating: 0, count: 200)))
    }

    /// A real archive over 4 GB from a sparse file; slow, so only with
    /// AKTAR_LONG_TESTS=1.
    func testRealZip64OverFourGigabytes() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AKTAR_LONG_TESTS"] == "1", "Set AKTAR_LONG_TESTS=1 to write a 4 GB ZIP.")
        let source = temp("sparse.bin")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: 4_400_000_000)
        try handle.close()
        let url = temp("e.zip")
        let writer = try ZipStreamWriter(url: url)
        try writer.beginEntry(name: "sparse.bin", sizeHint: 4_400_000_000)
        let reader = try FileHandle(forReadingFrom: source)
        while let chunk = try reader.read(upToCount: 8 << 20), !chunk.isEmpty { try writer.write(chunk: chunk) }
        try writer.finishEntry()
        try writer.close()
        XCTAssertEqual(try run("/usr/bin/unzip", ["-t", url.path]).status, 0)
    }
}
