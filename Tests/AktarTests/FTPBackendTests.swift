import XCTest

/// FTP, FTPS and SCP without a server (docs/more-destinations.md): what the
/// app hands the Rust core, how the core's errors are worded, the
/// certificate question, and what SCP refuses before connecting. The
/// protocols themselves are tested in the core and by FTPIntegrationTests.
final class FTPBackendTests: XCTestCase {
    private static func config(_ preset: ProviderPreset, endpoint: String = "ftp.example.com", folder: String = "/public_html/files") -> DestinationConfig {
        DestinationConfig(
            name: preset.displayName, preset: preset, accountID: nil, endpoint: endpoint, region: "", bucket: folder,
            publicBaseURL: "https://example.com/files", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
    }

    private static let credentials = StorageCredentials(accessKeyId: "me", secretAccessKey: "pw", sessionToken: nil)

    func testTheCoresConfig() {
        let plain = FTPBackend(config: Self.config(.ftp), credentials: Self.credentials)
        XCTAssertEqual(plain.tlsMode, .none)
        XCTAssertEqual(plain.ftpConfig.endpoint, "ftp.example.com")
        XCTAssertEqual(plain.ftpConfig.folder, "/public_html/files")
        XCTAssertEqual(plain.ftpConfig.user, "me")
        XCTAssertEqual(plain.ftpConfig.secret, "pw")
        XCTAssertNil(plain.ftpConfig.certFingerprint)

        var ftps = Self.config(.ftps)
        XCTAssertEqual(FTPBackend(config: ftps, credentials: Self.credentials).tlsMode, .explicit)
        ftps.ftpsMode = .implicit
        let fingerprint = "SHA256:" + Data(repeating: 7, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        ftps.tlsCertFingerprint = fingerprint
        let implicit = FTPBackend(config: ftps, credentials: Self.credentials)
        XCTAssertEqual(implicit.tlsMode, .implicit)
        XCTAssertEqual(implicit.ftpConfig.certFingerprint, ftpNormalizeFingerprint(fingerprint: fingerprint))
        XCTAssertNotNil(implicit.ftpConfig.certFingerprint)
    }

    func testServerAddresses() {
        for good in ["ftp.example.com", "ftp.example.com:2121", "127.0.0.1:21", "[::1]:21"] {
            XCTAssertNil(FTPBackend.problem(withEndpoint: good, tls: .none), good)
        }
        for bad in ["", "   ", "ftp.example.com:99999"] {
            XCTAssertNotNil(FTPBackend.problem(withEndpoint: bad, tls: .none), bad)
        }
    }

    func testErrorsInTheAppsWords() {
        func text(_ error: FtpError) -> String {
            FTPBackend.appError(error, server: "ftp.example.com").localizedDescription
        }
        XCTAssertEqual(text(.AuthFailed), "Could not sign in. Check your user name and password.")
        XCTAssertTrue(text(.TooManyConnections).contains("Too many connections to this server."))
        XCTAssertEqual(text(.NoTls), "This server doesn\u{2019}t offer FTPS. Use FTP, or turn on TLS on the server.")
        XCTAssertEqual(text(.CertificateUntrusted(seen: "SHA256:x", issue: .unknownIssuer)), "The server\u{2019}s certificate isn\u{2019}t trusted. Run Test Connection to review it.")
        XCTAssertTrue(text(.CertificateChanged(stored: "SHA256:a", seen: "SHA256:b", issue: .expired)).contains("SHA256:b"))
        XCTAssertEqual(text(.FolderNotFound(path: "/files")), "Folder not found on the server (/files). Check the Folder.")
        XCTAssertTrue(text(.DataConnection(announced: "10.0.0.1:30000", used: "1.2.3.4:30000")).contains("passive mode"))
        XCTAssertTrue(text(.Refused(host: "ftp.example.com")).contains("refused the connection"))
        XCTAssertTrue(text(.ServerAnswered(code: 553, message: "Bad name")).contains("553 Bad name"))
        XCTAssertEqual(text(.OutOfSpace), StorageError.outOfSpace.localizedDescription)
        XCTAssertTrue(FTPBackend.appError(FtpError.Cancelled, server: "x") is CancellationError)
        guard case StorageError.alreadyExists? = FTPBackend.appError(FtpError.AlreadyExists, server: "x") as? StorageError else {
            return XCTFail("alreadyExists")
        }
        XCTAssertTrue(FTPBackend.passiveLine(announced: "10.0.0.1:30000", used: "1.2.3.4:30000").contains("10.0.0.1:30000"))
    }

    func testTheCertificateQuestion() {
        let untrusted = FTPCertificateQuestion(FtpError.CertificateUntrusted(seen: "SHA256:new", issue: .wrongName))
        XCTAssertEqual(untrusted?.seen, "SHA256:new")
        XCTAssertNil(untrusted?.stored)
        XCTAssertEqual(untrusted?.reason, "It was made for another server name.")
        XCTAssertTrue(untrusted?.localizedDescription.contains("Trust it?") ?? false)
        let changed = FTPCertificateQuestion(FtpError.CertificateChanged(stored: "SHA256:old", seen: "SHA256:new", issue: .other(message: "odd")))
        XCTAssertEqual(changed?.stored, "SHA256:old")
        XCTAssertEqual(changed?.reason, "odd")
        XCTAssertNil(FTPCertificateQuestion(FtpError.AuthFailed))
    }

    func testSCPRefusesWhatItCantDo() async throws {
        var config = Self.config(.scp, endpoint: "nas.local", folder: "/volume1/web")
        let scp = SCPBackend(config: config, credentials: Self.credentials)
        XCTAssertFalse(scp.runsCommands)
        do {
            _ = try await scp.list(prefix: "", continuationToken: nil)
            XCTFail("expected unsupported")
        } catch {}
        let file = try makeTempFile(named: "a.png", contents: Data("x".utf8))
        for key in ["a\nb.png", "../a.png", "a//b.png"] {
            do {
                _ = try await scp.upload(fileURL: file, objectKey: key, contentType: "image/png", onlyIfNew: false, progress: nil)
                XCTFail(key)
            } catch {
                XCTAssertEqual(error.localizedDescription, REST.unsafeKey.localizedDescription, key)
            }
        }
        config.scpCommands = true
        XCTAssertTrue(SCPBackend(config: config, credentials: Self.credentials).runsCommands)
        XCTAssertEqual(scpShellQuote(text: "it's"), "'it'\\''s'")
    }

    func testSCPErrorsInTheAppsWords() {
        func text(_ error: SftpError) -> String {
            SFTPBackend.appError(error, server: "nas.local").localizedDescription
        }
        XCTAssertEqual(text(.NoScp), "The server has no scp. Use SFTP.")
        XCTAssertTrue(text(.ScpFolderRefused(message: "x")).contains("Windows server"))
        XCTAssertEqual(text(.ScpAnswered(message: "No such file")), "The server answered: No such file")
        XCTAssertTrue(text(.NoCommands).contains("still on the server"))
    }
}
