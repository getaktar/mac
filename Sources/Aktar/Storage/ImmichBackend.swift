import Foundation

/// Immich (docs/more-destinations.md, "Immich"): photos and videos go into
/// a self-hosted Immich library, and each gets a shared link. Like a custom
/// uploader, the server names the file and there's nothing to address by
/// key: an upload is deleted through the ids it kept (`UploadRemote`), and
/// everything by key throws `StorageError.unsupported`.
final class ImmichBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    private let apiKey: String
    private let session: URLSession
    private let retryDelays: [Double]

    /// What Aktar needs the API key to allow.
    static let permissions = ["asset.upload", "asset.delete", "asset.share", "sharedLink.create", "sharedLink.delete"]

    /// The image and video types Immich takes, by extension.
    static let mediaExtensions: Set<String> = [
        // Images
        "3fr", "ari", "arw", "avif", "bmp", "cap", "cin", "cr2", "cr3", "crw", "dcr", "dng", "erf", "fff", "gif", "heic", "heif",
        "hif", "iiq", "insp", "jp2", "jpe", "jpeg", "jpg", "jxl", "k25", "kdc", "mrw", "nef", "nrw", "orf", "ori", "pef", "png",
        "psd", "raf", "raw", "rw2", "rwl", "sr2", "srf", "srw", "svg", "tif", "tiff", "webp", "x3f",
        // Videos
        "3gp", "3gpp", "avi", "flv", "insv", "m2t", "m2ts", "m4v", "mkv", "mov", "mp4", "mpe", "mpeg", "mpg", "mts", "mxf", "vob", "webm", "wmv",
    ]

    init(config: DestinationConfig, credentials: StorageCredentials, session: URLSession = REST.sharedSession, retryDelays: [Double] = S3Provider.retryDelays) {
        self.config = config
        apiKey = credentials.secretAccessKey
        self.session = session
        self.retryDelays = retryDelays
    }

    static func accepts(filename: String) -> Bool {
        mediaExtensions.contains((filename as NSString).pathExtension.lowercased())
    }

    static var onlyMedia: StorageError {
        .unknown(String(localized: "Immich takes only photos and videos."))
    }

    /// The server without `/api` or a trailing slash.
    var server: String {
        var base = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty, !base.contains("://") { base = "https://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        if base.lowercased().hasSuffix("/api") { base.removeLast(4) }
        return base
    }

    /// Where shared links point: the Public Base URL (Immich's External
    /// Domain), else the server.
    var linkBase: String {
        var base = config.publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { return server }
        if !base.contains("://") { base = "https://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    // MARK: - Test Connection

    /// Ping, the key's permissions, the version (and External Domain),
    /// then a test upload, its shared link, a link check and both deleted
    /// (the test asset goes to Immich's trash).
    func testConnection() async throws -> ConnectionResult {
        let (pingData, pingResponse) = try await call("GET", "/api/server/ping", authenticated: false)
        guard pingResponse.statusCode == 200, REST.object(pingData).flatMap({ REST.string($0["res"]) }) == "pong" else {
            throw StorageError.unknown(String(localized: "This doesn\u{2019}t look like an Immich server."))
        }
        let (keyData, keyResponse) = try await call("GET", "/api/api-keys/me")
        try check(keyResponse, data: keyData)
        let granted = Set((REST.object(keyData)?["permissions"] as? [Any] ?? []).compactMap { REST.string($0) })
        let missing = Self.missingPermissions(granted)
        if !missing.isEmpty {
            let list = ListFormatter.localizedString(byJoining: missing)
            throw StorageError.unknown(String(localized: "The API key is missing these permissions: \(list)."))
        }
        var notes: [String] = []
        let (aboutData, aboutResponse) = try await call("GET", "/api/server/about")
        if aboutResponse.statusCode == 200, let version = REST.object(aboutData).flatMap({ REST.string($0["version"]) }) {
            notes.append("Immich \(version)")
        }
        var discovered = ConnectionDiscoveries()
        // Marked deprecated in 3.4.2; a 404 is fine.
        if let answer = try? await call("GET", "/api/server/config"), answer.1.statusCode == 200,
           let domain = REST.object(answer.0).flatMap({ REST.string($0["externalDomain"]) }), !domain.isEmpty {
            discovered.immichExternalDomain = domain
        }

        var tested = config
        if tested.publicBaseURL.trimmingCharacters(in: .whitespaces).isEmpty, let domain = discovered.immichExternalDomain {
            tested.publicBaseURL = domain
        }
        let backend = ImmichBackend(config: tested, credentials: StorageCredentials(accessKeyId: "", secretAccessKey: apiKey, sessionToken: nil), session: session, retryDelays: retryDelays)
        let file = try REST.testPNG()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let result = try await backend.upload(fileURL: file, objectKey: "aktar-test.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        let publicLink = await REST.probe(result.publicURL)
        try? await backend.deleteUpload(objectKey: result.objectKey, remote: result.remote)
        notes.append(result.remote?.created == true
            ? String(localized: "The test photo went to Immich\u{2019}s trash.")
            : String(localized: "The test photo was already in the library, so only its link was removed."))
        return ConnectionResult(bucketReachable: true, writable: true, publicLink: publicLink, uploadedLink: result.publicURL, notes: notes, discovered: discovered)
    }

    /// The permissions Aktar needs that `granted` lacks; "all" has them all.
    static func missingPermissions(_ granted: Set<String>) -> [String] {
        guard !granted.contains("all") else { return [] }
        return permissions.filter { !granted.contains($0) }
    }

    // MARK: - Uploading

    /// `POST /api/assets` (multipart, streamed from a body file), then a
    /// shared link for its id. A duplicate (200) is the asset the library
    /// already had: it gets a link, and deleting the upload later leaves it.
    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        let filename = (objectKey as NSString).lastPathComponent
        guard Self.accepts(filename: filename) else { throw Self.onlyMedia }
        let size = try S3Provider.fileSize(of: fileURL)
        let dates = Self.fileDates(fileURL)
        let boundary = "aktar-\(UUID().uuidString)"
        let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = folder.appendingPathComponent("body")
        try HTTPUploaderBackend.writeMultipart(
            to: body,
            boundary: boundary,
            fields: Self.uploadFields(filename: filename, created: dates.created, modified: dates.modified, uploadID: UUID()),
            fileField: "assetData",
            filename: filename,
            contentType: contentType,
            fileURL: fileURL
        )
        let bodySize = try S3Provider.fileSize(of: body)
        var request = try request("POST", "/api/assets")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        await progress?(0)
        let reporter = ProgressReporter(total: bodySize, report: progress)
        // Retried too: Immich deduplicates by checksum and answers
        // "duplicate" with the same asset.
        let (data, response) = try await REST.withRetries(delays: retryDelays) {
            reporter.update(part: 0, sent: 0)
            let answer = try await REST.upload(request, fromFile: body, session: session) { sent in reporter.update(part: 0, sent: sent) }
            if let transient = REST.transientIfRetryable(answer.1) { throw transient }
            return answer
        }
        try check(response, data: data)
        guard let asset = Self.asset(from: data) else {
            throw StorageError.unknown(String(localized: "Immich\u{2019}s answer couldn\u{2019}t be read.") + REST.preview(data))
        }
        await progress?(1)
        do {
            let (linkID, link) = try await sharedLink(assetID: asset.id)
            return UploadResult(
                objectKey: filename,
                publicURL: link,
                byteSize: Int(size),
                remote: UploadRemote(id: asset.id, linkId: linkID, created: asset.created)
            )
        } catch {
            // No link, no upload: a new asset goes to Immich's trash again.
            if asset.created { try? await deleteAssets([asset.id]) }
            throw error
        }
    }

    /// The multipart fields besides the file. `deviceAssetId` and
    /// `deviceId` were required up to Immich 2.x; 3.x drops them.
    static func uploadFields(filename: String, created: Date, modified: Date, uploadID: UUID) -> [(String, String)] {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = .current
        return [
            ("deviceAssetId", "aktar-\(uploadID.uuidString)"),
            ("deviceId", "aktar"),
            ("fileCreatedAt", formatter.string(from: created)),
            ("fileModifiedAt", formatter.string(from: modified)),
            ("filename", filename),
        ]
    }

    /// The file's dates; now for a file without them (a clipboard image).
    private static func fileDates(_ url: URL) -> (created: Date, modified: Date) {
        let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let modified = values?.contentModificationDate ?? .now
        return (values?.creationDate ?? modified, modified)
    }

    /// `{ id, status }`: status "created" or "duplicate".
    static func asset(from data: Data) -> (id: String, created: Bool)? {
        guard let object = REST.object(data), let id = REST.string(object["id"]), !id.isEmpty else { return nil }
        return (id, REST.string(object["status"])?.lowercased() != "duplicate")
    }

    /// `POST /api/shared-links` for one asset: its id and the link.
    func sharedLink(assetID: String) async throws -> (id: String, url: URL) {
        let (data, response) = try await call("POST", "/api/shared-links", json: [
            "type": "INDIVIDUAL",
            "assetIds": [assetID],
            "allowDownload": true,
            "showMetadata": false,
        ])
        try check(response, data: data)
        guard let object = REST.object(data), let id = REST.string(object["id"]), let key = REST.string(object["key"]),
              let url = link(assetID: assetID, key: key) else {
            throw StorageError.unknown(String(localized: "Immich\u{2019}s answer couldn\u{2019}t be read.") + REST.preview(data))
        }
        return (id, url)
    }

    /// `<base>/share/<key>` (the page Immich's web app builds), or the
    /// original file with the link's key.
    func link(assetID: String, key: String) -> URL? {
        switch config.immichLinks ?? .page {
        case .page: return URL(string: linkBase + "/share/" + REST.encode(key))
        case .original: return URL(string: linkBase + "/api/assets/" + REST.encode(assetID) + "/original?key=" + REST.encode(key))
        }
    }

    // MARK: - Deleting

    /// The shared link (404 counts as done), then the asset, but only when
    /// this upload made it: `force: false` puts it in Immich's trash, where
    /// it can be restored. A duplicate the library had before stays.
    func deleteUpload(objectKey: String, remote: UploadRemote?) async throws {
        guard let remote else { throw StorageError.unsupported }
        if let linkID = remote.linkId, !linkID.isEmpty {
            let (data, response) = try await call("DELETE", "/api/shared-links/\(REST.encode(linkID))")
            if response.statusCode != 404 { try check(response, data: data) }
        }
        if remote.created == true, let id = remote.id, !id.isEmpty {
            try await deleteAssets([id])
        }
    }

    private func deleteAssets(_ ids: [String]) async throws {
        let (data, response) = try await call("DELETE", "/api/assets", json: ["ids": ids, "force": false])
        if response.statusCode == 404 { return }
        try check(response, data: data)
    }

    // MARK: - What Immich can't do here

    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws { throw StorageError.unsupported }
    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? { throw StorageError.unsupported }
    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool { throw StorageError.unsupported }
    func delete(objectKey: String) async throws { throw StorageError.unsupported }
    func delete(objectKeys: [String]) async throws { throw StorageError.unsupported }
    func objectExists(key: String) async throws -> Bool { throw StorageError.unsupported }
    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? { throw StorageError.unsupported }
    func list(prefix: String, continuationToken: String?) async throws -> BucketListing { throw StorageError.unsupported }
    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing { throw StorageError.unsupported }
    func copy(from sourceKey: String, to destinationKey: String) async throws { throw StorageError.unsupported }
    func move(from sourceKey: String, to destinationKey: String) async throws { throw StorageError.unsupported }
    func createFolder(prefix: String) async throws { throw StorageError.unsupported }
    func publicURL(for objectKey: String) -> URL? { nil }
    func link(for objectKey: String) async throws -> URL { throw StorageError.unsupported }

    // MARK: - Requests

    func request(_ method: String, _ path: String, authenticated: Bool = true) throws -> URLRequest {
        guard let url = URL(string: server + path), let scheme = url.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && Self.isPrivateHost(url)), url.host() != nil else {
            throw StorageError.unknown(String(localized: "Enter your Immich server\u{2019}s address, starting with https://."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated { request.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
        return request
    }

    /// Immich often runs at home without TLS: `http://` is allowed for this
    /// Mac and private network addresses, as in its own apps' setup.
    static func isPrivateHost(_ url: URL) -> Bool {
        let host = (url.host() ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if ["localhost", "127.0.0.1", "::1"].contains(host) || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1]))
    }

    private func call(_ method: String, _ path: String, json: Any? = nil, authenticated: Bool = true) async throws -> (Data, HTTPURLResponse) {
        var request = try request(method, path, authenticated: authenticated)
        if let json {
            request.httpBody = REST.json(json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await REST.withRetries(delays: retryDelays) {
            let answer = try await REST.send(request, session: session)
            if let transient = REST.transientIfRetryable(answer.1) { throw transient }
            return answer
        }
    }

    /// 401 the key, 403 Immich's own message (it names the permission),
    /// 413 the proxy's limit, 400 Immich's message.
    func check(_ response: HTTPURLResponse, data: Data) throws {
        let status = response.statusCode
        if (200..<300).contains(status) { return }
        let message = Self.message(in: data)
        switch status {
        case 401:
            throw StorageError.unknown(String(localized: "The API key is wrong."))
        case 403:
            throw StorageError.unknown(message ?? String(localized: "The API key is missing a permission Aktar needs."))
        case 413:
            throw StorageError.unknown(String(localized: "The file is too large for this server (check the reverse proxy\u{2019}s upload limit)."))
        default:
            throw StorageError.unknown(message ?? String(localized: "Immich answered with HTTP \(status)."))
        }
    }

    /// Immich's `message`, a string or a list of them.
    static func message(in data: Data) -> String? {
        guard let object = REST.object(data) else { return nil }
        if let text = REST.string(object["message"]), !text.isEmpty { return text }
        if let list = object["message"] as? [Any] {
            let joined = list.compactMap { REST.string($0) }.joined(separator: " ")
            return joined.isEmpty ? nil : joined
        }
        return nil
    }
}
