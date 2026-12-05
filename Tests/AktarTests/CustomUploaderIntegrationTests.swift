import XCTest

/// The custom uploader backend against scripts/custom-uploader-server.py:
/// multipart and binary uploads, links from JSON, text, XML and headers,
/// deleting through the deletion link, and how failures are reported.
///
/// Runs only with AKTAR_TEST_UPLOADER_BASE and AKTAR_TEST_UPLOADER_TOKEN set
/// (TEST_RUNNER_ prefixed for xcodebuild); `scripts/test-custom-uploader.sh`
/// starts the server and sets them.
final class CustomUploaderIntegrationTests: XCTestCase {
    private var base = ""
    private var token = ""
    private var serverDir: URL!
    private var directory: URL!

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let base = environment["AKTAR_TEST_UPLOADER_BASE"], let token = environment["AKTAR_TEST_UPLOADER_TOKEN"] else {
            throw XCTSkip("AKTAR_TEST_UPLOADER_BASE and AKTAR_TEST_UPLOADER_TOKEN aren't set (scripts/test-custom-uploader.sh sets them)")
        }
        self.base = base
        self.token = token
        serverDir = environment["AKTAR_TEST_UPLOADER_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("CustomUploaderTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func backend(_ path: String, _ change: (inout HTTPUploader) -> Void = { _ in }, token: String? = nil) -> HTTPUploaderBackend {
        var uploader = HTTPUploader()
        uploader.headers = [.init(name: "Authorization", value: "Bearer {token}")]
        uploader.url = "{json:data.url}"
        uploader.deletionURL = "{json:delete}"
        uploader.thumbnailURL = "{json:data.thumb}"
        change(&uploader)
        let config = DestinationConfig(
            name: "Uploader", preset: .customHTTP, endpoint: base + path, region: "", bucket: "",
            publicBaseURL: "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false,
            httpUploader: uploader
        )
        return HTTPUploaderBackend(config: config, credentials: StorageCredentials(accessKeyId: "", secretAccessKey: token ?? self.token, sessionToken: nil))
    }

    private func file(_ name: String, bytes: Int = 4096) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data((0..<bytes).map { UInt8($0 % 251) }).write(to: url)
        return url
    }

    private func get(_ url: URL) async throws -> (Data, Int) {
        let (data, response) = try await URLSession.shared.data(from: url)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func testMultipartUploadLinkFieldsAndDelete() async throws {
        let source = try file("shot 1.png", bytes: 300_000)
        let uploader = backend("/upload?src={basename}") {
            $0.formFields = [.init(name: "album", value: "demo"), .init(name: "name", value: "{filename}")]
        }
        let progress = ProgressLog()
        let result = try await uploader.upload(fileURL: source, objectKey: "2026/shot 1.png", contentType: "image/png", onlyIfNew: false) { progress.values.append($0) }
        XCTAssertTrue(result.publicURL.absoluteString.hasPrefix(base + "/f/"))
        XCTAssertNotNil(result.deletionURL)
        XCTAssertEqual(result.thumbnailURL?.absoluteString, result.publicURL.absoluteString + "?thumb=1")
        let last = await MainActor.run { progress.values.last }
        XCTAssertEqual(last, 1)
        let (data, status) = try await get(result.publicURL)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(data, try Data(contentsOf: source))

        try await uploader.delete(deletionURL: XCTUnwrap(result.deletionURL))
        let (_, after) = try await get(result.publicURL)
        XCTAssertEqual(after, 404)
        // Deleting again: 404 counts as done.
        try await uploader.delete(deletionURL: XCTUnwrap(result.deletionURL))
    }

    func testFormFieldsQueryAndFilenameReachTheServer() async throws {
        let source = try file("a.txt", bytes: 10)
        let uploader = backend("/upload?src={basename}") {
            $0.formFields = [.init(name: "album", value: "demo"), .init(name: "name", value: "{filename}")]
            $0.query = [.init(name: "ext", value: "{ext}")]
            // The whole answer, to look at what the server got.
            $0.url = "{json:data.url}#{json:fields.album}/{json:fields.name}/{json:query.src}/{json:query.ext}/{json:data.mime}"
        }
        let result = try await uploader.upload(fileURL: source, objectKey: "x/a.txt", contentType: "text/plain", onlyIfNew: false, progress: nil)
        XCTAssertEqual(result.publicURL.fragment, "demo/a.txt/a/txt/text/plain")
    }

    func testBinaryPutWithTextAnswer() async throws {
        let source = try file("clip.mov", bytes: 2000)
        let uploader = backend("/raw/{filename}") {
            $0.method = "PUT"
            $0.body = .binary
            $0.url = ""
            $0.deletionURL = nil
            $0.thumbnailURL = nil
        }
        let result = try await uploader.upload(fileURL: source, objectKey: "clip.mov", contentType: "video/quicktime", onlyIfNew: false, progress: nil)
        XCTAssertTrue(result.publicURL.absoluteString.hasSuffix(".mov"))
        XCTAssertNil(result.deletionURL)
        let (data, _) = try await get(result.publicURL)
        XCTAssertEqual(data.count, 2000)
    }

    func testXMLAndHeaderAnswers() async throws {
        let source = try file("p.jpg", bytes: 100)
        let xml = backend("/xml") {
            $0.url = "{xml:/rsp/image/url}"
            $0.deletionURL = "{xml://delete}"
            $0.thumbnailURL = nil
        }
        let fromXML = try await xml.upload(fileURL: source, objectKey: "p.jpg", contentType: "image/jpeg", onlyIfNew: false, progress: nil)
        XCTAssertTrue(fromXML.publicURL.absoluteString.hasPrefix(base + "/f/"))
        XCTAssertNotNil(fromXML.deletionURL)

        let header = backend("/header") {
            $0.url = "{header:location}"
            $0.deletionURL = "{header:X-Delete}"
            $0.deleteMethod = "DELETE"
            $0.thumbnailURL = nil
        }
        let fromHeader = try await header.upload(fileURL: source, objectKey: "p.jpg", contentType: "image/jpeg", onlyIfNew: false, progress: nil)
        try await header.delete(deletionURL: XCTUnwrap(fromHeader.deletionURL))
        let (_, status) = try await get(fromHeader.publicURL)
        XCTAssertEqual(status, 404)
    }

    func testFailures() async throws {
        let source = try file("f.png", bytes: 10)
        // A wrong token.
        do {
            _ = try await backend("/upload", token: "wrong").upload(fileURL: source, objectKey: "f.png", contentType: "image/png", onlyIfNew: false, progress: nil)
            XCTFail("uploaded with a wrong token")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("401"), error.localizedDescription)
        }
        // The server's own message.
        do {
            _ = try await backend("/fail") { $0.errorMessage = "{json:error}" }.upload(fileURL: source, objectKey: "f.png", contentType: "image/png", onlyIfNew: false, progress: nil)
            XCTFail("a 400 passed")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("quota exceeded"), error.localizedDescription)
        }
        // A redirect isn't followed.
        do {
            _ = try await backend("/redirect").upload(fileURL: source, objectKey: "f.png", contentType: "image/png", onlyIfNew: false, progress: nil)
            XCTFail("a redirect was followed")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("/upload"), error.localizedDescription)
        }
        // An answer without a link.
        do {
            _ = try await backend("/upload") { $0.url = "{json:nothing.here}" }.upload(fileURL: source, objectKey: "f.png", contentType: "image/png", onlyIfNew: false, progress: nil)
            XCTFail("no link passed")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("link"), error.localizedDescription)
        }
    }

    func testConnectionUploadsAndDeletesTheTestFile() async throws {
        let result = try await backend("/upload").testConnection()
        XCTAssertTrue(result.writable)
        XCTAssertEqual(result.publicLink, .reachable)
        XCTAssertFalse(result.testFileStays)
        if let serverDir {
            let left = try FileManager.default.contentsOfDirectory(atPath: serverDir.path)
            XCTAssertFalse(left.contains { $0.hasSuffix(".png") && result.uploadedLink?.lastPathComponent == $0 })
        }
    }

    func testKeyOperationsAreRefused() async throws {
        let uploader = backend("/upload")
        await XCTAssertThrowsErrorAsync(try await uploader.objectExists(key: "a"))
        await XCTAssertThrowsErrorAsync(try await uploader.delete(objectKey: "a"))
        XCTAssertNil(uploader.publicURL(for: "a"))
        XCTAssertFalse(uploader.config.capabilities.keys)
        XCTAssertFalse(uploader.config.usesTrash)
    }
}

@MainActor
private final class ProgressLog {
    var values: [Double] = []
}

private func XCTAssertThrowsErrorAsync<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("didn't throw", file: file, line: line)
    } catch {}
}
