import XCTest

/// pCloud without pCloud (docs/more-destinations.md, "pCloud"): its JSON
/// methods, error codes, listings and the sign-in's answer.
final class PCloudBackendTests: XCTestCase {
    private let stub = RESTStub.shared

    private func backend(folder: String = "/Aktar") -> PCloudBackend {
        let config = DestinationConfig(
            name: "pCloud", preset: .pcloud, accountID: nil, endpoint: "eapi.pcloud.com", region: "", bucket: folder,
            publicBaseURL: "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
        return PCloudBackend(config: config, credentials: StorageCredentials(accessKeyId: "", secretAccessKey: "tok", sessionToken: nil), session: RESTStub.session(), retryDelays: [0])
    }

    func testUploadMakesFoldersSendsTheFileAndAPublicLink() async throws {
        var folderID = 100
        stub.reset { request in
            switch request.path {
            case "/createfolderifnotexists":
                folderID += 1
                return .json(["result": 0, "metadata": ["folderid": folderID, "isfolder": true]])
            case "/stat": return .json(["result": 2055, "error": "File or folder not found."])
            case "/uploadfile": return .json(["result": 0, "fileids": [555], "metadata": [["fileid": 555, "name": "a.png"]]])
            case "/getfilepublink": return .json(["result": 0, "linkid": 77, "link": "https://u.pcloud.link/publink/show?code=XZ"])
            default: return .json(["result": 5000])
            }
        }
        let file = try makeTempFile(named: "a.png", contents: Data("png".utf8))
        let result = try await backend().upload(fileURL: file, objectKey: "2026/a.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.publicURL.absoluteString, "https://u.pcloud.link/publink/show?code=XZ")
        XCTAssertEqual(result.remote, UploadRemote(id: "555", linkId: "77"))

        let requests = stub.requests
        XCTAssertEqual(requests.map(\.path), ["/createfolderifnotexists", "/createfolderifnotexists", "/stat", "/uploadfile", "/getfilepublink"])
        XCTAssertEqual(requests[0].query["path"], "/Aktar")
        XCTAssertEqual(requests[1].query["path"], "/Aktar/2026")
        XCTAssertEqual(requests[2].query["path"], "/Aktar/2026/a.png")
        XCTAssertTrue(requests.allSatisfy { $0.url.host == "eapi.pcloud.com" && $0.query["access_token"] == "tok" })
        let upload = requests[3]
        XCTAssertEqual(upload.method, "POST")
        XCTAssertEqual(upload.query["folderid"], "102")
        XCTAssertEqual(upload.query["filename"], "a.png")
        XCTAssertEqual(upload.query["nopartial"], "1")
        XCTAssertTrue(upload.bodyText.contains("filename=\"a.png\""))
        XCTAssertEqual(requests[4].query["fileid"], "555")
    }

    func testOnlyIfNewSeesATakenName() async throws {
        stub.reset { request in
            switch request.path {
            case "/createfolderifnotexists": return .json(["result": 0, "metadata": ["folderid": 1]])
            case "/stat": return .json(["result": 0, "metadata": ["fileid": 9, "isfolder": false, "size": 3, "modified": "Thu, 26 Nov 2026 08:30:00 +0000"]])
            default: return .json(["result": 5000])
            }
        }
        let file = try makeTempFile(named: "a.png", contents: Data("png".utf8))
        do {
            _ = try await backend().upload(fileURL: file, objectKey: "a.png", contentType: "image/png", onlyIfNew: true, progress: nil)
            XCTFail("expected alreadyExists")
        } catch StorageError.alreadyExists {}
        let info = try await backend().objectInfo(key: "a.png")
        XCTAssertEqual(info?.size, 3)
        XCTAssertEqual(info?.lastModified, Date(timeIntervalSince1970: 1_795_681_800))
    }

    func testErrorCodes() {
        XCTAssertEqual(PCloudError(code: 2094, message: "").localizedDescription, "pCloud signed you out. Sign in again.")
        XCTAssertEqual(PCloudError(code: 2008, message: "").localizedDescription, "Your pCloud is full.")
        XCTAssertEqual(PCloudError(code: 2014, message: "").localizedDescription, "Verify your pCloud email address to make public links.")
        XCTAssertTrue(PCloudError(code: 1234, message: "Odd").localizedDescription.contains("1234"))
        let response = HTTPURLResponse(url: URL(string: "https://api.pcloud.com/x")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        XCTAssertThrowsError(try PCloudBackend.answer(Data(#"{"result":5000,"error":"Internal error."}"#.utf8), response)) { error in
            XCTAssertTrue(error is REST.Transient)
        }
        XCTAssertThrowsError(try PCloudBackend.answer(Data(#"{"result":2003,"error":"Access denied."}"#.utf8), response)) { error in
            XCTAssertEqual(error as? PCloudError, PCloudError(code: 2003, message: "Access denied."))
        }
    }

    func testListingsAndDeleting() async throws {
        stub.reset { request in
            switch request.path {
            case "/listfolder":
                return .json(["result": 0, "metadata": ["contents": [
                    ["name": "2026", "isfolder": true, "folderid": 3, "contents": [
                        ["name": "b.png", "isfolder": false, "fileid": 5, "size": 2],
                    ]],
                    ["name": "a.png", "isfolder": false, "fileid": 4, "size": 1],
                ]]])
            case "/deletefile": return .json(["result": 2009])
            default: return .json(["result": 0])
            }
        }
        let listing = try await backend().list(prefix: "", continuationToken: nil)
        XCTAssertEqual(listing.folders, ["2026/"])
        XCTAssertEqual(listing.objects.map(\.key), ["a.png"])
        XCTAssertEqual(stub.requests.first?.query["path"], "/Aktar")
        let all = try await backend().listRecursively(prefix: "", continuationToken: nil)
        XCTAssertEqual(all.objects.map(\.key), ["2026/b.png", "a.png"])
        XCTAssertEqual(stub.requests.last?.query["recursive"], "1")

        // A missing file counts as deleted; the link goes first.
        stub.reset { request in request.path == "/deletefile" ? .json(["result": 2009]) : .json(["result": 0]) }
        try await backend().deleteUpload(objectKey: "a.png", remote: UploadRemote(id: "4", linkId: "77"))
        XCTAssertEqual(stub.requests.map(\.path), ["/deletepublink", "/deletefile"])
        XCTAssertEqual(stub.requests[0].query["linkid"], "77")
        XCTAssertEqual(stub.requests[1].query["fileid"], "4")
    }

    func testMoveIsARename() async throws {
        stub.reset { request in request.path == "/createfolderifnotexists" ? .json(["result": 0, "metadata": ["folderid": 1]]) : .json(["result": 0]) }
        try await backend().move(from: "a.png", to: "b/a.png")
        let rename = try XCTUnwrap(stub.requests.last)
        XCTAssertEqual(rename.path, "/renamefile")
        XCTAssertEqual(rename.query["path"], "/Aktar/a.png")
        XCTAssertEqual(rename.query["topath"], "/Aktar/b/a.png")
    }

    func testTheTokenOnlyGoesToPCloud() {
        var config = backend().config
        config.endpoint = "evil.example.com"
        let other = PCloudBackend(config: config, credentials: StorageCredentials(accessKeyId: "", secretAccessKey: "tok", sessionToken: nil))
        XCTAssertThrowsError(try other.request("userinfo", [:]))
        XCTAssertTrue(PCloudBackend.isPCloudHost("api.pcloud.com"))
        XCTAssertFalse(PCloudBackend.isPCloudHost("pcloud.com.evil.example"))
    }

    func testSignInAnswer() {
        let answer = PCloudAuth.parse(URL(string: "aktar://pcloud#access_token=abc%2B1&token_type=bearer&uid=1&locationid=2&hostname=eapi.pcloud.com&state=S")!)
        XCTAssertEqual(try answer.get(), PCloudAuth.Answer(accessToken: "abc+1", hostname: "eapi.pcloud.com", state: "S"))
        // A host that isn't pCloud's falls back to the location's.
        let fallback = PCloudAuth.parse(URL(string: "aktar://pcloud#access_token=x&locationid=1&hostname=evil.example.com")!)
        XCTAssertEqual(try fallback.get().hostname, "api.pcloud.com")
        XCTAssertEqual(PCloudAuth.parse(URL(string: "aktar://pcloud#error=access_denied")!), .failure(.denied("access_denied")))
        XCTAssertEqual(PCloudAuth.parse(URL(string: "aktar://pcloud")!), .failure(.unreadable))
        // Without Aktar's client id in this build there's nothing to open.
        XCTAssertEqual(PCloudAuth.isConfigured, !PCloudAuth.clientID.isEmpty)
        if !PCloudAuth.isConfigured { XCTAssertNil(PCloudAuth.authorizeURL(state: "s")) }
    }

    func testCapabilities() {
        let capabilities = backend().config.capabilities
        XCTAssertTrue(capabilities.keys && capabilities.exists && capabilities.list && capabilities.rename)
        XCTAssertFalse(capabilities.keyLinks || capabilities.sharePages || capabilities.conditionalWrites)
        XCTAssertNil(backend().publicURL(for: "a.png"))
        XCTAssertFalse(backend().config.usesTrash)
    }
}
