import XCTest

/// The shared parts of docs/more-destinations.md: presets and kinds, the
/// capabilities, destinations.json round trips (and unknown presets kept
/// raw), QR transfer format 4, and the upload provider list (Imgur).
final class MoreDestinationsTests: XCTestCase {
    private static func config(_ preset: ProviderPreset, endpoint: String = "files.example.com", bucket: String = "", publicBaseURL: String = "https://files.example.com") -> DestinationConfig {
        DestinationConfig(
            id: UUID(), name: preset.displayName, preset: preset, accountID: nil, endpoint: endpoint, region: "", bucket: bucket,
            publicBaseURL: publicBaseURL, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false
        )
    }

    // MARK: - Presets and kinds

    func testPresetsAndKinds() {
        let kinds: [ProviderPreset: StorageKind] = [
            .ftp: .ftp, .ftps: .ftp, .scp: .scp, .nextcloud: .webdav, .github: .github,
            .immich: .immich, .pcloud: .pcloud, .localFolder: .local, .customHTTP: .http,
        ]
        for (preset, kind) in kinds { XCTAssertEqual(preset.kind, kind, preset.rawValue) }
        XCTAssertEqual(ProviderPreset(rawValue: "localFolder"), .localFolder)
        XCTAssertEqual(StorageKind.local.rawValue, "local")
        XCTAssertFalse(ProviderPreset.localFolder.travels)
        XCTAssertTrue(ProviderPreset.immich.travels)
        XCTAssertFalse(ProviderPreset.pcloud.requiresPublicBaseURL)
        XCTAssertTrue(ProviderPreset.ftp.requiresPublicBaseURL)
        XCTAssertTrue(ProviderPreset.addable.contains(.ftps) && ProviderPreset.addable.contains(.scp))
        XCTAssertTrue(ProviderPreset.addable.contains(.github))
    }

    func testCapabilities() {
        let ftp = Self.config(.ftps).capabilities
        XCTAssertTrue(ftp.keys && ftp.exists && ftp.keyLinks && ftp.list && ftp.copy && ftp.rename && ftp.sharePages && ftp.bucketThumbnails)
        XCTAssertFalse(ftp.conditionalWrites || ftp.multipart || ftp.temporaryLinks || ftp.expiryRules || ftp.fileRequests)

        var scp = Self.config(.scp)
        XCTAssertFalse(scp.capabilities.exists)
        XCTAssertFalse(scp.capabilities.delete)
        XCTAssertFalse(scp.capabilities.list)
        XCTAssertTrue(scp.capabilities.keyLinks)
        scp.scpCommands = true
        XCTAssertTrue(scp.capabilities.exists && scp.capabilities.delete)
        XCTAssertFalse(scp.capabilities.list || scp.capabilities.rename)

        XCTAssertTrue(Self.config(.webdav).capabilities.keyLinks)
        XCTAssertTrue(Self.config(.customHTTP).capabilities.delete)
        XCTAssertFalse(Self.config(.customHTTP).capabilities.keyLinks)
        // A share that follows its file would keep a deleted file public.
        var nextcloud = Self.config(.nextcloud, publicBaseURL: "")
        nextcloud.nextcloud = NextcloudSettings(server: "https://cloud.example.com", userId: "me")
        XCTAssertFalse(nextcloud.usesTrash)
        XCTAssertTrue(Self.config(.ftp).usesTrash)
        XCTAssertFalse(Self.config(.immich).usesTrash)
    }

    func testTheFactoryMakesEachKindsBackend() {
        let credentials = StorageCredentials(accessKeyId: "u", secretAccessKey: "p", sessionToken: nil)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.ftp), credentials: credentials) is FTPBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.ftps), credentials: credentials) is FTPBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.scp), credentials: credentials) is SCPBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.nextcloud), credentials: credentials) is NextcloudBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.webdav), credentials: credentials) is WebDAVBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.github), credentials: credentials) is GitHubBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.immich), credentials: credentials) is ImmichBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.pcloud), credentials: credentials) is PCloudBackend)
        XCTAssertTrue(StorageBackends.make(config: Self.config(.localFolder), credentials: credentials) is LocalFolderBackend)
    }

    // MARK: - destinations.json

    func testNewFieldsRoundTripThroughDestinationsJSON() throws {
        var ftps = Self.config(.ftps)
        ftps.ftpsMode = .implicit
        ftps.tlsCertFingerprint = "SHA256:abc"
        var scp = Self.config(.scp)
        scp.scpCommands = true
        var nextcloud = Self.config(.nextcloud, publicBaseURL: "")
        nextcloud.nextcloud = NextcloudSettings(server: "https://cloud.example.com", userId: "me", folder: "Shots", links: .download)
        var github = Self.config(.github, endpoint: GitHubLinks.apiBase, bucket: "octo/pics")
        github.githubBranch = "gh-pages"
        var immich = Self.config(.immich, publicBaseURL: "")
        immich.immichLinks = .original
        var local = Self.config(.localFolder, endpoint: "/Users/me/Sites", publicBaseURL: "")
        local.folderBookmark = "Ym9va21hcms="
        var imgur = Self.config(.customHTTP, publicBaseURL: "")
        imgur.httpUploader = HTTPUploader()
        imgur.uploadProvider = "imgur"
        let all = [ftps, scp, nextcloud, github, immich, local, imgur, Self.config(.pcloud, publicBaseURL: "")]

        let data = try XCTUnwrap(DestinationsFile.encode(.init(destinations: all, defaultID: nil)))
        let decoded = try XCTUnwrap(DestinationsFile.decode(data))
        XCTAssertEqual(decoded.destinations, all)
        XCTAssertTrue(decoded.unreadable.isEmpty)
    }

    func testAnUnknownPresetAndUnknownFieldsAreKept() throws {
        let json = """
        {"destinations":[
          {"id":"\(UUID().uuidString)","name":"Box","preset":"box","endpoint":"","region":"","bucket":"","publicBaseURL":"","objectPathTemplate":"x","forcePathStyle":false,"boxFolder":"7"},
          {"id":"\(UUID().uuidString)","name":"N","preset":"nextcloud","endpoint":"https://c/remote.php/dav/files/u/A","region":"","bucket":"","publicBaseURL":"","objectPathTemplate":"x","forcePathStyle":false,"nextcloud":{"server":"https://c","userId":"u","folder":"A","links":"somethingNew"}}
        ]}
        """
        let contents = try XCTUnwrap(DestinationsFile.decode(Data(json.utf8)))
        XCTAssertEqual(contents.unreadable.count, 1)
        XCTAssertEqual((contents.unreadable.first as? [String: Any])?["boxFolder"] as? String, "7")
        // A link style this version doesn't know reads as the default.
        XCTAssertEqual(contents.destinations.first?.nextcloud?.links, .page)
        let written = try XCTUnwrap(DestinationsFile.encode(contents))
        let again = try XCTUnwrap(DestinationsFile.decode(written))
        XCTAssertEqual((again.unreadable.first as? [String: Any])?["preset"] as? String, "box")
    }

    // MARK: - QR transfer

    private func roundTrip(_ config: DestinationConfig, credentials: StorageCredentials) throws -> (version: Int, payload: DestinationTransfer.Payload) {
        let plaintext = try DestinationTransfer.encodePayload(.init(destination: config, credentials: credentials, customTemplate: nil))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        return (root["v"] as? Int ?? 0, try DestinationTransfer.decodePayload(plaintext))
    }

    func testFormat4CarriesTheNewPresets() throws {
        var nextcloud = Self.config(.nextcloud, endpoint: "https://cloud.example.com/remote.php/dav/files/me/A", publicBaseURL: "")
        nextcloud.nextcloud = NextcloudSettings(server: "https://cloud.example.com", userId: "me", folder: "A", links: .download)
        let (version, payload) = try roundTrip(nextcloud, credentials: .init(accessKeyId: "me", secretAccessKey: "app", sessionToken: nil))
        XCTAssertEqual(version, 4)
        XCTAssertEqual(payload.destination.nextcloud, nextcloud.nextcloud)
        XCTAssertEqual(payload.destination.publicBaseURL, "")

        var github = Self.config(.github, endpoint: GitHubLinks.apiBase, bucket: "octo/pics", publicBaseURL: "https://cdn.jsdelivr.net/gh/octo/pics@main")
        github.githubBranch = "main"
        let gh = try roundTrip(github, credentials: .init(accessKeyId: "", secretAccessKey: "ghp", sessionToken: nil))
        XCTAssertEqual(gh.version, 4)
        XCTAssertEqual(gh.payload.destination.githubBranch, "main")
        XCTAssertEqual(gh.payload.destination.bucket, "octo/pics")
        XCTAssertEqual(gh.payload.credentials.secretAccessKey, "ghp")

        var ftps = Self.config(.ftps)
        ftps.ftpsMode = .implicit
        ftps.tlsCertFingerprint = "SHA256:xyz"
        let ftp = try roundTrip(ftps, credentials: .init(accessKeyId: "u", secretAccessKey: "p", sessionToken: nil))
        XCTAssertEqual(ftp.payload.destination.ftpsMode, .implicit)
        XCTAssertEqual(ftp.payload.destination.tlsCertFingerprint, "SHA256:xyz")

        var immich = Self.config(.immich, endpoint: "https://photos.example.com", publicBaseURL: "")
        immich.immichLinks = .original
        let im = try roundTrip(immich, credentials: .init(accessKeyId: "", secretAccessKey: "key", sessionToken: nil))
        XCTAssertEqual(im.payload.destination.immichLinks, .original)

        var scp = Self.config(.scp)
        scp.scpCommands = false
        XCTAssertEqual(try roundTrip(scp, credentials: .init(accessKeyId: "u", secretAccessKey: "p", sessionToken: nil)).payload.destination.scpCommands, false)

        let pcloud = Self.config(.pcloud, endpoint: "eapi.pcloud.com", bucket: "/Aktar", publicBaseURL: "")
        XCTAssertEqual(try roundTrip(pcloud, credentials: .init(accessKeyId: "", secretAccessKey: "t", sessionToken: nil)).payload.destination.endpoint, "eapi.pcloud.com")

        // The envelope's first byte says 4 too.
        let link = try DestinationTransfer.seal(.init(destination: github, credentials: .init(accessKeyId: "", secretAccessKey: "ghp", sessionToken: nil), customTemplate: nil), code: DestinationTransfer.generateCode())
        XCTAssertEqual(try DestinationTransfer.envelope(from: link).first, 4)
    }

    func testOlderFormatsStayAndImgurIsAVersion3Uploader() throws {
        XCTAssertEqual(DestinationTransfer.formatVersion(for: Self.config(.amazonS3)), 1)
        XCTAssertEqual(DestinationTransfer.formatVersion(for: Self.config(.webdav)), 2)
        let imgur = try XCTUnwrap(UploadProviders.imgur).config()
        XCTAssertEqual(DestinationTransfer.formatVersion(for: imgur), 3)
        let (version, payload) = try roundTrip(imgur, credentials: .init(accessKeyId: "", secretAccessKey: "client-id", sessionToken: nil))
        XCTAssertEqual(version, 3)
        XCTAssertEqual(payload.destination.uploadProvider, "imgur")
        XCTAssertEqual(payload.destination.httpUploader, imgur.httpUploader)
    }

    func testAFolderNeverTravels() throws {
        let local = Self.config(.localFolder, endpoint: "/Users/me/Sites", publicBaseURL: "")
        XCTAssertThrowsError(try DestinationTransfer.encodePayload(.init(destination: local, credentials: .init(accessKeyId: "", secretAccessKey: "", sessionToken: nil), customTemplate: nil))) { error in
            XCTAssertEqual(error as? DestinationTransferError, .staysOnThisComputer)
        }
        // One sent by another app anyway is refused.
        let json = """
        {"v":4,"destination":{"id":"\(UUID().uuidString)","name":"F","preset":"localFolder","endpoint":"/x","publicBaseURL":"","objectPathTemplate":"x"},"credentials":{"accessKeyId":"","secretAccessKey":""}}
        """
        XCTAssertThrowsError(try DestinationTransfer.decodePayload(Data(json.utf8))) { error in
            XCTAssertEqual(error as? DestinationTransferError, .staysOnThisComputer)
        }
        // An unknown preset in format 4, and a newer format.
        let unknown = json.replacingOccurrences(of: "localFolder", with: "dropbox")
        XCTAssertThrowsError(try DestinationTransfer.decodePayload(Data(unknown.utf8)))
        let newer = json.replacingOccurrences(of: "\"v\":4", with: "\"v\":5")
        XCTAssertThrowsError(try DestinationTransfer.decodePayload(Data(newer.utf8))) { error in
            XCTAssertEqual(error as? DestinationTransferError, .newerVersion)
        }
    }

    func testANextcloudWithoutItsServerIsRefused() throws {
        let json = """
        {"v":4,"destination":{"id":"\(UUID().uuidString)","name":"N","preset":"nextcloud","endpoint":"https://c/remote.php/dav/files/u","publicBaseURL":"","objectPathTemplate":"x"},"credentials":{"accessKeyId":"u","secretAccessKey":"p"}}
        """
        XCTAssertThrowsError(try DestinationTransfer.decodePayload(Data(json.utf8)))
    }

    // MARK: - Upload providers

    func testTheBundledProviderList() throws {
        let imgur = try XCTUnwrap(UploadProviders.imgur)
        XCTAssertEqual(imgur.endpoint, "https://api.imgur.com/3/image")
        XCTAssertEqual(imgur.httpUploader.fileField, "image")
        XCTAssertEqual(imgur.httpUploader.headers, [.init(name: "Authorization", value: "Client-ID {token}")])
        XCTAssertEqual(imgur.httpUploader.url, "{json:data.link}")
        XCTAssertEqual(imgur.httpUploader.deletionURL, "https://api.imgur.com/3/image/{json:data.deletehash}")
        XCTAssertEqual(imgur.httpUploader.deleteMethod, "DELETE")
        XCTAssertNil(imgur.httpUploader.problem())
        XCTAssertNil(imgur.httpUploader.endpointProblem(imgur.endpoint))
        XCTAssertEqual(imgur.token?.label, "Client ID")
        XCTAssertTrue(imgur.accepts(contentType: "image/png"))
        XCTAssertTrue(imgur.accepts(contentType: "image/jpeg; charset=binary"))
        XCTAssertFalse(imgur.accepts(contentType: "video/mp4"))
        XCTAssertEqual(imgur.problem(contentType: "application/pdf", size: 1), "Imgur takes only images.")
        XCTAssertEqual(imgur.config().providerDisplayName, "Imgur")
        // A newer schema gives nothing rather than something wrong.
        XCTAssertTrue(UploadProviders.decode(Data(#"{"schemaVersion":2,"providers":[]}"#.utf8)).isEmpty)
    }

    func testImgurRefusesAnythingButImagesBeforeSending() async throws {
        let config = try XCTUnwrap(UploadProviders.imgur).config()
        let backend = HTTPUploaderBackend(config: config, credentials: .init(accessKeyId: "", secretAccessKey: "cid", sessionToken: nil))
        let file = try makeTempFile(named: "a.pdf", contents: Data("%PDF".utf8))
        do {
            _ = try await backend.upload(fileURL: file, objectKey: "a.pdf", contentType: "application/pdf", onlyIfNew: false, progress: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Imgur takes only images.")
        }
    }

    func testAnImgurAnswerGivesTheLinkAndDeletionLink() throws {
        let imgur = try XCTUnwrap(UploadProviders.imgur)
        let answer = UploaderTemplate.Answer(
            body: Data(#"{"data":{"id":"abc","link":"https://i.imgur.com/abc.png","deletehash":"DH1"},"success":true,"status":200}"#.utf8),
            headers: [:], url: nil, filename: "a.png"
        )
        let result = try HTTPUploaderBackend.result(answer: answer, definition: imgur.httpUploader, byteSize: 3)
        XCTAssertEqual(result.publicURL.absoluteString, "https://i.imgur.com/abc.png")
        XCTAssertEqual(result.deletionURL?.absoluteString, "https://api.imgur.com/3/image/DH1")
        // The Client-ID header goes with the request.
        let request = try HTTPUploaderBackend.request(method: "POST", endpoint: imgur.endpoint, query: [], headers: imgur.httpUploader.headers, token: "cid", file: nil)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Client-ID cid")
    }

    // MARK: - Local API capabilities

    /// `GET /v1/destinations` reports each destination's capabilities with
    /// what its settings change.
    func testLocalAPICapabilities() throws {
        func json(_ config: DestinationConfig) throws -> [String: Bool] {
            let data = try JSONEncoder().encode(DestinationCapabilitiesDTO(config))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Bool])
        }
        let fields: Set = ["keys", "list", "copy", "rename", "temporaryLinks", "expiryRules", "fileRequests", "sharePages", "keyLinks", "exists", "delete"]

        let r2 = try json(Self.config(.cloudflareR2))
        XCTAssertEqual(Set(r2.keys), fields)
        XCTAssertEqual(r2.filter(\.value).count, 10)
        XCTAssertEqual(r2["rename"], false)

        let sftp = try json(Self.config(.sftp))
        XCTAssertEqual(sftp["rename"], true)
        XCTAssertEqual(sftp["temporaryLinks"], false)
        XCTAssertEqual(sftp["delete"], true)

        // A custom uploader deletes only through a deletion link.
        var http = Self.config(.customHTTP, publicBaseURL: "")
        http.httpUploader = HTTPUploader()
        XCTAssertEqual(try json(http), Dictionary(uniqueKeysWithValues: fields.map { ($0, false) }))
        http.httpUploader?.deletionURL = "{json:delete}"
        XCTAssertEqual(try json(http)["delete"], true)

        let immich = try json(Self.config(.immich, publicBaseURL: ""))
        XCTAssertEqual(immich["keys"], false)
        XCTAssertEqual(immich["delete"], true)

        // SCP asks and deletes only with shell commands.
        var scp = Self.config(.scp)
        XCTAssertEqual(try json(scp)["delete"], false)
        XCTAssertEqual(try json(scp)["exists"], false)
        scp.scpCommands = true
        XCTAssertEqual(try json(scp)["delete"], true)
        XCTAssertEqual(try json(scp)["exists"], true)

        // A folder's links come from the key only with a Public Base URL.
        XCTAssertEqual(try json(Self.config(.localFolder, endpoint: "/tmp", publicBaseURL: ""))["keyLinks"], false)
        XCTAssertEqual(try json(Self.config(.localFolder, endpoint: "/tmp"))["keyLinks"], true)
        XCTAssertEqual(try json(Self.config(.pcloud))["keyLinks"], false)
    }
}
