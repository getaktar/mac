import XCTest

/// Same links, different bucket (docs/aktar-edge.md, O4): which
/// destinations can take the files, the origins sent to the Worker, the
/// copy, the hand-over at the end, the state file, and Edge on a non-R2
/// destination.
@MainActor
final class EdgeMoveTests: XCTestCase {
    private static let edge = EdgeSettings(
        url: "https://files.example.com", mode: .route, accountId: "acc", worker: "aktar-edge-aktar", databaseId: "db-1",
        zoneId: "z", routeId: "r", version: "1.0.0"
    )

    private static let sourceID = UUID(uuidString: "9F1C2B3A-0000-4D5E-8F90-ABCDEF012345")!

    private static func r2Source(edge: EdgeSettings? = EdgeMoveTests.edge) -> DestinationConfig {
        DestinationConfig(
            id: sourceID, name: "R2", preset: .cloudflareR2, accountID: "acc", endpoint: "https://acc.r2.cloudflarestorage.com", region: "auto",
            bucket: "aktar", publicBaseURL: "https://files.example.com", objectPathTemplate: "{short}.{ext}", forcePathStyle: false,
            isDefault: true, edge: edge
        )
    }

    private static func b2(_ name: String = "B2", endpoint: String = "https://s3.eu-central-003.backblazeb2.com", bucket: String = "files",
                           publicBaseURL: String = "https://f003.backblazeb2.com/file/files", edge: EdgeSettings? = nil) -> DestinationConfig {
        DestinationConfig(
            name: name, preset: .backblazeB2, endpoint: endpoint, region: "eu-central-003", bucket: bucket, publicBaseURL: publicBaseURL,
            objectPathTemplate: "{filename}", forcePathStyle: false, isDefault: false, edge: edge
        )
    }

    private static let credentials = StorageCredentials(accessKeyId: "AKID", secretAccessKey: "SECRET", sessionToken: nil)

    // MARK: - Targets

    func testTargetsAreOtherS3DestinationsTheWorkerCanRead() {
        let source = Self.r2Source()
        XCTAssertEqual(EdgeMove.targetProblem(source, sourceID: source.id), .notS3)
        XCTAssertNil(EdgeMove.targetProblem(Self.b2(), sourceID: source.id))
        XCTAssertEqual(EdgeMove.targetProblem(Self.b2(endpoint: "http://minio.local:9000"), sourceID: source.id), .endpoint)
        XCTAssertEqual(EdgeMove.targetProblem(Self.b2(endpoint: "https://example.com/s3"), sourceID: source.id), .endpoint)
        XCTAssertEqual(EdgeMove.targetProblem(Self.b2(edge: Self.edge), sourceID: source.id), .hasEdge)
        XCTAssertEqual(EdgeMove.targetProblem(Self.b2(bucket: " "), sourceID: source.id), .notS3)
        let webdav = DestinationConfig(name: "DAV", preset: .webdav, endpoint: "https://dav.example.com", region: "", bucket: "",
                                       publicBaseURL: "https://dav.example.com", objectPathTemplate: "{filename}", forcePathStyle: false, isDefault: false)
        XCTAssertEqual(EdgeMove.targetProblem(webdav, sourceID: source.id), .notS3)

        XCTAssertEqual(EdgeMove.TargetProblem.hasEdge.message, "This destination has its own Aktar Edge.")
        XCTAssertEqual(EdgeMove.TargetProblem.notS3.message, "Pick an S3-compatible destination.")
        XCTAssertEqual(EdgeMove.TargetProblem.endpoint.message, "Edge reads only from an https endpoint without a folder after the domain.")

        // Usable ones first; the source isn't listed.
        let http = Self.b2("Local MinIO", endpoint: "http://minio.local:9000")
        let good = Self.b2("Wasabi", endpoint: "s3.wasabisys.com")
        let listed = EdgeMove.targets(for: source, among: [source, http, webdav, good])
        XCTAssertEqual(listed.map(\.destination.name), ["Wasabi", "Local MinIO", "DAV"])
        XCTAssertEqual(listed.map(\.problem), [nil, .endpoint, .notS3])

        // Route mode only.
        XCTAssertTrue(EdgeMove.canMove(source))
        var workersDev = Self.edge
        workersDev.mode = .workersDev
        XCTAssertFalse(EdgeMove.canMove(Self.r2Source(edge: workersDev)))
        XCTAssertFalse(EdgeMove.canMove(Self.b2()))
    }

    // MARK: - Origins

    func testOriginIDsAndEndpoints() {
        XCTAssertEqual(EdgeMove.originID(destinationID: "9F1C2B3A-0000-4D5E-8F90-ABCDEF012345"), "s3-9f1c2b3a-0000-4d5e-8f90-abcdef012345")
        XCTAssertEqual(EdgeMove.originID(destinationID: "My Dest__2"), "s3-my-dest-2")
        XCTAssertEqual(EdgeMove.originID(destinationID: String(repeating: "a", count: 36) + "-bbbb"), "s3-" + String(repeating: "a", count: 36))
        XCTAssertEqual(EdgeMove.originID(destinationID: String(repeating: "x", count: 80)).count, 40)

        XCTAssertEqual(EdgeMove.originEndpoint("https://s3.eu-central-003.backblazeb2.com/"), "https://s3.eu-central-003.backblazeb2.com")
        XCTAssertEqual(EdgeMove.originEndpoint("s3.wasabisys.com"), "https://s3.wasabisys.com")
        XCTAssertEqual(EdgeMove.originEndpoint("https://minio.example.com:9000"), "https://minio.example.com:9000")
        XCTAssertNil(EdgeMove.originEndpoint("http://minio.example.com"))
        XCTAssertNil(EdgeMove.originEndpoint("https://example.com/s3"))
        XCTAssertNil(EdgeMove.originEndpoint(""))
    }

    func testOriginsPutTheTargetFirst() throws {
        let destination = Self.b2()
        let target = try EdgeMove.origin(for: destination, credentials: Self.credentials)
        XCTAssertEqual(target.id, "s3-" + destination.id.uuidString.lowercased())
        var json = target.json
        json["id"] = nil
        XCTAssertEqual(NSDictionary(dictionary: json), NSDictionary(dictionary: [
            "kind": "s3", "endpoint": "https://s3.eu-central-003.backblazeb2.com", "bucket": "files", "region": "eu-central-003",
            "pathStyle": false, "accessKeyId": "AKID", "secretAccessKey": "SECRET",
        ]))
        // An empty region is "auto".
        var noRegion = Self.b2()
        noRegion.region = " "
        XCTAssertEqual(try EdgeMove.origin(for: noRegion, credentials: Self.credentials).region, "auto")
        // A destination the Worker can't read gives no origin.
        XCTAssertThrowsError(try EdgeMove.origin(for: Self.b2(endpoint: "http://x.example"), credentials: Self.credentials))

        // Nothing listed and the R2 binding: [target, r2].
        XCTAssertEqual(EdgeMove.moveOrigins(target: target, current: [], hasR2: true).map(\.id), [target.id, "r2"])
        XCTAssertEqual(EdgeMove.moveOrigins(target: target, current: [], hasR2: false).map(\.id), [target.id])
        XCTAssertEqual(EdgeMove.moveOrigins(target: target, current: [], hasR2: true).last?.json as? [String: String], ["id": "r2", "kind": "r2"])

        // What's listed, without secrets, the target not twice, at most four;
        // an entry of a kind this version doesn't know is left out.
        let answer = EdgeOrigins([
            "origins": [
                ["id": target.id, "kind": "s3", "endpoint": "https://old", "bucket": "files", "region": "auto", "pathStyle": false, "accessKeyId": "AKID", "hasSecret": true],
                ["id": "s3-old", "kind": "s3", "endpoint": "https://s3.old.example", "bucket": "b", "region": "auto", "pathStyle": true, "accessKeyId": "OLD", "hasSecret": true],
                ["id": "r2", "kind": "r2"], ["id": "x", "kind": "gcs"], ["id": "a", "kind": "r2"], ["id": "b", "kind": "r2"],
            ],
            "r2": true,
        ])
        XCTAssertEqual(answer.origins.count, 5)
        XCTAssertTrue(answer.r2)
        XCTAssertTrue(answer.origins[1].hasSecret)
        let origins = EdgeMove.moveOrigins(target: target, current: answer.origins, hasR2: answer.r2)
        XCTAssertEqual(origins.map(\.id), [target.id, "s3-old", "r2", "a"])
        XCTAssertEqual(origins[0].secretAccessKey, "SECRET")
        XCTAssertEqual(NSDictionary(dictionary: origins[1].json), NSDictionary(dictionary: [
            "id": "s3-old", "kind": "s3", "endpoint": "https://s3.old.example", "bucket": "b", "region": "auto", "pathStyle": true, "accessKeyId": "OLD",
        ]))
        XCTAssertNil(origins[1].json["hasSecret"])
    }

    func testOriginsRequests() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/_aktar/v1/admin/origins"):
                return .json(["origins": [], "r2": true])
            case ("PUT", "/_aktar/v1/admin/origins"):
                return .json(["origins": request.json?["origins"] ?? [], "r2": true])
            default:
                return .json(["error": "unexpected"], status: 400)
            }
        }
        let client = EdgeClient(base: "https://files.example.com", edgeKey: "edge_key", session: RESTStub.session())
        let current = try await client.origins()
        XCTAssertEqual(current, EdgeOrigins(origins: [], r2: true))
        let target = try EdgeMove.origin(for: Self.b2(), credentials: Self.credentials)
        try await client.putOrigins(EdgeMove.moveOrigins(target: target, current: current.origins, hasR2: current.r2))
        let put = try XCTUnwrap(RESTStub.shared.requests.last)
        XCTAssertEqual(put.header("Authorization"), "Bearer edge_key")
        let sent = try XCTUnwrap(put.json?["origins"] as? [[String: Any]])
        XCTAssertEqual(sent.map { $0["id"] as? String }, [target.id, "r2"])
        XCTAssertEqual(sent.first?["secretAccessKey"] as? String, "SECRET")
    }

    // MARK: - Edge on a non-R2 destination

    func testSetupOptionForNonR2Destinations() {
        XCTAssertEqual(EdgeMove.setupOption(Self.r2Source(edge: nil)), .r2)
        XCTAssertEqual(EdgeMove.setupOption(Self.b2(publicBaseURL: "https://cdn.example.com")), .s3)
        // The provider's own host, r2.dev, a folder after the host or none.
        let noZone = EdgeMove.SetupOption.unavailable("Aktar Edge needs this destination\u{2019}s public domain on Cloudflare.")
        XCTAssertEqual(EdgeMove.setupOption(Self.b2()), noZone)
        XCTAssertEqual(EdgeMove.setupOption(Self.b2(publicBaseURL: "https://pub-123.r2.dev")), noZone)
        XCTAssertEqual(EdgeMove.setupOption(Self.b2(publicBaseURL: "https://cdn.example.com/files")), noZone)
        XCTAssertEqual(EdgeMove.setupOption(Self.b2(publicBaseURL: "")), noZone)
        XCTAssertEqual(EdgeMove.setupOption(Self.b2(endpoint: "https://s3.example.com", publicBaseURL: "https://files.s3.example.com")), noZone)
        XCTAssertEqual(EdgeMove.setupOption(Self.b2(endpoint: "http://minio.local", publicBaseURL: "https://cdn.example.com")),
                       .unavailable("Edge reads only from an https endpoint without a folder after the domain."))
        let webdav = DestinationConfig(name: "DAV", preset: .webdav, endpoint: "https://dav.example.com", region: "", bucket: "",
                                       publicBaseURL: "https://dav.example.com", objectPathTemplate: "{filename}", forcePathStyle: false, isDefault: false)
        XCTAssertNil(EdgeMove.setupOption(webdav))

        // Without a zone for the host, the Options step stops there.
        XCTAssertEqual(EdgeMove.planProblem(EdgeInstaller.Plan(mode: .workersDev), isR2: false), "Aktar Edge needs this destination\u{2019}s public domain on Cloudflare.")
        XCTAssertNil(EdgeMove.planProblem(EdgeInstaller.Plan(mode: .workersDev), isR2: true))
        XCTAssertNil(EdgeMove.planProblem(EdgeInstaller.Plan(mode: .route, host: "cdn.example.com", zone: .init(id: "z", name: "example.com")), isR2: false))
    }

    func testNonR2InstallHasNoBucketBindingAndSendsItselfAsOrigin() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.url.host ?? "", request.path) {
            case ("GET", _, "/client/v4/accounts/acc/d1/database"):
                return .json(["success": true, "errors": [], "result": [["name": "aktar-edge-files", "uuid": "db-1"]]])
            case ("PUT", _, "/client/v4/accounts/acc/workers/scripts/aktar-edge-files"),
                 ("POST", _, "/client/v4/zones/zone-1/workers/routes"),
                 ("POST", _, "/client/v4/accounts/acc/challenges/widgets"):
                return .json(["success": true, "errors": [], "result": ["id": "route-1", "sitekey": "site", "secret": "secret"]])
            case ("GET", _, "/client/v4/zones/zone-1/workers/routes"):
                return .json(["success": true, "errors": [], "result": []])
            case ("GET", "cdn.example.com", "/_aktar/v1/info"):
                return .json(["app": "aktar-edge", "version": "1.0.0", "schema": 1, "features": []])
            case ("PUT", "cdn.example.com", "/_aktar/v1/admin/config"):
                return .json(["hasTurnstileSecret": true])
            case ("PUT", "cdn.example.com", "/_aktar/v1/admin/origins"):
                return .json(["origins": [], "r2": false])
            case ("GET", "cdn.example.com", "/_aktar/v1/admin/status"):
                return .json(["app": "aktar-edge", "version": "1.0.0", "config": [:]])
            default:
                return .json(["success": false, "errors": [["message": "unexpected \(request.method) \(request.url)"]]], status: 400)
            }
        }
        let installer = EdgeInstaller(api: CloudflareAPI(token: "cf", session: RESTStub.session()), session: RESTStub.session(),
                                      pollTimeout: .milliseconds(300), pollInterval: .milliseconds(20))
        let destination = Self.b2(publicBaseURL: "https://cdn.example.com")
        let origin = try EdgeMove.origin(for: destination, credentials: Self.credentials)
        let plan = EdgeInstaller.Plan(mode: .route, host: "cdn.example.com", zone: .init(id: "zone-1", name: "example.com"))
        let key = EdgeKeys.generate()
        _ = try await installer.install(account: "acc", bucket: "files", r2: false, plan: plan, existingKey: key, existing: nil,
                                        script: Data("export default {}".utf8), origins: [origin])

        let requests = RESTStub.shared.requests
        let upload = try XCTUnwrap(requests.first { $0.method == "PUT" && $0.path.hasSuffix("/scripts/aktar-edge-files") })
        let boundary = String(try XCTUnwrap(upload.header("Content-Type")).dropFirst("multipart/form-data; boundary=".count))
        let metadata = EdgeBundle.metadata(databaseId: "db-1", bucket: nil, edgeKey: key)
        XCTAssertFalse(metadata.contains("r2_bucket"))
        XCTAssertEqual(upload.body, EdgeBundle.uploadBody(boundary: boundary, metadata: metadata, script: Data("export default {}".utf8)))

        // After the check: PUT origins [self] with its keys, then status.
        let paths = requests.filter { $0.url.host == "cdn.example.com" }.map { "\($0.method) \($0.path)" }
        let originsIndex = try XCTUnwrap(paths.firstIndex(of: "PUT /_aktar/v1/admin/origins"))
        XCTAssertLessThan(try XCTUnwrap(paths.firstIndex(of: "GET /_aktar/v1/info")), originsIndex)
        XCTAssertLessThan(originsIndex, try XCTUnwrap(paths.lastIndex(of: "GET /_aktar/v1/admin/status")))
        let put = try XCTUnwrap(requests.first { $0.path == "/_aktar/v1/admin/origins" })
        let sent = try XCTUnwrap(put.json?["origins"] as? [[String: Any]])
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?["id"] as? String, origin.id)
        XCTAssertEqual(sent.first?["secretAccessKey"] as? String, "SECRET")
    }

    // MARK: - Copying

    func testPageKeysAndKeysThatStay() {
        let keys: Set<String> = ["a.png", "b.png", "c.png", "notes"]
        XCTAssertTrue(EdgeMove.isAktarPageKey("a.png.html", keys: keys))
        XCTAssertTrue(EdgeMove.isAktarPageKey("b.png.html.closed", keys: keys))
        XCTAssertTrue(EdgeMove.isAktarPageKey("c.png.gallery.html", keys: keys))
        XCTAssertTrue(EdgeMove.isAktarPageKey("x.gallery.html.closed", keys: keys))
        XCTAssertTrue(EdgeMove.isAktarPageKey("notes.html", keys: keys))
        XCTAssertFalse(EdgeMove.isAktarPageKey("page.html", keys: keys), "an HTML file of its own stays a file")
        XCTAssertFalse(EdgeMove.isAktarPageKey("a.png", keys: keys))
        XCTAssertFalse(EdgeMove.isAktarPageKey(".html", keys: keys))

        XCTAssertFalse(EdgeMove.copiesInMove(".aktar/sync/sync.json"))
        XCTAssertFalse(EdgeMove.copiesInMove(".aktar/sync"))
        XCTAssertFalse(EdgeMove.copiesInMove("2026/12/"))
        XCTAssertTrue(EdgeMove.copiesInMove(".aktar/thumbs/a.webp"))
        XCTAssertTrue(EdgeMove.copiesInMove("2026/12/a.png"))
    }

    private final class FakeStore: EdgeMoveStore, @unchecked Sendable {
        let pages: [[EdgeMove.Object]]
        var targetSizes: [String: Int64]
        var failing: Set<String>
        var onCopy: ((String) -> Void)?
        private let lock = NSLock()
        private(set) var copied: [(key: String, isPage: Bool)] = []
        private(set) var listCalls = 0

        init(pages: [[EdgeMove.Object]], targetSizes: [String: Int64] = [:], failing: Set<String> = []) {
            self.pages = pages
            self.targetSizes = targetSizes
            self.failing = failing
        }

        func list(token: String?) async throws -> (objects: [EdgeMove.Object], next: String?) {
            let index = Int(token ?? "0") ?? 0
            lock.withLock { listCalls += 1 }
            return (pages[index], index + 1 < pages.count ? String(index + 1) : nil)
        }

        func targetSize(_ key: String) async throws -> Int64? {
            lock.withLock { targetSizes[key] }
        }

        func copy(_ object: EdgeMove.Object, isPage: Bool) async throws {
            onCopy?(object.key)
            if failing.contains(object.key) { throw EdgeMove.OriginError(message: "nope") }
            lock.withLock {
                copied.append((object.key, isPage))
                targetSizes[object.key] = object.size
            }
        }
    }

    private static func object(_ key: String, _ size: Int64 = 10) -> EdgeMove.Object {
        EdgeMove.Object(key: key, size: size)
    }

    func testCopySkipsSameSizeSyncFilesAndFolderMarkersAndWritesPagesAsPages() async throws {
        let store = FakeStore(
            pages: [
                [Self.object("a.png"), Self.object("a.png.html", 5), Self.object(".aktar/sync/sync.json"), Self.object("2026/")],
                [Self.object("b.png", 20), Self.object("c.png.gallery.html"), Self.object("page.html")],
            ],
            targetSizes: ["b.png": 20, "a.png": 3]
        )
        var reports: [EdgeMove.Progress] = []
        let result = try await EdgeMove.copyObjects(store) { reports.append($0) }
        XCTAssertEqual(store.listCalls, 2)
        XCTAssertEqual(reports.first, EdgeMove.Progress(total: 2, copied: 0, failed: 0, listing: true))
        XCTAssertEqual(result.progress, EdgeMove.Progress(total: 5, copied: 5, failed: 0, listing: false))
        XCTAssertTrue(result.isComplete)
        XCTAssertFalse(result.cancelled)
        let copied = Dictionary(uniqueKeysWithValues: store.copied.map { ($0.key, $0.isPage) })
        // b.png is there with the same size; a.png with another size goes again.
        XCTAssertEqual(Set(copied.keys), ["a.png", "a.png.html", "c.png.gallery.html", "page.html"])
        XCTAssertEqual(copied["a.png.html"], true)
        XCTAssertEqual(copied["c.png.gallery.html"], true)
        XCTAssertEqual(copied["page.html"], false)
        XCTAssertEqual(copied["a.png"], false)

        // Again: everything is there, nothing is copied.
        let again = FakeStore(pages: store.pages, targetSizes: store.targetSizes)
        let second = try await EdgeMove.copyObjects(again) { _ in }
        XCTAssertTrue(second.isComplete)
        XCTAssertTrue(again.copied.isEmpty)
    }

    func testFailuresAreCountedAndTheCopyGoesOn() async throws {
        let store = FakeStore(pages: [(1...10).map { Self.object("f\($0)") }], failing: ["f2", "f7"])
        let result = try await EdgeMove.copyObjects(store) { _ in }
        XCTAssertEqual(result.progress, EdgeMove.Progress(total: 10, copied: 8, failed: 2, listing: false))
        XCTAssertFalse(result.isComplete)
        XCTAssertFalse(result.cancelled)
        XCTAssertEqual(Set(result.failures.map(\.key)), ["f2", "f7"])
        XCTAssertEqual(result.failures.first?.message, "nope")
        XCTAssertEqual(EdgeMove.copiedText(result.progress), "Copied 8 of 10 files, 2 failed.")
        XCTAssertEqual(EdgeMove.copiedText(EdgeMove.Progress(total: 3310, copied: 1204, failed: 0, listing: false)), "Copied \(1204.formatted()) of \(3310.formatted()) files")
        XCTAssertEqual(EdgeMove.listingText(1200), "Listing files\u{2026} \(1200.formatted()) so far")
    }

    func testCancelStopsAfterTheCopiesUnderWay() async throws {
        let store = FakeStore(pages: [(1...50).map { Self.object("f\($0)") }])
        let task = Task { @MainActor in try await EdgeMove.copyObjects(store) { _ in } }
        store.onCopy = { key in if key == "f3" { task.cancel() } }
        let result = try await task.value
        XCTAssertTrue(result.cancelled)
        XCTAssertFalse(result.isComplete)
        XCTAssertLessThan(store.copied.count, 50)
        XCTAssertEqual(result.progress.failed, 0)
    }

    // MARK: - Finishing

    private final class FakeFinishing: EdgeMoveFinishing {
        var steps: [String] = []
        var saved: [DestinationConfig] = []
        var state: EdgeMoveState?
        var keyFails = false

        func save(_ destination: DestinationConfig) {
            steps.append("save \(destination.name)")
            saved.append(destination)
        }

        func moveEdgeKey(from: UUID, to: UUID) throws {
            if keyFails { throw EdgeError.refusedKey }
            steps.append("key")
        }

        func repointRecords(from: UUID, to target: DestinationConfig) {
            steps.append("records \(target.name)")
        }

        func saveState(_ state: EdgeMoveState) {
            steps.append("state \(state.phase.rawValue)")
            self.state = state
        }
    }

    /// The result's names come from the saved state, not the sheet's
    /// picker, with the Worker's host: the source's while copying, the
    /// target's after (also once the source lost its address).
    func testResultNamesFromTheSavedState() throws {
        let source = Self.r2Source()
        let target = Self.b2()
        var state = EdgeMoveState(source: source.id, target: target.id)
        XCTAssertEqual(EdgeMoveNames(state: state, destinations: [source, target]),
                       EdgeMoveNames(source: "R2", target: "B2", host: "files.example.com", sourceId: source.id.uuidString))
        let moved = try EdgeMove.finishedMove(source: source, target: target)
        state.phase = .finished
        let names = try XCTUnwrap(EdgeMoveNames(state: state, destinations: [moved.source, moved.target]))
        XCTAssertEqual(names, EdgeMoveNames(source: "R2", target: "B2", host: "files.example.com", sourceId: source.id.uuidString))
        // The result's note shows while the old destination has no address.
        XCTAssertTrue(names.showsNoPublicAddress([moved.source, moved.target]))
        var readdressed = moved.source
        readdressed.publicBaseURL = "https://old.example.com"
        XCTAssertFalse(names.showsNoPublicAddress([readdressed, moved.target]))
        XCTAssertFalse(names.showsNoPublicAddress([moved.target]), "the source is gone")
        XCTAssertNil(EdgeMoveNames(state: state, destinations: [moved.source]), "the target is gone")
    }

    /// The old destination's note shows until it has an address again.
    func testNoPublicAddressNoteUntilTheSourceHasOneAgain() throws {
        let source = Self.r2Source()
        let target = Self.b2()
        var state = EdgeMoveState(source: source.id, target: target.id)
        state.phase = .finished
        var moved = try EdgeMove.finishedMove(source: source, target: target).source
        XCTAssertTrue(EdgeMove.showsNoPublicAddress(moved, state: state))
        XCTAssertFalse(EdgeMove.showsNoPublicAddress(target, state: state), "only the source")
        moved.publicBaseURL = "https://old.example.com"
        XCTAssertFalse(EdgeMove.showsNoPublicAddress(moved, state: state))
    }

    func testFinishInTheSpecsOrder() throws {
        var edge = Self.edge
        edge.linkDays = 30
        let source = Self.r2Source(edge: edge)
        var target = Self.b2()
        target.temporaryLink = .hour
        let state = EdgeMoveState(source: source.id, target: target.id)
        let deps = FakeFinishing()
        let finished = try EdgeMove.finish(source: source, target: target, state: state, deps: deps)
        XCTAssertEqual(deps.steps, ["save B2", "key", "save R2", "records B2", "state finished"])
        XCTAssertEqual(finished.phase, .finished)
        XCTAssertEqual(finished.startedAt, state.startedAt)
        let newTarget = deps.saved[0], newSource = deps.saved[1]
        XCTAssertEqual(newTarget.publicBaseURL, "https://files.example.com")
        XCTAssertEqual(newTarget.edge, edge)
        XCTAssertEqual(newTarget.temporaryLink, .week, "with Edge's 30 days, the fallback is 7 days")
        XCTAssertEqual(newTarget.bucket, "files")
        XCTAssertNil(newSource.edge)
        // The host serves the target now: the source keeps no public
        // address (an upload to it stops until it gets one) and its other
        // settings as they were.
        XCTAssertEqual(newSource.publicBaseURL, "")
        XCTAssertNil(newSource.temporaryLink)
        XCTAssertNil(PublicURLResolver.resolve(baseURL: newSource.publicBaseURL, objectKey: "a.png"), "uploads stop with invalidPublicBaseURL")
        XCTAssertEqual(EdgeMove.noPublicAddressText(source: "R2", host: "files.example.com", target: "B2"),
                       "R2 no longer has a public address: files.example.com serves B2 now.")
        var hourly = Self.r2Source()
        hourly.temporaryLink = .hour
        XCTAssertEqual(try EdgeMove.finishedMove(source: hourly, target: target).source.temporaryLink, .hour, "its own setting stays")

        // Without linkDays the target's own link setting stays.
        let plain = FakeFinishing()
        _ = try EdgeMove.finish(source: Self.r2Source(), target: target, state: state, deps: plain)
        XCTAssertEqual(plain.saved[0].temporaryLink, .hour)

        // A key that can't be moved stops before the source loses its Edge.
        let failing = FakeFinishing()
        failing.keyFails = true
        XCTAssertThrowsError(try EdgeMove.finish(source: source, target: target, state: state, deps: failing))
        XCTAssertEqual(failing.steps, ["save B2"])
        XCTAssertNil(failing.state)

        // A source without Edge can't be finished.
        XCTAssertThrowsError(try EdgeMove.finish(source: Self.r2Source(edge: nil), target: target, state: state, deps: FakeFinishing()))
    }

    func testR2BindingStaysUntilTheOldBucketIsLeft() {
        let source = Self.r2Source(edge: nil)
        let target = Self.b2(edge: Self.edge)
        let state = EdgeMoveState(sourceId: source.id.uuidString, targetId: target.id.uuidString, phase: .finished, startedAt: 1)
        XCTAssertEqual(EdgeMove.r2BindingBucket(for: target, state: state, destinations: [source, target]), "aktar")
        XCTAssertNil(EdgeMove.r2BindingBucket(for: target, state: nil, destinations: [source, target]))
        XCTAssertEqual(EdgeMove.r2BindingBucket(for: Self.r2Source(), state: nil, destinations: []), "aktar")
    }

    // MARK: - State

    func testStateFileIsReadLeniently() throws {
        let state = EdgeMoveState(sourceId: "A", targetId: "B", phase: .copying, startedAt: 1_800_000_000)
        XCTAssertEqual(EdgeMoveState.decode(state.encoded()), state)
        XCTAssertEqual(String(decoding: state.encoded(), as: UTF8.self), #"{"phase":"copying","sourceId":"A","startedAt":1800000000,"targetId":"B"}"#)
        // Unknown keys are ignored, a missing or odd startedAt is 0.
        XCTAssertEqual(EdgeMoveState.decode(Data(#"{"sourceId":"A","targetId":"B","phase":"finished","extra":{"x":1}}"#.utf8)),
                       EdgeMoveState(sourceId: "A", targetId: "B", phase: .finished, startedAt: 0))
        XCTAssertEqual(EdgeMoveState.decode(Data(#"{"sourceId":"A","targetId":"B","phase":"copying","startedAt":"soon"}"#.utf8))?.startedAt, 0)
        // Anything unusable is no move.
        for bad in [#"{"sourceId":"A","targetId":"B","phase":"paused"}"#, #"{"sourceId":"","targetId":"B","phase":"copying"}"#, #"[]"#, "not json", ""] {
            XCTAssertNil(EdgeMoveState.decode(Data(bad.utf8)), bad)
        }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("edge-move-\(UUID().uuidString)/edge-move.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let file = EdgeMoveStateFile(url: url)
        XCTAssertNil(file.load())
        file.save(state)
        XCTAssertEqual(file.load(), state)
        file.clear()
        XCTAssertNil(file.load())
    }

    func testLiveStateNeedsBothDestinationsAndTheEdgeHolder() {
        let source = Self.r2Source()
        let target = Self.b2()
        let copying = EdgeMoveState(source: source.id, target: target.id)
        XCTAssertEqual(EdgeMoveState.live(copying, destinations: [source, target]), copying)
        XCTAssertNil(EdgeMoveState.live(copying, destinations: [source]))
        XCTAssertNil(EdgeMoveState.live(copying, destinations: [Self.r2Source(edge: nil), target]), "Edge was removed from the source")
        var finished = copying
        finished.phase = .finished
        XCTAssertNil(EdgeMoveState.live(finished, destinations: [Self.r2Source(edge: nil), target]))
        var newTarget = target
        newTarget.edge = Self.edge
        XCTAssertEqual(EdgeMoveState.live(finished, destinations: [Self.r2Source(edge: nil), newTarget]), finished)
        XCTAssertTrue(copying.involves(source.id))
        XCTAssertTrue(copying.involves(target.id))
        XCTAssertFalse(copying.involves(UUID()))
    }

    // MARK: - One destination per Worker

    func testOneDestinationPerWorker() {
        let holder = Self.r2Source()
        // Same bucket name at another service: same Worker name, taken.
        let sameName = Self.b2("Other", bucket: "Aktar")
        XCTAssertEqual(EdgeMove.workerOwner(for: sameName, among: [holder, sameName])?.id, holder.id)
        XCTAssertEqual(EdgeMove.workerTakenMessage(holder), "This bucket\u{2019}s Worker already serves R2. Remove Edge there first.")
        // Setting up again on the destination that has it stays allowed.
        XCTAssertNil(EdgeMove.workerOwner(for: holder, among: [holder, sameName]))
        // Another bucket, or the same name without Edge anywhere, is free.
        XCTAssertNil(EdgeMove.workerOwner(for: Self.b2(bucket: "files"), among: [holder]))
        XCTAssertNil(EdgeMove.workerOwner(for: sameName, among: [Self.r2Source(edge: nil), sameName]))
    }
}
