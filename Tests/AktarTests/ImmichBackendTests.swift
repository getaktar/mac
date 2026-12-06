import XCTest

/// Immich without a server (docs/more-destinations.md, "Immich"): the
/// multipart upload, the shared link, the links, deleting and errors.
final class ImmichBackendTests: XCTestCase {
    private let stub = RESTStub.shared

    private func backend(links: ImmichLinks = .page, publicBaseURL: String = "") -> ImmichBackend {
        var config = DestinationConfig(
            name: "Photos", preset: .immich, accountID: nil, endpoint: "https://photos.example.com/api/", region: "", bucket: "",
            publicBaseURL: publicBaseURL, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
        config.immichLinks = links
        return ImmichBackend(config: config, credentials: StorageCredentials(accessKeyId: "", secretAccessKey: "key-1", sessionToken: nil), session: RESTStub.session(), retryDelays: [0])
    }

    private func answer(status: String) -> (RESTStub.Request) -> RESTStub.Answer {
        { request in
            switch (request.method, request.path) {
            case ("POST", "/api/assets"): return .json(["id": "asset-1", "status": status], status: status == "created" ? 201 : 200)
            case ("POST", "/api/shared-links"): return .json(["id": "link-1", "key": "K3y"], status: 201)
            default: return .status(204)
            }
        }
    }

    func testUploadSendsTheAssetThenMakesALink() async throws {
        stub.reset(answer(status: "created"))
        let file = try makeTempFile(named: "a.jpg", contents: Data("jpeg".utf8))
        let result = try await backend().upload(fileURL: file, objectKey: "photo.jpg", contentType: "image/jpeg", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.publicURL.absoluteString, "https://photos.example.com/share/K3y")
        XCTAssertEqual(result.remote, UploadRemote(id: "asset-1", linkId: "link-1", created: true))
        XCTAssertEqual(result.objectKey, "photo.jpg")

        let upload = try XCTUnwrap(stub.requests.first { $0.path == "/api/assets" })
        XCTAssertEqual(upload.header("x-api-key"), "key-1")
        XCTAssertTrue(upload.header("Content-Type")?.hasPrefix("multipart/form-data; boundary=") ?? false)
        let body = upload.bodyText
        for field in ["assetData", "fileCreatedAt", "fileModifiedAt", "filename", "deviceAssetId", "deviceId"] {
            XCTAssertTrue(body.contains("name=\"\(field)\""), field)
        }
        XCTAssertTrue(body.contains("filename=\"photo.jpg\""))
        XCTAssertTrue(body.contains("jpeg"))
        let link = try XCTUnwrap(stub.requests.first { $0.path == "/api/shared-links" }?.json)
        XCTAssertEqual(link["type"] as? String, "INDIVIDUAL")
        XCTAssertEqual(link["assetIds"] as? [String], ["asset-1"])
        XCTAssertEqual(link["allowDownload"] as? Bool, true)
        XCTAssertEqual(link["showMetadata"] as? Bool, false)
    }

    func testLinks() {
        XCTAssertEqual(backend(links: .original).link(assetID: "a 1", key: "k")?.absoluteString, "https://photos.example.com/api/assets/a%201/original?key=k")
        XCTAssertEqual(backend(publicBaseURL: "share.example.com/").link(assetID: "a", key: "k")?.absoluteString, "https://share.example.com/share/k")
    }

    func testADuplicateIsNeverDeleted() async throws {
        stub.reset(answer(status: "duplicate"))
        let file = try makeTempFile(named: "a.png", contents: Data("png".utf8))
        let result = try await backend().upload(fileURL: file, objectKey: "a.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.remote?.created, false)
        stub.reset { _ in .status(204) }
        try await backend().deleteUpload(objectKey: "a.png", remote: result.remote)
        XCTAssertEqual(stub.requests.map { "\($0.method) \($0.path)" }, ["DELETE /api/shared-links/link-1"])
    }

    func testDeletingAnUploadedAssetPutsItInTheTrash() async throws {
        stub.reset { _ in .status(404) }
        try await backend().deleteUpload(objectKey: "a.png", remote: UploadRemote(id: "asset-1", linkId: "link-1", created: true))
        let requests = stub.requests
        XCTAssertEqual(requests.map { "\($0.method) \($0.path)" }, ["DELETE /api/shared-links/link-1", "DELETE /api/assets"])
        XCTAssertEqual(requests[1].json?["ids"] as? [String], ["asset-1"])
        XCTAssertEqual(requests[1].json?["force"] as? Bool, false)
    }

    func testOnlyPhotosAndVideos() async throws {
        stub.reset { _ in .status(500) }
        let file = try makeTempFile(named: "a.zip", contents: Data("zip".utf8))
        do {
            _ = try await backend().upload(fileURL: file, objectKey: "a.zip", contentType: "application/zip", onlyIfNew: false, progress: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Immich takes only photos and videos.")
        }
        XCTAssertTrue(stub.requests.isEmpty)
        XCTAssertTrue(ImmichBackend.accepts(filename: "IMG_1.HEIC"))
        XCTAssertTrue(ImmichBackend.accepts(filename: "clip.mov"))
        XCTAssertFalse(ImmichBackend.accepts(filename: "notes.txt"))
    }

    func testErrors() async throws {
        let file = try makeTempFile(named: "a.png", contents: Data("png".utf8))
        func failure(_ answer: RESTStub.Answer) async -> String {
            stub.reset { _ in answer }
            do {
                _ = try await backend().upload(fileURL: file, objectKey: "a.png", contentType: "image/png", onlyIfNew: false, progress: nil)
                return ""
            } catch {
                return error.localizedDescription
            }
        }
        let unauthorized = await failure(.status(401))
        XCTAssertEqual(unauthorized, "The API key is wrong.")
        let missing = await failure(.json(["message": "Missing required permission: asset.upload"], status: 403))
        XCTAssertEqual(missing, "Missing required permission: asset.upload")
        let tooLarge = await failure(.status(413))
        XCTAssertTrue(tooLarge.contains("reverse proxy"))
        XCTAssertEqual(ImmichBackend.missingPermissions(["asset.upload", "asset.delete"]), ["asset.share", "sharedLink.create", "sharedLink.delete"])
        XCTAssertEqual(ImmichBackend.missingPermissions(["all"]), [])
    }

    func testNothingByKey() async {
        let capabilities = backend().config.capabilities
        XCTAssertFalse(capabilities.keys || capabilities.list || capabilities.keyLinks || capabilities.exists || capabilities.sharePages)
        XCTAssertNil(backend().publicURL(for: "a.png"))
        XCTAssertTrue(ImmichBackend.isPrivateHost(URL(string: "http://192.168.1.20:2283")!))
        XCTAssertFalse(ImmichBackend.isPrivateHost(URL(string: "http://photos.example.com")!))
    }
}
