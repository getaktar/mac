import XCTest

/// The FTP backend against real servers: `rclone serve ftp` in plain FTP
/// and in implicit FTPS with a self-signed certificate (the trust on first
/// use path; rclone refuses PROT P, so FTPS transfers are tested in the
/// core against vsftpd), with `rclone serve http` for the public links.
///
/// Runs only with AKTAR_TEST_FTP_ENDPOINT set (TEST_RUNNER_ prefixed for
/// xcodebuild); `scripts/test-ftp.sh` starts the servers and sets
/// everything up. Each test works in a folder of its own.
final class FTPIntegrationTests: XCTestCase {
    private var endpoint = ""
    private var ftpsEndpoint = ""
    private var user = ""
    private var password = ""
    private var publicRoot = ""
    private var folder = ""

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let endpoint = environment["AKTAR_TEST_FTP_ENDPOINT"], let user = environment["AKTAR_TEST_FTP_USER"],
              let password = environment["AKTAR_TEST_FTP_PASSWORD"] else {
            throw XCTSkip("AKTAR_TEST_FTP_ENDPOINT, AKTAR_TEST_FTP_USER and AKTAR_TEST_FTP_PASSWORD aren't set (scripts/test-ftp.sh sets them)")
        }
        self.endpoint = endpoint
        self.user = user
        self.password = password
        ftpsEndpoint = environment["AKTAR_TEST_FTPS_ENDPOINT"] ?? ""
        publicRoot = environment["AKTAR_TEST_FTP_PUBLIC_URL"] ?? ""
        folder = "run-\(UUID().uuidString.prefix(8).lowercased())"
        // Test Connection checks the folder; this test's own is made first.
        var root = backend().config
        root.bucket = ""
        try await FTPBackend(config: root, credentials: StorageCredentials(accessKeyId: user, secretAccessKey: password, sessionToken: nil)).createFolder(prefix: folder + "/")
    }

    private func backend(_ preset: ProviderPreset = .ftp, fingerprint: String? = nil) -> FTPBackend {
        var config = DestinationConfig(
            name: "FTP", preset: preset, accountID: nil, endpoint: preset == .ftps ? ftpsEndpoint : endpoint, region: "",
            bucket: folder, publicBaseURL: publicRoot + "/" + folder, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
        // rclone serve ftp with --cert speaks implicit TLS.
        config.ftpsMode = preset == .ftps ? .implicit : nil
        config.tlsCertFingerprint = fingerprint
        return FTPBackend(config: config, credentials: StorageCredentials(accessKeyId: user, secretAccessKey: password, sessionToken: nil))
    }

    func testPlainFTPEndToEnd() async throws {
        let ftp = backend()
        let result = try await ftp.testConnection()
        XCTAssertTrue(result.writable)
        XCTAssertEqual(result.publicLink, .reachable)
        XCTAssertTrue(result.notes.contains(String(localized: "Not encrypted")))

        let file = try makeTempFile(named: "a b.txt", contents: Data("hello ftp".utf8))
        let upload = try await ftp.upload(fileURL: file, objectKey: "2026/a b.txt", contentType: "text/plain", onlyIfNew: true, progress: nil)
        XCTAssertEqual(upload.byteSize, 9)
        do {
            _ = try await ftp.upload(fileURL: file, objectKey: "2026/a b.txt", contentType: "text/plain", onlyIfNew: true, progress: nil)
            XCTFail("expected alreadyExists")
        } catch StorageError.alreadyExists {}
        let read = try await ftp.getObject(key: "2026/a b.txt", maxBytes: 100)
        XCTAssertEqual(read?.data, Data("hello ftp".utf8))
        let info = try await ftp.objectInfo(key: "2026/a b.txt")
        XCTAssertEqual(info?.size, 9)
        let listing = try await ftp.list(prefix: "2026/", continuationToken: nil)
        XCTAssertEqual(listing.objects.map(\.key), ["2026/a b.txt"])
        try await ftp.move(from: "2026/a b.txt", to: "2027/c.txt")
        let moved = try await ftp.objectExists(key: "2027/c.txt")
        XCTAssertTrue(moved)
        try await ftp.delete(objectKey: "2027/c.txt")
        try await ftp.delete(objectKey: "2027/c.txt")
        let gone = try await ftp.objectExists(key: "2027/c.txt")
        XCTAssertFalse(gone)
    }

    func testWrongPassword() async throws {
        var config = backend().config
        config.endpoint = endpoint
        let wrong = FTPBackend(config: config, credentials: StorageCredentials(accessKeyId: user, secretAccessKey: "nope", sessionToken: nil))
        do {
            _ = try await wrong.testConnection()
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, StorageError.wrongUserNameOrPassword.localizedDescription)
        }
    }

    func testSelfSignedFTPSIsTrustedOnFirstUse() async throws {
        guard !ftpsEndpoint.isEmpty else { throw XCTSkip("no FTPS server") }
        let question: FTPCertificateQuestion
        do {
            _ = try await backend(.ftps).testConnection()
            return XCTFail("expected the trust question")
        } catch let asked as FTPCertificateQuestion {
            question = asked
        }
        XCTAssertTrue(question.seen.hasPrefix("SHA256:"))
        XCTAssertNil(question.stored)

        // An upload never trusts it on its own.
        let file = try makeTempFile(named: "a.txt", contents: Data("x".utf8))
        do {
            _ = try await backend(.ftps).upload(fileURL: file, objectKey: "a.txt", contentType: "text/plain", onlyIfNew: false, progress: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Run Test Connection"), error.localizedDescription)
        }

        // Trusted, the connection gets past the certificate. rclone then
        // refuses PROT P, and Aktar never sends files in clear over FTPS.
        do {
            _ = try await backend(.ftps, fingerprint: question.seen).testConnection()
            XCTFail("expected rclone to refuse PROT P")
        } catch {
            XCTAssertFalse(error is FTPCertificateQuestion)
            XCTAssertEqual(error.localizedDescription, String(localized: "This server doesn\u{2019}t offer FTPS. Use FTP, or turn on TLS on the server."))
        }
    }
}
