import XCTest

/// Nextcloud without a server (docs/more-destinations.md, "Nextcloud"):
/// WebDAV for the file, the OCS Share API for the link, both answered by
/// `RESTStub`.
final class NextcloudBackendTests: XCTestCase {
    private let stub = RESTStub.shared

    private func backend(links: NextcloudSettings.Links = .page, publicBaseURL: String = "") -> NextcloudBackend {
        var config = DestinationConfig(
            name: "Cloud", preset: .nextcloud, accountID: nil, endpoint: "", region: "", bucket: "",
            publicBaseURL: publicBaseURL, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
        config.nextcloud = NextcloudSettings(server: "https://cloud.example.com/nc", userId: "me@example.com", folder: "Aktar", links: links)
        config.endpoint = config.nextcloud!.webDAVEndpoint
        return NextcloudBackend(
            config: config,
            credentials: StorageCredentials(accessKeyId: "me", secretAccessKey: "app-pass", sessionToken: nil),
            session: RESTStub.session(),
            retryDelays: [0]
        )
    }

    private static func ocs(_ data: Any, status: Int = 200) -> RESTStub.Answer {
        .json(["ocs": ["meta": ["status": "ok", "statuscode": status, "message": "OK"], "data": data]])
    }

    func testEndpointIsBuiltFromServerUserAndFolder() {
        let settings = NextcloudSettings(server: "cloud.example.com/", userId: "Jane Doe", folder: "/Shots/2026/")
        XCTAssertEqual(settings.webDAVEndpoint, "https://cloud.example.com/remote.php/dav/files/Jane%20Doe/Shots/2026")
        XCTAssertEqual(settings.sharePath(for: "a b.png"), "/Shots/2026/a b.png")
        XCTAssertEqual(NextcloudSettings(server: "https://x", userId: "u", folder: "").sharePath(for: "k.png"), "/k.png")
    }

    func testUploadMakesAShareAndKeepsItsID() async throws {
        stub.reset { request in
            switch (request.method, request.path) {
            case ("MKCOL", _), ("PUT", _): return .status(201)
            case ("GET", "/nc/ocs/v2.php/apps/files_sharing/api/v1/shares"): return Self.ocs([Any]())
            case ("POST", "/nc/ocs/v2.php/apps/files_sharing/api/v1/shares"):
                return Self.ocs(["id": 42, "url": "https://cloud.example.com/nc/s/AbCdEf", "share_type": 3])
            default: return .status(500)
            }
        }
        let file = try makeTempFile(named: "a.png", contents: Data("png".utf8))
        let result = try await backend().upload(fileURL: file, objectKey: "2026/a.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.publicURL.absoluteString, "https://cloud.example.com/nc/s/AbCdEf")
        XCTAssertEqual(result.remote, UploadRemote(linkId: "42"))

        let requests = stub.requests
        let put = try XCTUnwrap(requests.first { $0.method == "PUT" })
        XCTAssertEqual(put.url.absoluteString, "https://cloud.example.com/nc/remote.php/dav/files/me%40example.com/Aktar/2026/a.png")
        let lookup = try XCTUnwrap(requests.first { $0.method == "GET" })
        XCTAssertEqual(lookup.query["path"], "/Aktar/2026/a.png")
        XCTAssertEqual(lookup.query["reshares"], "false")
        let create = try XCTUnwrap(requests.first { $0.method == "POST" })
        XCTAssertEqual(create.header("OCS-APIRequest"), "true")
        XCTAssertEqual(create.header("Accept"), "application/json")
        XCTAssertEqual(create.header("Authorization"), "Basic " + Data("me:app-pass".utf8).base64EncodedString())
        XCTAssertEqual(create.header("Content-Type"), "application/x-www-form-urlencoded")
        XCTAssertEqual(create.bodyText, "path=%2FAktar%2F2026%2Fa.png&shareType=3&permissions=1")
    }

    func testAnExistingPublicShareIsReusedAndDownloadLinksAppendDownload() async throws {
        stub.reset { request in
            if request.method == "GET" {
                return Self.ocs([
                    ["id": "7", "url": "https://cloud.example.com/nc/s/user", "share_type": 0],
                    ["id": "8", "url": "https://cloud.example.com/nc/s/Public", "share_type": 3],
                ])
            }
            return .status(500)
        }
        let share = try await backend(links: .download).share(for: "a.png")
        XCTAssertEqual(share, NextcloudBackend.Share(id: "8", url: URL(string: "https://cloud.example.com/nc/s/Public/download")!))
        XCTAssertFalse(stub.requests.contains { $0.method == "POST" })
    }

    func testAPasswordRuleReadsAsSuch() async {
        stub.reset { request in
            if request.method == "GET" { return Self.ocs([Any]()) }
            return .json(["ocs": ["meta": ["statuscode": 403, "message": "Password needs to be set for public link shares"], "data": [Any]()]], status: 403)
        }
        do {
            _ = try await backend().share(for: "a.png")
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("password on public links"), error.localizedDescription)
        }
    }

    func testOCSAnswersInJSONAndXML() {
        let json = NextcloudBackend.parseOCS(Data(#"{"ocs":{"meta":{"statuscode":404,"message":"Wrong path"},"data":[]}}"#.utf8))
        XCTAssertEqual(json.statusCode, 404)
        XCTAssertEqual(json.message, "Wrong path")
        let xml = NextcloudBackend.parseOCS(Data("<?xml version=\"1.0\"?><ocs><meta><status>failure</status><statuscode>403</statuscode><message>Public upload disabled</message></meta><data/></ocs>".utf8))
        XCTAssertEqual(xml.statusCode, 403)
        XCTAssertEqual(xml.message, "Public upload disabled")
        XCTAssertNil(NextcloudBackend.parseOCS(Data("nope".utf8)).statusCode)
    }

    func testDeletingRemovesTheShareThenTheFile() async throws {
        stub.reset { _ in .status(404) }
        try await backend().deleteUpload(objectKey: "2026/a.png", remote: UploadRemote(linkId: "42"))
        let requests = stub.requests.map { "\($0.method) \($0.path)" }
        XCTAssertEqual(requests, [
            "DELETE /nc/ocs/v2.php/apps/files_sharing/api/v1/shares/42",
            "DELETE /nc/remote.php/dav/files/me@example.com/Aktar/2026/a.png",
        ])
        // An older record without a share id: the file alone.
        stub.reset { _ in .status(204) }
        try await backend().deleteUpload(objectKey: "b.png", remote: nil)
        XCTAssertEqual(stub.requests.map(\.method), ["DELETE"])
    }

    func testPublicBaseURLLinksAreWebDAVs() async throws {
        let nextcloud = backend(links: .publicBaseURL, publicBaseURL: "https://files.example.com")
        XCTAssertEqual(nextcloud.publicURL(for: "a b.png")?.absoluteString, "https://files.example.com/a%20b.png")
        XCTAssertTrue(nextcloud.config.capabilities.keyLinks)
        XCTAssertNil(backend().publicURL(for: "a.png"))
        XCTAssertFalse(backend().config.capabilities.keyLinks)
        XCTAssertFalse(backend().config.capabilities.sharePages)
        XCTAssertTrue(backend().config.capabilities.rename)
    }

    func testStatusAndUser() async throws {
        stub.reset { request in
            switch request.path {
            case "/nc/status.php": return .json(["installed": true, "productname": "Nextcloud", "versionstring": "30.0.2"])
            case "/nc/ocs/v2.php/cloud/user": return Self.ocs(["id": "jane", "display-name": "Jane"])
            default: return .status(500)
            }
        }
        let status = try await backend().serverStatus()
        XCTAssertEqual(status.product, "Nextcloud")
        XCTAssertEqual(status.version, "30.0.2")
        let userId = try await backend().currentUserId()
        XCTAssertEqual(userId, "jane")

        stub.reset { _ in .status(200, "<html>Welcome to nginx</html>") }
        do {
            _ = try await backend().serverStatus()
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("doesn\u{2019}t look like a Nextcloud"))
        }
        stub.reset { _ in .status(401) }
        do {
            _ = try await backend().currentUserId()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Wrong login or app password.")
        }
    }

    func testMoveIsAWebDAVMove() async throws {
        stub.reset { _ in .status(201) }
        try await backend().move(from: "a.png", to: "b/c.png")
        let move = try XCTUnwrap(stub.requests.first { $0.method == "MOVE" })
        XCTAssertEqual(move.header("Destination"), "https://cloud.example.com/nc/remote.php/dav/files/me%40example.com/Aktar/b/c.png")
        XCTAssertEqual(move.header("Overwrite"), "T")
    }
}
