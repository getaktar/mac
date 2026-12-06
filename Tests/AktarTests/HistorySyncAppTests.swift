import SwiftData
import XCTest

/// History sync's edges with the rest of the app: the QR transfer's `sync`
/// field, which destinations can hold sync, and `.aktar/sync/` being out of
/// reach of uploads, moves and the bucket view (docs/history-sync.md).
final class HistorySyncAppTests: XCTestCase {
    private func destination(_ preset: ProviderPreset, endpoint: String = "https://storage.example.com", bucket: String = "files") -> DestinationConfig {
        DestinationConfig(name: preset.rawValue, preset: preset, accountID: nil, endpoint: endpoint, region: "auto", bucket: bucket,
                          publicBaseURL: "https://img.example.com", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false)
    }

    func testTransferCarriesTheSyncKeyOnlyWhenAsked() throws {
        let credentials = StorageCredentials(accessKeyId: "id", secretAccessKey: "secret", sessionToken: nil)
        let config = destination(.cloudflareR2)
        let material = SyncKeyMaterial(key: Data(repeating: 9, count: 32), syncID: "Q2v8Zr4NkT6pWm1XyB7cHd", epoch: 3)
        var payload = DestinationTransfer.Payload(destination: config, credentials: credentials, customTemplate: nil)
        // Without: no field, and an S3 destination stays format 1.
        let plain = try DestinationTransfer.encodePayload(payload)
        XCTAssertNil((try JSONSerialization.jsonObject(with: plain) as? [String: Any])?["sync"])
        XCTAssertNil(try DestinationTransfer.decodePayload(plain).sync)

        payload.sync = material
        let data = try DestinationTransfer.encodePayload(payload)
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["v"] as? Int, 1, "the format version is unchanged")
        let sync = try XCTUnwrap(root["sync"] as? [String: Any])
        XCTAssertEqual(sync["id"] as? String, material.syncID)
        XCTAssertEqual(sync["epoch"] as? Int, 3)
        XCTAssertEqual(sync["key"] as? String, SyncCrypto.base64URL(material.key))
        // Never the passphrase.
        XCTAssertEqual(Set(sync.keys), ["id", "epoch", "key"])
        XCTAssertEqual(try DestinationTransfer.decodePayload(data).sync, material)

        // Through the whole envelope.
        let code = DestinationTransfer.generateCode()
        let opened = try DestinationTransfer.open(try DestinationTransfer.seal(payload, code: code), code: code)
        XCTAssertEqual(opened.sync, material)

        // Lenient: a malformed field is dropped, the import still works.
        for broken: Any in [["id": "x", "epoch": 1, "key": "short"], ["id": "x", "epoch": "1", "key": SyncCrypto.base64URL(material.key)], "nope"] {
            var object = root
            object["sync"] = broken
            let decoded = try DestinationTransfer.decodePayload(try JSONSerialization.data(withJSONObject: object))
            XCTAssertNil(decoded.sync)
            XCTAssertEqual(decoded.destination.bucket, config.bucket)
        }
    }

    func testWhichDestinationsCanHoldSync() {
        for preset in [ProviderPreset.cloudflareR2, .amazonS3, .minIO, .customS3, .webdav, .nextcloud, .sftp, .ftp, .ftps, .localFolder] {
            XCTAssertTrue(destination(preset).canHoldSync, preset.rawValue)
            XCTAssertNil(destination(preset).syncIneligibleReason)
        }
        for preset in [ProviderPreset.customHTTP, .immich, .scp, .github, .pcloud] {
            XCTAssertFalse(destination(preset).canHoldSync, preset.rawValue)
            XCTAssertNotNil(destination(preset).syncIneligibleReason)
        }
    }

    func testSyncFolderIsProtectedAndHidden() {
        XCTAssertEqual(ObjectKeyGenerator.problem(withUserKey: ".aktar/sync/x.png"), .syncFolder)
        XCTAssertEqual(ObjectKeyGenerator.problem(withUserKey: ".aktar/sync/", allowsTrailingSlash: true), .syncFolder)
        XCTAssertEqual(ObjectKeyGenerator.problem(withUserKey: ".aktar/sync"), .syncFolder)
        XCTAssertNil(ObjectKeyGenerator.problem(withUserKey: ".aktar/syncing/x.png"))
        XCTAssertNil(ObjectKeyGenerator.problem(withUserKey: "aktar/sync/x.png"))
        XCTAssertNotNil(ThumbnailKeys.problem(withPrefix: ".aktar/sync/thumbs/"))
        // The bucket view's rule: hidden with the thumbnail folders, and
        // `.aktar/` when it only leads to hidden folders.
        let hidden = [ThumbnailKeys.defaultPrefix, SyncLayout.rootPrefix]
        XCTAssertTrue(ThumbnailKeys.isHiddenFolder(".aktar/", prefixes: hidden))
        XCTAssertTrue(ThumbnailKeys.isHiddenFolder(".aktar/sync/", prefixes: hidden))
        XCTAssertTrue(ThumbnailKeys.isHiddenFolder(".aktar/sync/Q2v8Zr4NkT6pWm1XyB7cHd/", prefixes: hidden))
        XCTAssertTrue(ThumbnailKeys.isThumbnail(".aktar/sync/sync.json", prefixes: hidden))
        XCTAssertFalse(ThumbnailKeys.isHiddenFolder("photos/", prefixes: hidden))
    }

    /// The tags and memberships purge stays off while sync is on.
    @MainActor
    func testTombstonesStayWhileSyncIsOn() throws {
        let schema = HistorySyncEngineTests.schema
        let container = try ModelContainerFactory.inMemory(schema)
        var syncOn = true
        let store = LibraryStore(modelContext: container.mainContext, isSyncEnabled: { syncOn })
        let tag = try store.findOrCreateTag(named: "Old", now: .now.addingTimeInterval(-400 * 86_400))
        store.delete(.tag, id: tag.id, now: .now.addingTimeInterval(-300 * 86_400))
        XCTAssertEqual(store.purgeTombstones(), 0)
        syncOn = false
        XCTAssertEqual(store.purgeTombstones(), 1)
    }
}

enum ModelContainerFactory {
    static func inMemory(_ schema: Schema) throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }
}

/// WebDAV writes go to a temporary name in the same folder and are moved
/// over the target (docs/history-sync.md, "Layout in the storage").
final class HistorySyncWebDAVTests: XCTestCase {
    func testWritesGoThroughATemporaryNameAndMove() async throws {
        let files = FileStore()
        RESTStub.shared.reset { request in
            let path = request.url.path
            switch request.method {
            case "MKCOL": return .status(201)
            case "PUT":
                files.set(path, request.body)
                return .status(201)
            case "MOVE":
                guard let destination = request.header("Destination").flatMap(URL.init(string:))?.path, let body = files.get(path) else { return .status(404) }
                files.set(destination, body)
                files.set(path, nil)
                return .status(201)
            case "GET":
                guard let body = files.get(path) else { return .status(404) }
                return .status(200, String(decoding: body, as: UTF8.self))
            default:
                return .status(204)
            }
        }
        let config = DestinationConfig(name: "DAV", preset: .webdav, accountID: nil, endpoint: "https://dav.example.com/files", region: "", bucket: "",
                                       publicBaseURL: "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false)
        let backend = WebDAVBackend(config: config, credentials: StorageCredentials(accessKeyId: "u", secretAccessKey: "p", sessionToken: nil), session: RESTStub.session())
        let storage = BackendSyncStorage(backend: backend)
        try await storage.put(key: ".aktar/sync/G/D/s-1-0000000001.aks", data: Data("sealed".utf8), onlyIfNew: false)

        let requests = RESTStub.shared.requests
        let put = try XCTUnwrap(requests.first { $0.method == "PUT" })
        XCTAssertTrue(put.url.lastPathComponent.hasPrefix(".s-1-0000000001.aks.tmp-"), put.url.path)
        let move = try XCTUnwrap(requests.first { $0.method == "MOVE" })
        XCTAssertEqual(move.header("Overwrite"), "T")
        XCTAssertTrue(move.header("Destination")?.hasSuffix("/files/.aktar/sync/G/D/s-1-0000000001.aks") ?? false)
        let read = try await storage.get(key: ".aktar/sync/G/D/s-1-0000000001.aks", maxBytes: 1024)
        XCTAssertEqual(read?.data, Data("sealed".utf8))
        // The temporary name doesn't match the patterns readers look for.
        XCTAssertNil(SyncLayout.parse(name: put.url.lastPathComponent))
    }

    private final class FileStore: @unchecked Sendable {
        private var files: [String: Data] = [:]
        private let lock = NSLock()
        func set(_ path: String, _ data: Data?) { lock.withLock { files[path] = data } }
        func get(_ path: String) -> Data? { lock.withLock { files[path] } }
    }
}
