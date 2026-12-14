import CryptoKit
import XCTest

/// Aktar Edge (docs/aktar-edge.md, E0) against the edge repository's
/// vectors (docs/edge/edge-vectors.json), and its settings in
/// destinations.json and transfers.
final class EdgeTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "edge-vectors", withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func hex(_ data: some Sequence<UInt8>) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Vectors

    func testBundledWorkerMatchesVectors() throws {
        let worker = try XCTUnwrap(try vectors()["worker"] as? [String: Any])
        let script = try XCTUnwrap(EdgeBundle.script(), "aktar-edge.mjs isn't bundled")
        XCTAssertEqual(Self.hex(SHA256.hash(data: script)), worker["sha256"] as? String)
        XCTAssertEqual(script.count, worker["bytes"] as? Int)
        XCTAssertEqual(EdgeBundle.version, worker["version"] as? String)
        XCTAssertEqual(EdgeBundle.compatibilityDate, worker["compatibilityDate"] as? String)
    }

    func testNames() throws {
        let names = try XCTUnwrap(try vectors()["names"] as? [[String: String]])
        XCTAssertFalse(names.isEmpty)
        for entry in names {
            let bucket = try XCTUnwrap(entry["bucket"])
            XCTAssertEqual(EdgeNames.worker(bucket: bucket), entry["worker"], bucket)
            XCTAssertEqual(EdgeNames.worker(bucket: bucket), entry["database"], bucket)
        }
        XCTAssertLessThanOrEqual(EdgeNames.worker(bucket: String(repeating: "a.", count: 80)).count, 63)
        XCTAssertFalse(EdgeNames.worker(bucket: "--Files__").hasSuffix("-"))
    }

    func testUploadBody() throws {
        let upload = try XCTUnwrap(try vectors()["upload"] as? [String: Any])
        let metadata = try XCTUnwrap(upload["metadata"] as? [String: Any])
        let bindings = try XCTUnwrap(metadata["bindings"] as? [[String: String]])
        let databaseId = try XCTUnwrap(bindings.first { $0["type"] == "d1" }?["id"])
        let bucket = try XCTUnwrap(bindings.first { $0["type"] == "r2_bucket" }?["bucket_name"])
        let edgeKey = try XCTUnwrap(bindings.first { $0["type"] == "secret_text" }?["text"])
        let json = EdgeBundle.metadata(databaseId: databaseId, bucket: bucket, edgeKey: edgeKey, compatibilityDate: metadata["compatibility_date"] as? String ?? "")
        // The same object as the vectors', keys in the same order.
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
        XCTAssertEqual(parsed, metadata as NSDictionary)

        let script = try XCTUnwrap((upload["script"] as? String).map { Data($0.utf8) })
        let body = EdgeBundle.uploadBody(boundary: try XCTUnwrap(upload["boundary"] as? String), metadata: json, script: script)
        XCTAssertEqual(Self.hex(SHA256.hash(data: body)), upload["bodySha256"] as? String)

        // Without an R2 binding (O4) the r2_bucket entry is left out.
        XCTAssertFalse(EdgeBundle.metadata(databaseId: "d", bucket: nil, edgeKey: "k").contains("r2_bucket"))
    }

    func testBoundaryAndKeys() {
        let boundary = EdgeBundle.newBoundary()
        XCTAssertTrue(boundary.hasPrefix("aktar-edge-"))
        XCTAssertEqual(boundary.count, "aktar-edge-".count + 24)
        XCTAssertNotEqual(boundary, EdgeBundle.newBoundary())

        let key = EdgeKeys.generate()
        XCTAssertEqual(key.count, 48)
        XCTAssertTrue(key.hasPrefix("edge_"))
        XCTAssertFalse(key.contains("="))
        XCTAssertTrue(EdgeKeys.looksValid(key))
        XCTAssertNotEqual(key, EdgeKeys.generate())
        XCTAssertFalse(EdgeKeys.looksValid("not-a-key"))
        XCTAssertFalse(EdgeKeys.looksValid("edge_has spaces and more than twenty"))
    }

    func testSignedLinks() throws {
        let all = try vectors()
        let edgeKey = try XCTUnwrap(all["edgeKey"] as? String)
        XCTAssertEqual(Self.hex(EdgeKeys.linkKey(edgeKey: edgeKey)), all["linkKeyHex"] as? String)
        let links = try XCTUnwrap(all["links"] as? [[String: Any]])
        XCTAssertEqual(links.count, 3)
        for link in links {
            let key = try XCTUnwrap(link["key"] as? String)
            let expires = try XCTUnwrap(link["expires"] as? Int)
            let signed = EdgeKeys.sign(key: key, expires: expires, edgeKey: edgeKey)
            XCTAssertEqual(signed.json, link["json"] as? String, key)
            XCTAssertEqual(signed.payload, link["payload"] as? String, key)
            XCTAssertEqual(signed.sig, link["sig"] as? String, key)
            XCTAssertEqual(signed.token, link["token"] as? String, key)
            XCTAssertEqual(EdgeKeys.longLink(base: "https://files.example.com/", key: key, expires: expires, edgeKey: edgeKey), link["url"] as? String, key)
        }
    }

    func testJSONStringMatchesJavaScript() {
        XCTAssertEqual(EdgeJSON.string("a/b \"c\" \\ \n\t\u{01}ğ"), #""a/b \"c\" \\ \n\t\u0001ğ""#)
        XCTAssertEqual(EdgeJSON.encodeURIComponent("a b/ç(1)!.txt"), "a%20b%2F%C3%A7(1)!.txt")
    }

    func testVersions() {
        XCTAssertEqual(EdgeVersion.compare("1.0.0", "1.0.0"), 0)
        XCTAssertLessThan(EdgeVersion.compare("1.0.0", "1.1.0"), 0)
        XCTAssertGreaterThan(EdgeVersion.compare("1.10.0", "1.9.3"), 0)
        XCTAssertEqual(EdgeVersion.compare("2", "2.0.0"), 0)
        XCTAssertEqual(EdgeVersion.state(deployed: "0.9.0", bundled: "1.0.0"), .updateAvailable("1.0.0"))
        XCTAssertEqual(EdgeVersion.state(deployed: "1.0.0", bundled: "1.0.0"), .upToDate)
        XCTAssertEqual(EdgeVersion.state(deployed: "1.2.0", bundled: "1.0.0"), .newerThanApp)
    }

    func testTokenTemplate() throws {
        let components = try XCTUnwrap(URLComponents(url: EdgeInstaller.tokenURL, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["name"], "Aktar Edge")
        XCTAssertEqual(items["accountId"], "*")
        XCTAssertEqual(items["zoneId"], "all")
        let permissions = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(items["permissionGroupKeys"]).utf8)) as? [[String: String]])
        XCTAssertEqual(permissions.map { $0["key"] ?? "" }, ["workers_scripts", "workers_routes", "d1", "workers_r2", "zone", "turnstile"])
        XCTAssertEqual(permissions.first { $0["key"] == "zone" }?["type"], "read")
    }

    func testRoutableHost() {
        XCTAssertEqual(EdgeInstaller.routableHost(publicBaseURL: "https://Files.Example.com"), "files.example.com")
        XCTAssertEqual(EdgeInstaller.routableHost(publicBaseURL: "https://files.example.com/"), "files.example.com")
        XCTAssertNil(EdgeInstaller.routableHost(publicBaseURL: "https://files.example.com/sub"))
        XCTAssertNil(EdgeInstaller.routableHost(publicBaseURL: "https://pub-123.r2.dev"))
        XCTAssertNil(EdgeInstaller.routableHost(publicBaseURL: "http://files.example.com"))
    }

    // MARK: - Settings

    private static let edgeJSON = """
    {"url":"https://files.example.com/","mode":"route","accountId":"acc","worker":"aktar-edge-aktar","databaseId":"db-1",\
    "zoneId":"zone-1","routeId":"route-1","turnstileSiteKey":"0x4AAA","version":"1.0.0",\
    "notify":{"firstView":false,"limit":true,"somethingNew":1},"comments":true,"linkDays":30,"future":{"a":1}}
    """

    private static func destinationJSON(preset: String = "cloudflareR2", edge: String?) -> String {
        let edgePart = edge.map { #","edge":\#($0)"# } ?? ""
        return """
        {"id":"6F1B2C3D-0000-4000-8000-0000000000E1","name":"R2","preset":"\(preset)","endpoint":"https://acc.r2.cloudflarestorage.com",\
        "region":"auto","bucket":"aktar","publicBaseURL":"https://files.example.com","objectPathTemplate":"{short}.{ext}",\
        "forcePathStyle":false,"isDefault":true\(edgePart)}
        """
    }

    func testDestinationsFileRoundTripsEdge() throws {
        let file = #"{"destinations":[\#(Self.destinationJSON(edge: Self.edgeJSON))]}"#
        let contents = try XCTUnwrap(DestinationsFile.decode(Data(file.utf8)))
        let edge = try XCTUnwrap(contents.destinations.first?.edge)
        XCTAssertEqual(edge.url, "https://files.example.com")
        XCTAssertEqual(edge.mode, .route)
        XCTAssertEqual(edge.zoneId, "zone-1")
        XCTAssertEqual(edge.routeId, "route-1")
        XCTAssertEqual(edge.turnstileSiteKey, "0x4AAA")
        XCTAssertEqual(edge.notify, EdgeSettings.Notify(firstView: false, limit: true, comments: true))
        XCTAssertEqual(edge.comments, true)
        XCTAssertEqual(edge.linkDays, 30)

        let saved = try XCTUnwrap(DestinationsFile.encode(contents))
        let again = try XCTUnwrap(DestinationsFile.decode(saved))
        XCTAssertEqual(again.destinations.first?.edge, edge)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let entry = try XCTUnwrap((root["destinations"] as? [[String: Any]])?.first)
        let object = try XCTUnwrap(entry["edge"] as? [String: Any])
        XCTAssertEqual(object["mode"] as? String, "route")
        XCTAssertEqual(object["databaseId"] as? String, "db-1")
        // Never the key.
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("edge_"))
    }

    func testOlderAndBrokenEdgeStillDecode() throws {
        // Without the object: as before.
        let older = try XCTUnwrap(DestinationsFile.decode(Data(#"{"destinations":[\#(Self.destinationJSON(edge: nil))]}"#.utf8)))
        XCTAssertEqual(older.destinations.count, 1)
        XCTAssertNil(older.destinations[0].edge)

        // One this version can't use is none; the destination stays.
        for broken in [#"{"url":"https://x.example.com","mode":"somethingNew","accountId":"a","worker":"w","databaseId":"d"}"#,
                       #"{"url":"http://x.example.com","mode":"route","accountId":"a","worker":"w","databaseId":"d"}"#,
                       #"{"mode":"route"}"#, #""text""#] {
            let contents = try XCTUnwrap(DestinationsFile.decode(Data(#"{"destinations":[\#(Self.destinationJSON(edge: broken))]}"#.utf8)))
            XCTAssertEqual(contents.destinations.count, 1, broken)
            XCTAssertNil(contents.destinations[0].edge, broken)
        }

        // A bad optional field drops only that field.
        let partial = #"{"url":"https://w.x.workers.dev","mode":"workersDev","accountId":"a","worker":"w","databaseId":"d","linkDays":12,"notify":"yes","comments":"no"}"#
        let contents = try XCTUnwrap(DestinationsFile.decode(Data(#"{"destinations":[\#(Self.destinationJSON(edge: partial))]}"#.utf8)))
        let edge = try XCTUnwrap(contents.destinations.first?.edge)
        XCTAssertEqual(edge.mode, .workersDev)
        XCTAssertNil(edge.linkDays)
        XCTAssertNil(edge.notify)
        XCTAssertNil(edge.comments)
        XCTAssertEqual(edge.effectiveNotify, EdgeSettings.Notify())

        // Not on storage that isn't S3.
        let webdav = try XCTUnwrap(DestinationsFile.decode(Data(#"{"destinations":[\#(Self.destinationJSON(preset: "webdav", edge: Self.edgeJSON))]}"#.utf8)))
        XCTAssertNil(webdav.destinations.first?.edge)
    }

    // MARK: - Transfer

    private static func r2(edge: EdgeSettings?) -> DestinationConfig {
        DestinationConfig(
            name: "R2", preset: .cloudflareR2, accountID: "acc", endpoint: "https://acc.r2.cloudflarestorage.com", region: "auto",
            bucket: "aktar", publicBaseURL: "https://files.example.com", objectPathTemplate: "{short}.{ext}", forcePathStyle: false,
            isDefault: false, edge: edge
        )
    }

    private static let sampleEdge = EdgeSettings(
        url: "https://files.example.com", mode: .route, accountId: "acc", worker: "aktar-edge-aktar", databaseId: "db-1",
        zoneId: "z", routeId: "r", version: "1.0.0", notify: EdgeSettings.Notify(firstView: true, limit: false, comments: true)
    )

    func testTransferCarriesEdgeAndKey() throws {
        let key = EdgeKeys.generate()
        let payload = DestinationTransfer.Payload(
            destination: Self.r2(edge: Self.sampleEdge),
            credentials: StorageCredentials(accessKeyId: "id", secretAccessKey: "secret", sessionToken: nil),
            customTemplate: nil,
            edgeKey: key
        )
        let data = try DestinationTransfer.encodePayload(payload)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["v"] as? Int, 1, "S3 stays version 1 for older apps")
        XCTAssertEqual((root["credentials"] as? [String: Any])?["edgeKey"] as? String, key)
        XCTAssertEqual(((root["destination"] as? [String: Any])?["edge"] as? [String: Any])?["worker"] as? String, "aktar-edge-aktar")

        let decoded = try DestinationTransfer.decodePayload(data)
        XCTAssertEqual(decoded.destination.edge, Self.sampleEdge)
        XCTAssertEqual(decoded.edgeKey, key)

        // Through a sealed link too.
        let code = DestinationTransfer.generateCode()
        let opened = try DestinationTransfer.open(try DestinationTransfer.seal(payload, code: code), code: code)
        XCTAssertEqual(opened.edgeKey, key)
        XCTAssertEqual(opened.destination.edge?.url, "https://files.example.com")
    }

    func testTransferWithoutKeyLeavesEdgeOut() throws {
        // Not sent without its key.
        let payload = DestinationTransfer.Payload(
            destination: Self.r2(edge: Self.sampleEdge),
            credentials: StorageCredentials(accessKeyId: "id", secretAccessKey: "secret", sessionToken: nil),
            customTemplate: nil
        )
        let data = try DestinationTransfer.encodePayload(payload)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil((root["destination"] as? [String: Any])?["edge"])
        XCTAssertNil((root["credentials"] as? [String: Any])?["edgeKey"])

        // And not taken without it, or with an object this app can't read.
        var object = root
        var destination = try XCTUnwrap(root["destination"] as? [String: Any])
        destination["edge"] = ["url": "https://files.example.com", "mode": "route", "accountId": "a", "worker": "w", "databaseId": "d"]
        object["destination"] = destination
        let withoutKey = try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(withoutKey.destination.edge)
        XCTAssertNil(withoutKey.edgeKey)

        var credentials = try XCTUnwrap(root["credentials"] as? [String: Any])
        credentials["edgeKey"] = EdgeKeys.generate()
        object["credentials"] = credentials
        destination["edge"] = ["mode": "somethingNew"]
        object["destination"] = destination
        let unreadable = try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(unreadable.destination.edge)
        XCTAssertNil(unreadable.edgeKey)
        XCTAssertEqual(unreadable.destination.bucket, "aktar")
    }

    // MARK: - Installer

    private let account = "acc"

    private func installer() -> EdgeInstaller {
        EdgeInstaller(
            api: CloudflareAPI(token: "cf-token", session: RESTStub.session()),
            session: RESTStub.session(),
            pollTimeout: .milliseconds(300),
            pollInterval: .milliseconds(20)
        )
    }

    private static func ok(_ result: Any) -> RESTStub.Answer {
        .json(["success": true, "errors": [], "result": result])
    }

    private static func failed(_ message: String, status: Int) -> RESTStub.Answer {
        .json(["success": false, "errors": [["code": 1, "message": message]], "result": NSNull()], status: status)
    }

    private static let info = RESTStub.Answer.json(["app": "aktar-edge", "version": "1.0.0", "schema": 1, "features": ["stats"]])

    func testInstallInRouteMode() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.url.host ?? "", request.path) {
            case ("GET", "api.cloudflare.com", "/client/v4/zones"):
                return Self.ok([["id": "zone-1", "name": "example.com"], ["id": "zone-2", "name": "other.org"]])
            case ("GET", _, "/client/v4/accounts/acc/d1/database"):
                return Self.ok([["name": "aktar-edge-aktar", "uuid": "db-existing"]])
            case ("PUT", _, "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar"):
                return Self.ok(["id": "aktar-edge-aktar"])
            case ("GET", _, "/client/v4/zones/zone-1/workers/routes"):
                return Self.ok([["id": "r-other", "pattern": "other.example.com/*", "script": "something"]])
            case ("POST", _, "/client/v4/zones/zone-1/workers/routes"):
                return Self.ok(["id": "route-new"])
            case ("POST", _, "/client/v4/accounts/acc/challenges/widgets"):
                return Self.ok(["sitekey": "0x4AAAAAAA-site", "secret": "turnstile-secret"])
            case ("GET", "files.example.com", "/_aktar/v1/info"):
                return Self.info
            case ("PUT", "files.example.com", "/_aktar/v1/admin/config"):
                return .json(["notifyUrl": NSNull(), "notifyFormat": "json", "notifyKinds": [], "turnstileSiteKey": "0x4AAAAAAA-site", "hasTurnstileSecret": true])
            case ("GET", "files.example.com", "/_aktar/v1/admin/status"):
                return .json(["app": "aktar-edge", "version": "1.0.0", "config": [:]])
            default:
                return Self.failed("unexpected \(request.method) \(request.url)", status: 400)
            }
        }
        let installer = installer()
        let plan = try await installer.plan(publicBaseURL: "https://files.example.com", account: account)
        XCTAssertEqual(plan.mode, .route)
        XCTAssertEqual(plan.zone?.id, "zone-1")

        let existingKey = EdgeKeys.generate()
        let result = try await installer.install(account: account, bucket: "aktar", r2: true, plan: plan, existingKey: existingKey, existing: nil, script: Data("export default {}".utf8))
        XCTAssertEqual(result.edgeKey, existingKey, "a key this destination has is kept")
        XCTAssertEqual(result.edge.url, "https://files.example.com")
        XCTAssertEqual(result.edge.mode, .route)
        XCTAssertEqual(result.edge.databaseId, "db-existing", "a database of the same name is reused")
        XCTAssertEqual(result.edge.zoneId, "zone-1")
        XCTAssertEqual(result.edge.routeId, "route-new")
        XCTAssertEqual(result.edge.turnstileSiteKey, "0x4AAAAAAA-site")
        XCTAssertEqual(result.edge.version, "1.0.0")
        XCTAssertFalse(result.turnstileSkipped)

        let requests = RESTStub.shared.requests
        XCTAssertTrue(requests.filter { $0.url.host == "api.cloudflare.com" }.allSatisfy { $0.header("Authorization") == "Bearer cf-token" })
        XCTAssertFalse(requests.contains { $0.method == "POST" && $0.path.hasSuffix("/d1/database") })

        let upload = try XCTUnwrap(requests.first { $0.method == "PUT" && $0.path.hasSuffix("/scripts/aktar-edge-aktar") })
        let contentType = try XCTUnwrap(upload.header("Content-Type"))
        XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary=aktar-edge-"))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        let expected = EdgeBundle.uploadBody(boundary: boundary, metadata: EdgeBundle.metadata(databaseId: "db-existing", bucket: "aktar", edgeKey: existingKey), script: Data("export default {}".utf8))
        XCTAssertEqual(upload.body, expected)

        let route = try XCTUnwrap(requests.first { $0.method == "POST" && $0.path.hasSuffix("/workers/routes") })
        XCTAssertEqual(route.json?["pattern"] as? String, "files.example.com/*")
        XCTAssertEqual(route.json?["script"] as? String, "aktar-edge-aktar")

        let widget = try XCTUnwrap(requests.first { $0.path.hasSuffix("/challenges/widgets") })
        XCTAssertEqual(widget.json?["name"] as? String, "Aktar Edge aktar")
        XCTAssertEqual(widget.json?["domains"] as? [String], ["files.example.com"])
        XCTAssertEqual(widget.json?["mode"] as? String, "managed")

        let config = try XCTUnwrap(requests.first { $0.path == "/_aktar/v1/admin/config" })
        XCTAssertEqual(config.header("Authorization"), "Bearer \(existingKey)")
        XCTAssertEqual(config.json?["turnstileSiteKey"] as? String, "0x4AAAAAAA-site")
        XCTAssertEqual(config.json?["turnstileSecret"] as? String, "turnstile-secret")
        XCTAssertNil(requests.first { $0.path == "/_aktar/v1/info" }?.header("Authorization"), "info is public")
    }

    func testInstallOnWorkersDevMakesDatabaseAndSkipsTurnstile() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/client/v4/accounts/acc/d1/database"): return Self.ok([])
            case ("POST", "/client/v4/accounts/acc/d1/database"): return Self.ok(["uuid": "db-new", "name": "aktar-edge-aktar"])
            case ("PUT", "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar"): return Self.ok([:])
            case ("GET", "/client/v4/accounts/acc/workers/subdomain"): return Self.ok(["subdomain": "me"])
            case ("POST", "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar/subdomain"): return Self.ok([:])
            case ("POST", "/client/v4/accounts/acc/challenges/widgets"): return Self.failed("Authentication error", status: 403)
            case ("GET", "/_aktar/v1/info"): return Self.info
            case ("GET", "/_aktar/v1/admin/status"): return .json(["app": "aktar-edge", "version": "1.0.0", "config": [:]])
            default: return Self.failed("unexpected \(request.method) \(request.url)", status: 400)
            }
        }
        let installer = installer()
        let plan = try await installer.plan(publicBaseURL: "https://pub-123.r2.dev", account: account)
        XCTAssertEqual(plan.mode, .workersDev)
        let result = try await installer.install(account: account, bucket: "aktar", r2: true, plan: plan, existingKey: nil, existing: nil, script: Data("x".utf8))
        XCTAssertEqual(result.edge.url, "https://aktar-edge-aktar.me.workers.dev")
        XCTAssertEqual(result.edge.mode, .workersDev)
        XCTAssertEqual(result.edge.databaseId, "db-new")
        XCTAssertNil(result.edge.turnstileSiteKey)
        XCTAssertTrue(result.turnstileSkipped)
        XCTAssertTrue(EdgeKeys.looksValid(result.edgeKey))
        let requests = RESTStub.shared.requests
        XCTAssertEqual(requests.first { $0.method == "POST" && $0.path.hasSuffix("/d1/database") }?.json?["name"] as? String, "aktar-edge-aktar")
        let subdomain = try XCTUnwrap(requests.first { $0.method == "POST" && $0.path.hasSuffix("/subdomain") })
        XCTAssertEqual(subdomain.json?["enabled"] as? Bool, true)
        XCTAssertEqual(subdomain.json?["previews_enabled"] as? Bool, false)
        XCTAssertFalse(requests.contains { $0.path == "/_aktar/v1/admin/config" }, "no Turnstile keys to send")
        XCTAssertEqual(requests.first { $0.path == "/_aktar/v1/admin/status" }?.header("Authorization"), "Bearer \(result.edgeKey)")
    }

    func testInstallStopsOnAnotherWorkersRoute() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/client/v4/accounts/acc/d1/database"): return Self.ok([["name": "aktar-edge-aktar", "uuid": "db"]])
            case ("PUT", "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar"): return Self.ok([:])
            case ("GET", "/client/v4/zones/zone-1/workers/routes"): return Self.ok([["id": "r", "pattern": "files.example.com/*", "script": "someone-else"]])
            default: return Self.failed("unexpected", status: 400)
            }
        }
        let plan = EdgeInstaller.Plan(mode: .route, host: "files.example.com", zone: CloudflareSetup.Zone(id: "zone-1", name: "example.com"))
        do {
            _ = try await installer().install(account: account, bucket: "aktar", r2: true, plan: plan, existingKey: nil, existing: nil, script: Data())
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeInstaller.InstallError, .routeTaken("files.example.com"))
            XCTAssertEqual((error as? LocalizedError)?.errorDescription?.contains("files.example.com"), true)
        }
        XCTAssertFalse(RESTStub.shared.requests.contains { $0.method == "POST" })
    }

    func testInstallReusesItsOwnRouteAndNeedsWorkersDev() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/client/v4/zones/zone-1/workers/routes"): return Self.ok([["id": "r-mine", "pattern": "files.example.com/*", "script": "aktar-edge-aktar"]])
            case ("GET", "/client/v4/accounts/acc/workers/subdomain"): return Self.failed("workers.dev subdomain not found", status: 404)
            default: return Self.failed("unexpected", status: 400)
            }
        }
        let installer = installer()
        let routeId = try await installer.route(host: "files.example.com", zone: CloudflareSetup.Zone(id: "zone-1", name: "example.com"), worker: "aktar-edge-aktar")
        XCTAssertEqual(routeId, "r-mine")
        do {
            _ = try await installer.workersDev(worker: "aktar-edge-aktar", account: account)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeInstaller.InstallError, .noWorkersDev)
        }
    }

    func testCloudflareErrorsAreShownAsTheyAre() async throws {
        RESTStub.shared.reset { _ in Self.failed("Invalid API Token", status: 400) }
        do {
            try await installer().verifyToken()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "Invalid API Token")
        }
    }

    func testCheckGivesUpWhenEdgeDoesntAnswer() async throws {
        RESTStub.shared.reset { _ in .status(522, "origin down") }
        let client = EdgeClient(base: "https://files.example.com", edgeKey: nil, session: RESTStub.session())
        do {
            _ = try await installer().waitForInfo(client) { _ in true }
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeInstaller.InstallError, .noAnswer("https://files.example.com"))
        }
        XCTAssertGreaterThan(RESTStub.shared.requests.count, 1, "polled more than once")
    }

    /// What happened, in order, from the stub's thread and the main actor.
    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ step: String) { lock.withLock { list.append(step) } }
        var all: [String] { lock.withLock { list } }
        func count(_ step: String) -> Int { all.filter { $0 == step }.count }
    }

    /// A workers.dev install whose `admin/config` and `admin/status`
    /// answer `failure` the first `failures` times each.
    private func stubInstall(steps: Steps, failures: Int, failure: RESTStub.Answer) {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/client/v4/accounts/acc/d1/database"): return Self.ok([["name": "aktar-edge-aktar", "uuid": "db"]])
            case ("PUT", "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar"):
                steps.add("upload")
                return Self.ok([:])
            case ("GET", "/client/v4/accounts/acc/workers/subdomain"): return Self.ok(["subdomain": "me"])
            case ("POST", "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar/subdomain"): return Self.ok([:])
            case ("POST", "/client/v4/accounts/acc/challenges/widgets"): return Self.ok(["sitekey": "site", "secret": "secret"])
            case ("GET", "/_aktar/v1/info"): return Self.info
            case ("PUT", "/_aktar/v1/admin/config"):
                steps.add("config")
                if steps.count("config") <= failures { return failure }
                return .json(["turnstileSiteKey": "site", "hasTurnstileSecret": true])
            case ("GET", "/_aktar/v1/admin/status"):
                steps.add("status")
                if steps.count("status") <= failures { return failure }
                return .json(["app": "aktar-edge", "version": "1.0.0", "config": [:]])
            default: return Self.failed("unexpected \(request.method) \(request.url)", status: 400)
            }
        }
    }

    private static let workersDev = EdgeInstaller.Plan(mode: .workersDev, host: nil, zone: nil)

    func testInstallHandsOverTheKeyBeforeTheUpload() async throws {
        let steps = Steps()
        stubInstall(steps: steps, failures: 0, failure: .status(500))
        let made = Steps()
        let result = try await installer().install(account: account, bucket: "aktar", r2: true, plan: Self.workersDev, existingKey: nil, existing: nil, script: Data("x".utf8)) { _ in } keyMade: { key in
            steps.add("key")
            made.add(key)
        }
        XCTAssertEqual(Array(steps.all.prefix(2)), ["key", "upload"], "the key is saved before the Worker is uploaded")
        XCTAssertEqual(made.all, [result.edgeKey])

        // A run after a failed one gets the key it saved and keeps it.
        let saved = EdgeKeys.generate()
        let again = try await installer().install(account: account, bucket: "aktar", r2: true, plan: Self.workersDev, existingKey: saved, existing: nil, script: Data("x".utf8)) { _ in } keyMade: { key in
            made.add(key)
        }
        XCTAssertEqual(made.all.last, saved)
        XCTAssertEqual(again.edgeKey, saved)
        let upload = try XCTUnwrap(RESTStub.shared.requests.last { $0.method == "PUT" && $0.path.hasSuffix("/scripts/aktar-edge-aktar") })
        XCTAssertTrue(upload.bodyText.contains(EdgeBundle.metadata(databaseId: "db", bucket: "aktar", edgeKey: saved)))
    }

    func testCheckRetriesANewWorkersFirstAnswers() async throws {
        var installer = installer()
        installer.checkTimeout = .seconds(5)
        // 401 (the earlier upload's key still answering), 5xx with Edge's own
        // error (the new database), 5xx from Cloudflare and no Aktar answer.
        let failures: [RESTStub.Answer] = [
            .json(["error": "unauthorized"], status: 401),
            .json(["error": "Aktar Edge failed to answer."], status: 500),
            .status(503, "<html>"),
            .status(200, "not json"),
        ]
        for failure in failures {
            let steps = Steps()
            stubInstall(steps: steps, failures: 2, failure: failure)
            let result = try await installer.install(account: account, bucket: "aktar", r2: true, plan: Self.workersDev, existingKey: nil, existing: nil, script: Data("x".utf8))
            XCTAssertEqual(result.edge.version, "1.0.0")
            XCTAssertEqual(steps.count("config"), 3, "config tried again after \(failure.status)")
            XCTAssertEqual(steps.count("status"), 3, "status tried again after \(failure.status)")
        }
    }

    func testCheckGivesUpAfterItsTimeOrOnARealAnswer() async throws {
        var installer = installer()
        installer.checkTimeout = .milliseconds(200)
        let steps = Steps()
        stubInstall(steps: steps, failures: 1000, failure: .status(503))
        do {
            _ = try await installer.install(account: account, bucket: "aktar", r2: true, plan: Self.workersDev, existingKey: nil, existing: nil, script: Data("x".utf8))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeError, .unreachable("HTTP 503"))
            XCTAssertEqual(EdgeError.message(for: error), "Aktar Edge can\u{2019}t be reached right now. (HTTP 503)")
        }
        XCTAssertGreaterThan(steps.count("config"), 2, "tried every pollInterval")

        // A 4xx with Edge's own error is an answer: no second try.
        let refused = Steps()
        stubInstall(steps: refused, failures: 1000, failure: .json(["error": "turnstileSecret is required."], status: 400))
        do {
            _ = try await installer.install(account: account, bucket: "aktar", r2: true, plan: Self.workersDev, existingKey: nil, existing: nil, script: Data("x".utf8))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeError, .answered("turnstileSecret is required."))
        }
        XCTAssertEqual(refused.count("config"), 1)
    }

    func testSetupMessagesKeepTheDetail() {
        XCTAssertEqual(EdgeError.unreachable("HTTP 503").messageWithDetail, "Aktar Edge can\u{2019}t be reached right now. (HTTP 503)")
        XCTAssertEqual(EdgeError.unreachable("The request timed out.").messageWithDetail, "Aktar Edge can\u{2019}t be reached right now. (The request timed out.)")
        XCTAssertEqual(EdgeError.unreachable("").messageWithDetail, "Aktar Edge can\u{2019}t be reached right now.")
        XCTAssertEqual(EdgeError.failed(status: 500, message: "Aktar Edge failed to answer.").messageWithDetail, "Aktar Edge answered: Aktar Edge failed to answer. (HTTP 500)")
        XCTAssertEqual(EdgeError.refusedKey.messageWithDetail, EdgeError.refusedKey.errorDescription)
        XCTAssertEqual(EdgeError.answered("no").messageWithDetail, "Aktar Edge answered: no")
        XCTAssertEqual(EdgeError.message(for: EdgeInstaller.InstallError.noScript), EdgeInstaller.InstallError.noScript.errorDescription)
    }

    func testUpdateUploadsWithTheSameBindings() async throws {
        let key = EdgeKeys.generate()
        var answered = "0.9.0"
        let lock = NSLock()
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/_aktar/v1/info"):
                return .json(["app": "aktar-edge", "version": lock.withLock { answered }, "schema": 1, "features": []])
            case ("PUT", "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar"):
                lock.withLock { answered = "1.0.0" }
                return Self.ok([:])
            case ("GET", "/_aktar/v1/admin/status"):
                return .json(["app": "aktar-edge", "version": "1.0.0", "config": [:]])
            default:
                return Self.failed("unexpected \(request.method) \(request.path)", status: 400)
            }
        }
        var edge = Self.sampleEdge
        edge.accountId = "acc"
        let version = try await installer().update(edge: edge, bucket: "aktar", r2: true, edgeKey: key, script: Data("new".utf8))
        XCTAssertEqual(version, "1.0.0")
        let upload = try XCTUnwrap(RESTStub.shared.requests.first { $0.method == "PUT" })
        XCTAssertTrue(upload.bodyText.contains(EdgeBundle.metadata(databaseId: "db-1", bucket: "aktar", edgeKey: key)))
        XCTAssertFalse(RESTStub.shared.requests.contains { $0.path.contains("/d1/") || $0.path.contains("/routes") })
    }

    func testUpdateNeverReplacesANewerWorker() async throws {
        RESTStub.shared.reset { request in
            request.path == "/_aktar/v1/info"
                ? .json(["app": "aktar-edge", "version": "9.0.0", "schema": 3, "features": []])
                : Self.failed("unexpected", status: 400)
        }
        do {
            _ = try await installer().update(edge: Self.sampleEdge, bucket: "aktar", r2: true, edgeKey: EdgeKeys.generate(), script: Data())
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeInstaller.InstallError, .newerDeployed)
        }
        XCTAssertFalse(RESTStub.shared.requests.contains { $0.method == "PUT" })
    }

    func testRemoveCountsMissingAsDone() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("DELETE", "/client/v4/zones/z/workers/routes/r"): return Self.failed("Route not found", status: 404)
            case ("DELETE", "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar"): return Self.ok([:])
            case ("DELETE", "/client/v4/accounts/acc/challenges/widgets/0x4AAA"): return Self.failed("not found", status: 404)
            case ("DELETE", "/client/v4/accounts/acc/d1/database/db-1"): return Self.ok([:])
            default: return Self.failed("unexpected \(request.method) \(request.path)", status: 400)
            }
        }
        var edge = Self.sampleEdge
        edge.turnstileSiteKey = "0x4AAA"
        try await installer().remove(edge: edge, deleteData: true)
        XCTAssertEqual(RESTStub.shared.requests.map(\.path), [
            "/client/v4/zones/z/workers/routes/r",
            "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar",
            "/client/v4/accounts/acc/challenges/widgets/0x4AAA",
            "/client/v4/accounts/acc/d1/database/db-1",
        ])

        // workers.dev is turned off; the database stays unless asked.
        RESTStub.shared.reset { request in
            request.path.hasSuffix("/subdomain") ? Self.failed("gone", status: 404) : Self.ok([:])
        }
        let workersDev = EdgeSettings(url: "https://aktar-edge-aktar.me.workers.dev", mode: .workersDev, accountId: "acc", worker: "aktar-edge-aktar", databaseId: "db-1")
        try await installer().remove(edge: workersDev, deleteData: false)
        XCTAssertEqual(RESTStub.shared.requests.map(\.method), ["POST", "DELETE"])
        XCTAssertEqual(RESTStub.shared.requests.first?.json?["enabled"] as? Bool, false)

        // Any other failure stops it.
        RESTStub.shared.reset { _ in Self.failed("Authentication error", status: 403) }
        do {
            try await installer().remove(edge: edge, deleteData: false)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "Authentication error")
        }
    }

    func testAdminErrors() async throws {
        let client = EdgeClient(base: "https://files.example.com", edgeKey: "edge_wrong-key-000000000000000000", session: RESTStub.session())
        RESTStub.shared.reset { _ in .json(["error": "Wrong or missing edge key."], status: 401) }
        do {
            _ = try await client.status()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeError, .refusedKey)
        }
        RESTStub.shared.reset { _ in .json(["error": "notifyUrl must be an https URL"], status: 400) }
        do {
            try await client.putConfig(["notifyUrl": "http://x"])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeError, .answered("notifyUrl must be an https URL"))
        }
        RESTStub.shared.reset { _ in .status(200, "<html>not edge</html>") }
        do {
            _ = try await client.info()
            XCTFail("expected an error")
        } catch {
            guard case .unreachable = error as? EdgeError else { return XCTFail("\(error)") }
        }
    }

    /// "Also send to" starts at the Worker's own default format, and the
    /// address example follows the picked format.
    func testAlsoSendToDefaultFormatAndPlaceholder() {
        XCTAssertEqual(EdgeRemoteConfig.defaultFormat, .json)
        XCTAssertEqual(EdgeRemoteConfig([:]).notifyFormat, EdgeRemoteConfig.defaultFormat)
        XCTAssertEqual(EdgeRemoteConfig.Format.ntfy.placeholder, "https://ntfy.sh/your-topic")
        XCTAssertEqual(EdgeRemoteConfig.Format.json.placeholder, "https://example.com/webhook")
    }
}
