import XCTest

/// A GitHub repository without GitHub (docs/more-destinations.md, "GitHub
/// repository"): the contents API's requests and answers, the Git Data API
/// commit of a move, links and errors.
final class GitHubBackendTests: XCTestCase {
    private let stub = RESTStub.shared

    private func backend(publicBaseURL: String = "https://octo.github.io/pics") -> GitHubBackend {
        var config = DestinationConfig(
            name: "Pics", preset: .github, accountID: nil, endpoint: GitHubLinks.apiBase, region: "", bucket: "octo/pics",
            publicBaseURL: publicBaseURL, objectPathTemplate: GitHubLinks.defaultTemplate, forcePathStyle: false, isDefault: false
        )
        config.githubBranch = "main"
        return GitHubBackend(config: config, credentials: StorageCredentials(accessKeyId: "", secretAccessKey: "ghp_x", sessionToken: nil), session: RESTStub.session(), retryDelays: [0])
    }

    func testRepositoryNames() {
        XCTAssertEqual(GitHubLinks.normalizedRepository("octo/pics"), "octo/pics")
        XCTAssertEqual(GitHubLinks.normalizedRepository("https://github.com/octo/pics.git"), "octo/pics")
        XCTAssertEqual(GitHubLinks.normalizedRepository("github.com/octo/pics/tree/main/images"), "octo/pics")
        XCTAssertNil(GitHubLinks.normalizedRepository("octo"))
        XCTAssertNil(GitHubLinks.normalizedRepository("octo/pi cs"))
        XCTAssertEqual(GitHubLinks.jsDelivr.baseURL(repository: "octo/pics", branch: "main"), "https://cdn.jsdelivr.net/gh/octo/pics@main")
        XCTAssertEqual(GitHubLinks.raw.baseURL(repository: "octo/pics", branch: "dev"), "https://raw.githubusercontent.com/octo/pics/dev")
        XCTAssertEqual(GitHubLinks.style(of: "https://raw.githubusercontent.com/octo/pics/dev"), .raw)
        XCTAssertEqual(GitHubLinks.style(of: "https://octo.github.io/pics"), .custom)
        XCTAssertEqual(GitHubBackend.testFolder(of: "images/{year}/{month}/{filename}.{ext}"), "images/")
        XCTAssertEqual(GitHubBackend.testFolder(of: "{filename}.{ext}"), "")
    }

    func testANewUploadIsAPutWithBase64AndNoSha() async throws {
        stub.reset { request in
            switch request.method {
            case "GET": return .status(404, #"{"message":"Not Found"}"#)
            case "PUT": return .json(["content": ["sha": "blob123", "path": "images/a b.png"]], status: 201)
            default: return .status(500)
            }
        }
        let bytes = Data((0..<1000).map { UInt8($0 % 251) })
        let file = try makeTempFile(named: "a.png", contents: bytes)
        let result = try await backend(publicBaseURL: "https://cdn.jsdelivr.net/gh/octo/pics@main").upload(fileURL: file, objectKey: "images/a b.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.remote, UploadRemote(id: "blob123"))
        XCTAssertEqual(result.publicURL.absoluteString, "https://cdn.jsdelivr.net/gh/octo/pics@main/images/a%20b.png")

        let put = try XCTUnwrap(stub.requests.first { $0.method == "PUT" })
        XCTAssertEqual(put.url.absoluteString, "https://api.github.com/repos/octo/pics/contents/images/a%20b.png")
        XCTAssertEqual(put.header("Authorization"), "Bearer ghp_x")
        XCTAssertEqual(put.header("Accept"), "application/vnd.github+json")
        XCTAssertEqual(put.header("X-GitHub-Api-Version"), "2022-11-28")
        XCTAssertTrue(put.header("User-Agent")?.hasPrefix("Aktar/") ?? false)
        let body = try XCTUnwrap(put.json)
        XCTAssertEqual(body["message"] as? String, "Upload images/a b.png")
        XCTAssertEqual(body["branch"] as? String, "main")
        XCTAssertNil(body["sha"])
        XCTAssertEqual((body["content"] as? String).flatMap { Data(base64Encoded: $0) }, bytes)
    }

    func testReplacingSendsTheOldSha() async throws {
        stub.reset { request in
            switch request.method {
            case "GET": return .json(["type": "file", "sha": "old", "size": 3, "path": "a.png"])
            case "PUT": return .json(["content": ["sha": "new"]])
            default: return .status(500)
            }
        }
        let file = try makeTempFile(named: "a.png", contents: Data("abc".utf8))
        let result = try await backend().upload(fileURL: file, objectKey: "a.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.remote?.id, "new")
        XCTAssertEqual(stub.requests.first { $0.method == "PUT" }?.json?["sha"] as? String, "old")
        XCTAssertEqual(stub.requests.first { $0.method == "GET" }?.query["ref"], "main")
    }

    func testOnlyIfNewIsThe422() async throws {
        stub.reset { _ in .json(["message": "Invalid request. \"sha\" wasn't supplied."], status: 422) }
        let file = try makeTempFile(named: "a.png", contents: Data("abc".utf8))
        do {
            _ = try await backend().upload(fileURL: file, objectKey: "a.png", contentType: "image/png", onlyIfNew: true, progress: nil)
            XCTFail("expected alreadyExists")
        } catch StorageError.alreadyExists {
            // The short key is made again.
        }
        XCTAssertEqual(stub.requests.map(\.method), ["PUT"])
    }

    func testTooBigIsRefusedBeforeSending() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("big.bin")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(GitHubBackend.maxBytes + 1))
        try handle.close()
        stub.reset { _ in .status(500) }
        do {
            _ = try await backend().upload(fileURL: file, objectKey: "big.bin", contentType: "application/octet-stream", onlyIfNew: false, progress: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("50 MB"))
        }
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testDeleteUsesTheKeptShaAndAMissingFileIsDone() async throws {
        stub.reset { _ in .json(["commit": ["sha": "c"]]) }
        try await backend().deleteUpload(objectKey: "a.png", remote: UploadRemote(id: "blob123"))
        let delete = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(delete.method, "DELETE")
        XCTAssertEqual(delete.json?["sha"] as? String, "blob123")
        XCTAssertEqual(delete.json?["message"] as? String, "Delete a.png")
        XCTAssertEqual(stub.requests.count, 1)

        stub.reset { _ in .status(404) }
        try await backend().delete(objectKey: "gone.png")
        XCTAssertEqual(stub.requests.map(\.method), ["GET"])
    }

    func testListingAFolderAndTheTree() async throws {
        stub.reset { request in
            if request.path.hasSuffix("/git/trees/main") {
                return .json(["truncated": false, "tree": [
                    ["path": "images", "type": "tree"],
                    ["path": "images/a.png", "type": "blob", "size": 5],
                    ["path": "README.md", "type": "blob", "size": 9],
                ]])
            }
            return .json([
                ["type": "dir", "path": "images/2026", "name": "2026"],
                ["type": "file", "path": "images/a.png", "name": "a.png", "size": 5],
            ])
        }
        let listing = try await backend().list(prefix: "images/", continuationToken: nil)
        XCTAssertEqual(stub.requests.first?.path, "/repos/octo/pics/contents/images")
        XCTAssertEqual(listing.folders, ["images/2026/"])
        XCTAssertEqual(listing.objects.map(\.key), ["images/a.png"])
        let all = try await backend().listRecursively(prefix: "images/", continuationToken: nil)
        XCTAssertEqual(all.objects.map(\.key), ["images/a.png"])
        XCTAssertEqual(all.folders, [])
    }

    func testMoveIsOneCommit() async throws {
        stub.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/repos/octo/pics/contents/a.png"): return .json(["type": "file", "sha": "blob1", "size": 1])
            case ("GET", "/repos/octo/pics/git/ref/heads/main"): return .json(["object": ["sha": "head1"]])
            case ("GET", "/repos/octo/pics/git/commits/head1"): return .json(["tree": ["sha": "tree1"]])
            case ("POST", "/repos/octo/pics/git/trees"): return .json(["sha": "tree2"], status: 201)
            case ("POST", "/repos/octo/pics/git/commits"): return .json(["sha": "commit2"], status: 201)
            case ("PATCH", "/repos/octo/pics/git/refs/heads/main"): return .json(["object": ["sha": "commit2"]])
            default: return .status(500)
            }
        }
        try await backend(publicBaseURL: "https://octo.github.io/pics").move(from: "a.png", to: "b/a.png")
        let tree = try XCTUnwrap(stub.requests.first { $0.path.hasSuffix("/git/trees") }?.json)
        XCTAssertEqual(tree["base_tree"] as? String, "tree1")
        let entries = try XCTUnwrap(tree["tree"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0]["path"] as? String, "b/a.png")
        XCTAssertEqual(entries[0]["sha"] as? String, "blob1")
        XCTAssertEqual(entries[1]["path"] as? String, "a.png")
        XCTAssertTrue(entries[1]["sha"] is NSNull)
        let commit = try XCTUnwrap(stub.requests.first { $0.path.hasSuffix("/git/commits") && $0.method == "POST" }?.json)
        XCTAssertEqual(commit["parents"] as? [String], ["head1"])
        XCTAssertEqual(stub.requests.last { $0.method == "PATCH" }?.json?["sha"] as? String, "commit2")
    }

    func testErrorsAndRateLimits() async {
        func error(_ status: Int, headers: [String: String] = [:], body: String = "") async -> String {
            stub.reset { _ in .status(status, body, headers: headers) }
            do {
                _ = try await backend().objectInfo(key: "a.png")
                return ""
            } catch {
                return error.localizedDescription
            }
        }
        let unauthorized = await error(401)
        XCTAssertEqual(unauthorized, "The token is wrong or expired.")
        let forbidden = await error(403, body: #"{"message":"Resource not accessible by personal access token"}"#)
        XCTAssertTrue(forbidden.contains("octo/pics"), forbidden)
        let limited = await error(403, headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": String(Int(Date.now.timeIntervalSince1970) + 3600)])
        XCTAssertTrue(limited.contains("rate limit"), limited)

        let response = HTTPURLResponse(url: URL(string: "https://api.github.com")!, statusCode: 429, httpVersion: nil, headerFields: ["retry-after": "5"])!
        XCTAssertEqual(GitHubBackend.rateLimitWait(response), 5)
        XCTAssertEqual(GitHubBackend.transient(response, data: Data())?.wait, 5)
    }

    func testJsDelivrPurgeAddress() {
        XCTAssertEqual(
            GitHubBackend.purgeURL(publicBaseURL: "https://cdn.jsdelivr.net/gh/octo/pics@main", key: "images/a b.png")?.absoluteString,
            "https://purge.jsdelivr.net/gh/octo/pics@main/images/a%20b.png"
        )
        XCTAssertNil(GitHubBackend.purgeURL(publicBaseURL: "https://raw.githubusercontent.com/octo/pics/main", key: "a.png"))
    }

    func testCapabilitiesFollowTheLinks() {
        XCTAssertFalse(backend(publicBaseURL: "https://cdn.jsdelivr.net/gh/octo/pics@main").config.capabilities.sharePages)
        XCTAssertFalse(backend(publicBaseURL: "https://raw.githubusercontent.com/octo/pics/main").config.capabilities.sharePages)
        XCTAssertTrue(backend().config.capabilities.sharePages)
        let capabilities = backend().config.capabilities
        XCTAssertTrue(capabilities.keys && capabilities.exists && capabilities.keyLinks && capabilities.conditionalWrites && capabilities.rename)
        XCTAssertFalse(capabilities.temporaryLinks || capabilities.multipart || capabilities.expiryRules)
    }
}
