import SwiftData
import XCTest

/// Copies to other destinations and the fallback (docs/mirror-destinations.md,
/// "Tests"), on folders standing in for buckets.
final class MirrorDestinationsTests: XCTestCase {
    private var roots: [UUID: URL] = [:]

    override func tearDownWithError() throws {
        for root in roots.values { try? FileManager.default.removeItem(at: root) }
    }

    private func folderDestination(_ name: String, template: String = "{filename}.{ext}", encrypted: Bool = false) throws -> DestinationConfig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("AktarMirror-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var config = DestinationConfig(
            name: name, preset: .localFolder, accountID: nil, endpoint: root.path, region: "", bucket: "",
            publicBaseURL: "", objectPathTemplate: template, forcePathStyle: false, isDefault: false
        )
        if encrypted { config.encryption = .link }
        roots[config.id] = root
        return config
    }

    private func s3(_ name: String, encrypted: Bool = false) -> DestinationConfig {
        var config = DestinationConfig(
            name: name, preset: .minIO, accountID: nil, endpoint: "http://127.0.0.1:9000", region: "us-east-1", bucket: "b",
            publicBaseURL: "https://files.example.com", objectPathTemplate: "{short}.{ext}", forcePathStyle: true, isDefault: false
        )
        if encrypted { config.encryption = .link }
        return config
    }

    private var copier: MirrorCopier {
        let roots = roots
        return MirrorCopier { config in
            guard let root = roots[config.id] else { throw StorageError.folderNotFound }
            return LocalFolderBackend(config: config, root: root)
        }
    }

    // MARK: - Rules

    func testSelfFallbackAsMirrorAndDeletedIDsAreDropped() {
        var a = s3("A")
        let b = s3("B")
        let c = s3("C")
        let d = s3("D")
        let e = s3("E")
        let gone = UUID()
        a.mirrors = [a.id, b.id, gone, b.id, c.id, d.id, e.id]
        a.fallback = c.id
        let clean = MirrorRules.sanitized(a, among: [a, b, c, d, e])
        // Itself, the unknown id, the repeat and the fallback go; at most 3.
        XCTAssertEqual(clean.mirrors, [b.id, d.id, e.id])
        XCTAssertEqual(clean.fallback, c.id)

        a.fallback = a.id
        XCTAssertNil(MirrorRules.sanitized(a, among: [a, b]).fallback)
        a.fallback = gone
        a.mirrors = [gone]
        let empty = MirrorRules.sanitized(a, among: [a, b])
        XCTAssertNil(empty.fallback)
        XCTAssertNil(empty.mirrors)
    }

    func testEncryptedDestinationsOnlyUseEncryptedOnes() {
        var secret = s3("Secret", encrypted: true)
        let plain = s3("Plain")
        let sealed = s3("Sealed", encrypted: true)
        secret.mirrors = [plain.id, sealed.id]
        secret.fallback = plain.id
        let clean = MirrorRules.sanitized(secret, among: [secret, plain, sealed])
        XCTAssertEqual(clean.mirrors, [sealed.id])
        XCTAssertNil(clean.fallback)
        XCTAssertEqual(MirrorRules.mirrorCandidates(for: secret, among: [secret, plain, sealed]).map(\.name), ["Sealed"])
        // A plain destination may use an encrypting one.
        var open = plain
        open.mirrors = [sealed.id]
        XCTAssertEqual(MirrorRules.sanitized(open, among: [open, sealed]).mirrors, [sealed.id])
    }

    func testChainsAreNotFollowed() {
        var a = s3("A")
        var b = s3("B")
        let c = s3("C")
        a.mirrors = [c.id]
        a.fallback = b.id
        b.mirrors = [a.id]
        b.fallback = c.id
        let all = [a, b, c]
        // An upload that the fallback B took: A's mirrors, not B's.
        XCTAssertEqual(MirrorRules.mirrors(of: a, took: b, among: all).map(\.name), ["C"])
        XCTAssertEqual(MirrorRules.fallback(of: a, among: all)?.name, "B")
    }

    func testLoadDropsIDsOfDestinationsThatAreGone() throws {
        var a = s3("A")
        let b = s3("B")
        a.mirrors = [b.id, UUID()]
        a.fallback = UUID()
        let data = try XCTUnwrap(DestinationsFile.encode(.init(destinations: [a, b])))
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"mirrors\""))
        let loaded = try XCTUnwrap(DestinationsFile.decode(data))
        XCTAssertEqual(loaded.destinations[0].mirrors, [b.id])
        XCTAssertNil(loaded.destinations[0].fallback)
        // Older files have neither field.
        XCTAssertNil(loaded.destinations[1].mirrors)
    }

    func testTransferDoesNotCarryMirrorsOrFallback() throws {
        var a = s3("A")
        a.mirrors = [UUID()]
        a.fallback = UUID()
        let data = try DestinationTransfer.encodePayload(.init(destination: a, credentials: StorageCredentials(accessKeyId: "k", secretAccessKey: "s", sessionToken: nil), customTemplate: nil))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("mirrors"))
        XCTAssertFalse(text.contains("fallback"))
        let payload = try DestinationTransfer.decodePayload(data)
        XCTAssertNil(payload.destination.mirrors)
        XCTAssertNil(payload.destination.fallback)
    }

    func testFallbackOnlyForFailuresAnotherDestinationCouldFix() {
        XCTAssertTrue(MirrorRules.usesFallback(.init()))
        XCTAssertFalse(MirrorRules.usesFallback(.init(cancelled: true)))
        XCTAssertFalse(MirrorRules.usesFallback(.init(refusedByRule: true)))
        XCTAssertFalse(MirrorRules.usesFallback(.init(isReplace: true)))
        XCTAssertFalse(MirrorRules.usesFallback(.init(isFileRequest: true)))
        XCTAssertFalse(MirrorRules.usesFallback(.init(isFallbackTry: true)))
        XCTAssertFalse(MirrorRules.usesFallback(.init(offline: true)))
    }

    // MARK: - Copies

    func testCopyUsesTheMirrorsTemplateAndTheUploadedBytes() async throws {
        let mirror = try folderDestination("Backup", template: "backup/{filename}.{ext}")
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        let file = try makeTempFile(named: "staged", contents: bytes)
        let pending = MirrorCopier.pending(for: [mirror])
        let done = await copier.copy(pending[0], file: file, filename: "photo.webp", contentType: "image/webp", to: mirror)
        XCTAssertEqual(done.status, .done, done.error ?? "")
        XCTAssertEqual(done.objectKey, "backup/photo.webp")
        let written = try XCTUnwrap(roots[mirror.id]).appendingPathComponent("backup/photo.webp")
        XCTAssertEqual(try Data(contentsOf: written), bytes)
        XCTAssertNotNil(done.url)

        // A second copy of the same name is numbered, not written over.
        let again = await copier.copy(pending[0], file: file, filename: "photo.webp", contentType: "image/webp", to: mirror)
        XCTAssertEqual(again.objectKey, "backup/photo 2.webp")
        // A retry keeps the key it chose.
        var kept = pending[0]
        kept.objectKey = "backup/photo.webp"
        let retried = await copier.copy(kept, file: file, filename: "photo.webp", contentType: "image/webp", to: mirror)
        XCTAssertEqual(retried.objectKey, "backup/photo.webp")
    }

    func testFolderFilesKeepTheirStructureAndEncryptedKeysStay() async throws {
        let mirror = try folderDestination("Backup", template: "{year}/{filename}.{ext}")
        let file = try makeTempFile(named: "staged", contents: Data("x".utf8))
        let copy = MirrorCopier.pending(for: [mirror])[0]
        let folderFile = await copier.copy(copy, file: file, filename: "b.txt", contentType: "text/plain", to: mirror, folderPrefix: "site/", folderPath: "css/b.txt")
        XCTAssertEqual(folderFile.objectKey, "site/css/b.txt")
        let sealed = await copier.copy(copy, file: file, filename: "b.txt", contentType: "application/octet-stream", to: mirror, encryptedKey: "e/abcdefghijklmnopqrstuv")
        XCTAssertEqual(sealed.objectKey, "e/abcdefghijklmnopqrstuv")
    }

    func testFailedCopyIsRecordedAndRetryCopiesWorks() async throws {
        let good = try folderDestination("Good")
        let bad = try folderDestination("Bad")
        let file = try makeTempFile(named: "staged", contents: Data("hello".utf8))
        var working = roots
        working[bad.id] = nil
        let failing = working
        let flaky = MirrorCopier { config in
            guard let root = failing[config.id] else { throw StorageError.folderNotFound }
            return LocalFolderBackend(config: config, root: root)
        }
        let first = await flaky.run(
            MirrorCopier.pending(for: [good, bad]), destinations: [good, bad], source: { file },
            filename: "a.txt", contentType: "text/plain", update: { _ in }
        )
        XCTAssertEqual(first.map(\.status), [.done, .failed])
        XCTAssertNotNil(first[1].error)

        let retrying = MirrorCopier.retrying(first)
        XCTAssertEqual(retrying.map(\.status), [.done, .pending])
        XCTAssertNil(retrying[1].error)
        let updates = Counter()
        let second = await copier.run(
            retrying, destinations: [good, bad], source: { file },
            filename: "a.txt", contentType: "text/plain", update: { _ in updates.add() }
        )
        XCTAssertEqual(second.map(\.status), [.done, .done])
        // Only the pending one was sent again.
        XCTAssertEqual(updates.value, 1)
        XCTAssertEqual(try String(contentsOf: try XCTUnwrap(roots[bad.id]).appendingPathComponent("a.txt"), encoding: .utf8), "hello")
    }

    func testPendingCopiesResumeOrFailWithoutTheFile() async throws {
        let mirror = try folderDestination("Backup")
        let file = try makeTempFile(named: "staged", contents: Data("resumed".utf8))
        let pending = MirrorCopier.pending(for: [mirror])
        let resumed = await copier.run(pending, destinations: [mirror], source: { file }, filename: "r.txt", contentType: "text/plain", update: { _ in })
        XCTAssertEqual(resumed.first?.status, .done)

        let gone = await copier.run(pending, destinations: [mirror], source: { nil }, filename: "r.txt", contentType: "text/plain", update: { _ in })
        XCTAssertEqual(gone.first?.status, .failed)
        XCTAssertEqual(gone.first?.error, MirrorMessages.originalGone)

        let removed = await copier.run(pending, destinations: [], source: { file }, filename: "r.txt", contentType: "text/plain", update: { _ in })
        XCTAssertEqual(removed.first?.error, MirrorMessages.destinationGone)
    }

    func testDeleteWithAndWithoutTheCopies() async throws {
        let mirror = try folderDestination("Backup")
        let trashing = try folderDestination("Trashing")
        let file = try makeTempFile(named: "staged", contents: Data("bye".utf8))
        let copies = await copier.run(
            MirrorCopier.pending(for: [mirror, trashing]), destinations: [mirror, trashing], source: { file },
            filename: "d.txt", contentType: "text/plain", update: { _ in }
        )
        let mirrorFile = try XCTUnwrap(roots[mirror.id]).appendingPathComponent("d.txt")
        let trashFile = try XCTUnwrap(roots[trashing.id]).appendingPathComponent("d.txt")

        // Keep Copies: nothing is asked of the mirrors, the copies stay.
        XCTAssertTrue(FileManager.default.fileExists(atPath: mirrorFile.path))

        // Delete Copies Too: one is deleted, the other goes to its trash.
        // Only the one deleted for good is told as deleted (Aktar Edge
        // forgets it; a key in a trash can come back).
        let trashed = Counter()
        let deleted = Counter()
        let failures = await copier.deleteCopies(
            copies, destinations: [mirror, trashing],
            trash: { key, destination, _ in
                guard destination.name == "Trashing" else { return false }
                XCTAssertEqual(key, "d.txt")
                trashed.add()
                return true
            },
            deleted: { key, destination, _ in
                XCTAssertEqual(key, "d.txt")
                XCTAssertEqual(destination.name, "Backup")
                deleted.add()
            }
        )
        XCTAssertTrue(failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mirrorFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashFile.path))
        XCTAssertEqual(trashed.value, 1)
        XCTAssertEqual(deleted.value, 1)
    }

    // MARK: - Record and History Sync

    @MainActor
    func testRecordAndSyncCarryTheFields() throws {
        let record = UploadRecord(localFilename: "a.png", objectKey: "a.png", publicURLString: "https://x/a.png", destinationID: UUID(),
                                  destinationName: "Fallback", mimeType: "image/png", byteSize: 1)
        XCTAssertTrue(record.mirrorCopies.isEmpty)
        record.mirrorCopies = [
            MirrorCopy(destinationId: UUID().uuidString, destinationName: "Backup", objectKey: "b/a.png", url: "https://y/b/a.png", status: .done, error: nil),
            MirrorCopy(destinationId: UUID().uuidString, destinationName: "Other", objectKey: nil, url: nil, status: .failed, error: "No"),
        ]
        record.fallbackFrom = "Primary"
        let value = SyncHistory.fileValue(record)
        XCTAssertEqual(value["fallbackFrom"]?.stringValue, "Primary")
        XCTAssertEqual(value["mirrorCopies"]?.arrayValue?.count, 2)
        XCTAssertNil(value["mirrorCopies"]?.arrayValue?[1]["objectKey"])

        let copy = UploadRecord(localFilename: "", objectKey: "", publicURLString: "", destinationID: UUID(), destinationName: "", mimeType: "", byteSize: 0)
        SyncHistory.apply(file: value, to: copy, required: try XCTUnwrap(SyncHistory.required(value)))
        XCTAssertEqual(copy.mirrorCopies, record.mirrorCopies)
        XCTAssertEqual(copy.fallbackFrom, "Primary")

        // A record without them stays without them.
        let plain = UploadRecord(localFilename: "b", objectKey: "b", publicURLString: "https://x/b", destinationID: UUID(), destinationName: "", mimeType: "", byteSize: 0)
        let plainValue = SyncHistory.fileValue(plain)
        XCTAssertNil(plainValue["mirrorCopies"])
        XCTAssertNil(plainValue["fallbackFrom"])
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    func add() { lock.withLock { count += 1 } }
}
