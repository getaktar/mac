import Foundation

/// Nextcloud (docs/more-destinations.md, "Nextcloud"): the files go over
/// WebDAV into `<server>/remote.php/dav/files/<userId>/<folder>` (the
/// destination's endpoint, through `WebDAVBackend`), and each file's link
/// is a public share made with the OCS Share API, unless the destination
/// links through its Public Base URL like plain WebDAV.
final class NextcloudBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    private let credentials: StorageCredentials
    private let session: URLSession
    private let retryDelays: [Double]
    /// The files, in the user's folder.
    let dav: WebDAVBackend

    init(config: DestinationConfig, credentials: StorageCredentials, session: URLSession = WebDAVBackend.sharedSession, retryDelays: [Double] = S3Provider.retryDelays) {
        self.config = config
        self.credentials = credentials
        self.session = session
        self.retryDelays = retryDelays
        var davConfig = config
        if let settings = config.nextcloud, !settings.userId.isEmpty {
            davConfig.endpoint = settings.webDAVEndpoint
        }
        dav = WebDAVBackend(config: davConfig, credentials: credentials, session: session)
    }

    var settings: NextcloudSettings {
        config.nextcloud ?? NextcloudSettings(server: "", userId: "", links: .publicBaseURL)
    }

    /// Links are shares, not the Public Base URL + key.
    var sharesLinks: Bool { settings.links != .publicBaseURL }

    // MARK: - Test Connection

    /// status.php (is it Nextcloud, which version), the user id behind the
    /// login, the folder (made when it's missing), then a test upload, its
    /// share and link check, and both deleted again.
    func testConnection() async throws -> ConnectionResult {
        var notes: [String] = []
        let status = try await serverStatus()
        notes.append([status.product, status.version].compactMap { $0 }.joined(separator: " "))
        let userId = try await currentUserId()

        var tested = config
        var testedSettings = settings
        testedSettings.userId = userId
        tested.nextcloud = testedSettings
        tested.endpoint = testedSettings.webDAVEndpoint
        let backend = NextcloudBackend(config: tested, credentials: credentials, session: session, retryDelays: retryDelays)

        if try await backend.dav.endpointExists() == false {
            var rootConfig = tested
            rootConfig.endpoint = testedSettings.webDAVRoot
            let root = WebDAVBackend(config: rootConfig, credentials: credentials, session: session)
            try await root.createFolder(prefix: testedSettings.trimmedFolder + "/")
            notes.append(String(localized: "The folder \(testedSettings.trimmedFolder) was made."))
        }

        let file = try REST.testPNG()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let key = "aktar-test-\(UUID().uuidString.prefix(8)).png"
        let writable: Bool
        do {
            _ = try await backend.dav.send(fileURL: file, objectKey: key, contentType: "image/png", onlyIfNew: false, progress: nil)
            writable = true
        } catch StorageError.writeNotAllowed {
            writable = false
        }
        var publicLink: PublicLinkCheck?
        var discovered = ConnectionDiscoveries()
        discovered.nextcloudUserId = userId
        if writable {
            var linkId: String?
            do {
                if backend.sharesLinks {
                    let share = try await backend.share(for: key)
                    linkId = share.id
                    notes.append(String(localized: "Share link: \(share.url.absoluteString)"))
                    publicLink = await REST.probe(share.url)
                } else if let url = backend.publicURL(for: key) {
                    publicLink = await REST.probe(url)
                } else {
                    publicLink = .noResponse
                }
            } catch {
                try? await backend.dav.delete(objectKey: key)
                throw error
            }
            try? await backend.deleteUpload(objectKey: key, remote: linkId.map { UploadRemote(linkId: $0) })
        }
        return ConnectionResult(bucketReachable: true, writable: writable, publicLink: publicLink, notes: notes.filter { !$0.isEmpty }, discovered: discovered)
    }

    /// `GET <server>/status.php`: `installed` and the product's name and
    /// version, or the error saying it isn't Nextcloud.
    func serverStatus() async throws -> (product: String?, version: String?) {
        let request = try ocsRequest("GET", path: "/status.php", query: [], authenticated: false)
        let (data, response) = try await REST.withRetries(delays: retryDelays) {
            let answer = try await REST.send(request, session: session)
            if let transient = REST.transientIfRetryable(answer.1) { throw transient }
            return answer
        }
        guard response.statusCode == 200, let object = REST.object(data), object["installed"] as? Bool == true else {
            throw Self.notNextcloud
        }
        return (REST.string(object["productname"]) ?? "Nextcloud", REST.string(object["versionstring"]) ?? REST.string(object["version"]))
    }

    static var notNextcloud: StorageError {
        .unknown(String(localized: "This doesn\u{2019}t look like a Nextcloud server. Check the Server."))
    }

    /// `GET /ocs/v2.php/cloud/user`: the user id WebDAV paths use, which
    /// may differ from the login (LDAP, email logins).
    func currentUserId() async throws -> String {
        let (data, response) = try await ocs("GET", path: "/ocs/v2.php/cloud/user", query: [])
        if response.statusCode == 401 { throw Self.wrongLogin }
        let answer = Self.parseOCS(data)
        guard (200..<300).contains(response.statusCode), let object = answer.data as? [String: Any],
              let id = REST.string(object["id"]), !id.isEmpty else {
            throw StorageError.unknown(String(localized: "Nextcloud didn\u{2019}t say who this login is.") + REST.preview(data))
        }
        return id
    }

    static var wrongLogin: StorageError {
        .unknown(String(localized: "Wrong login or app password."))
    }

    // MARK: - Files

    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        let size = try await dav.send(fileURL: fileURL, objectKey: objectKey, contentType: contentType, onlyIfNew: onlyIfNew, progress: progress)
        guard sharesLinks else {
            guard let url = publicURL(for: objectKey) else { throw StorageError.invalidPublicBaseURL }
            return UploadResult(objectKey: objectKey, publicURL: url, byteSize: Int(size))
        }
        // The file stays uploaded when the share fails; the error says why.
        let share = try await share(for: objectKey)
        return UploadResult(objectKey: objectKey, publicURL: share.url, byteSize: Int(size), remote: UploadRemote(linkId: share.id))
    }

    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws {
        try await dav.putObject(data: data, objectKey: objectKey, contentType: contentType, cacheControl: cacheControl)
    }

    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        try await dav.getObject(key: key, maxBytes: maxBytes)
    }

    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool {
        try await dav.download(key: key, to: destination, maxBytes: maxBytes)
    }

    func delete(objectKey: String) async throws {
        try await dav.delete(objectKey: objectKey)
    }

    func delete(objectKeys: [String]) async throws {
        try await dav.delete(objectKeys: objectKeys)
    }

    /// The share first (404 counts as done), then the file. An upload
    /// without a share id (an older record) only deletes the file:
    /// Nextcloud drops a file's shares with it.
    func deleteUpload(objectKey: String, remote: UploadRemote?) async throws {
        if let linkId = remote?.linkId, !linkId.isEmpty {
            try await deleteShare(id: linkId)
        }
        try await dav.delete(objectKey: objectKey)
    }

    func objectExists(key: String) async throws -> Bool {
        try await dav.objectExists(key: key)
    }

    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? {
        try await dav.objectInfo(key: key)
    }

    func list(prefix: String, continuationToken: String?) async throws -> BucketListing {
        try await dav.list(prefix: prefix, continuationToken: continuationToken)
    }

    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing {
        try await dav.listRecursively(prefix: prefix, continuationToken: continuationToken)
    }

    func copy(from sourceKey: String, to destinationKey: String) async throws {
        try await dav.copy(from: sourceKey, to: destinationKey)
    }

    func move(from sourceKey: String, to destinationKey: String) async throws {
        try await dav.davMove(from: sourceKey, to: destinationKey)
    }

    func createFolder(prefix: String) async throws {
        try await dav.createFolder(prefix: prefix)
    }

    /// Nil with share links: those come from `link(for:)`.
    func publicURL(for objectKey: String) -> URL? {
        sharesLinks ? nil : dav.publicURL(for: objectKey)
    }

    func link(for objectKey: String) async throws -> URL {
        guard sharesLinks else {
            guard let url = publicURL(for: objectKey) else { throw StorageError.invalidPublicBaseURL }
            return url
        }
        return try await share(for: objectKey).url
    }

    // MARK: - Shares

    struct Share: Equatable {
        let id: String
        let url: URL
    }

    /// The file's public link: one it already has (Replace File and a
    /// second Copy Link don't pile up shares), otherwise a new one.
    func share(for key: String) async throws -> Share {
        let path = settings.sharePath(for: key)
        if let existing = try await existingShare(path: path) { return existing }
        return try await createShare(path: path)
    }

    /// `GET .../shares?path=...&reshares=false`: a public link (type 3).
    func existingShare(path: String) async throws -> Share? {
        let (data, response) = try await ocs("GET", path: Self.sharesPath, query: [
            URLQueryItem(name: "path", value: path),
            URLQueryItem(name: "reshares", value: "false"),
        ])
        // A file without shares: 404 on some versions, an empty list on others.
        if response.statusCode == 404 { return nil }
        let answer = Self.parseOCS(data)
        try check(response, answer: answer, data: data)
        for item in answer.data as? [[String: Any]] ?? [] where Int(REST.string(item["share_type"]) ?? "") == 3 {
            if let share = share(from: item) { return share }
        }
        return nil
    }

    /// `POST .../shares` with `shareType=3&permissions=1`.
    func createShare(path: String) async throws -> Share {
        let body = REST.formBody([("path", path), ("shareType", "3"), ("permissions", "1")])
        let (data, response) = try await ocs("POST", path: Self.sharesPath, query: [], body: body)
        let answer = Self.parseOCS(data)
        try check(response, answer: answer, data: data)
        guard let object = answer.data as? [String: Any], let share = share(from: object) else {
            throw StorageError.unknown(String(localized: "Nextcloud couldn\u{2019}t share the file.") + REST.preview(data))
        }
        return share
    }

    /// `DELETE .../shares/<id>`; 404 counts as done.
    func deleteShare(id: String) async throws {
        let (data, response) = try await ocs("DELETE", path: Self.sharesPath + "/" + REST.encode(id), query: [])
        if response.statusCode == 404 { return }
        let answer = Self.parseOCS(data)
        if answer.statusCode == 404 { return }
        try check(response, answer: answer, data: data)
    }

    private func share(from object: [String: Any]) -> Share? {
        guard let id = REST.string(object["id"]), let text = REST.string(object["url"]), var url = URL(string: text) else { return nil }
        if settings.links == .download { url = url.appendingPathComponent("download") }
        return Share(id: id, url: url)
    }

    static let sharesPath = "/ocs/v2.php/apps/files_sharing/api/v1/shares"

    /// What a share request's answer means: 401 the login, 403 or 400
    /// about a password Nextcloud's rule for public links, 404 a file it
    /// couldn't share; 5xx is retried.
    private func check(_ response: HTTPURLResponse, answer: OCSAnswer, data: Data) throws {
        let status = response.statusCode
        let ocsOK = answer.statusCode.map { $0 == 100 || (200..<300).contains($0) } ?? true
        if (200..<300).contains(status), ocsOK { return }
        if status == 401 { throw Self.wrongLogin }
        let code = (200..<300).contains(status) ? answer.statusCode ?? status : status
        let message = answer.message ?? ""
        if code == 403 || code == 400, message.lowercased().contains("password") {
            throw StorageError.unknown(String(localized: "Your Nextcloud requires a password on public links. Ask the admin to turn that off, or use Public Base URL links."))
        }
        throw StorageError.unknown(String(localized: "Nextcloud couldn\u{2019}t share the file.") + (message.isEmpty ? "" : " " + message))
    }

    // MARK: - OCS

    struct OCSAnswer {
        var statusCode: Int?
        var message: String?
        var data: Any?
    }

    /// `{"ocs": {"meta": {"statuscode", "message"}, "data": ...}}`, or the
    /// XML Nextcloud may still send on an error.
    static func parseOCS(_ data: Data) -> OCSAnswer {
        if let object = REST.object(data), let ocs = object["ocs"] as? [String: Any] {
            let meta = ocs["meta"] as? [String: Any] ?? [:]
            return OCSAnswer(
                statusCode: REST.int64(meta["statuscode"]).map(Int.init),
                message: REST.string(meta["message"]).flatMap { $0.isEmpty ? nil : $0 },
                data: ocs["data"]
            )
        }
        let text = String(decoding: data.prefix(64 * 1024), as: UTF8.self)
        func element(_ name: String) -> String? {
            guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            let value = String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        return OCSAnswer(statusCode: element("statuscode").flatMap { Int($0) }, message: element("message"), data: nil)
    }

    private func ocs(_ method: String, path: String, query: [URLQueryItem], body: Data? = nil) async throws -> (Data, HTTPURLResponse) {
        let request = try ocsRequest(method, path: path, query: query, body: body)
        return try await REST.withRetries(delays: retryDelays) {
            let answer = try await REST.send(request, session: session)
            if let transient = REST.transientIfRetryable(answer.1) { throw transient }
            return answer
        }
    }

    /// A request to `<server><path>`, with the OCS headers and the login.
    func ocsRequest(_ method: String, path: String, query: [URLQueryItem], body: Data? = nil, authenticated: Bool = true) throws -> URLRequest {
        let base = settings.serverBase
        guard WebDAVBackend.problem(withServerURL: base) == nil, var components = URLComponents(string: base + path) else {
            throw StorageError.unknown(String(localized: "Enter your Nextcloud\u{2019}s address, such as https://cloud.example.com."))
        }
        if !query.isEmpty {
            components.percentEncodedQuery = query.map { REST.encode($0.name) + "=" + REST.encode($0.value ?? "") }.joined(separator: "&")
        }
        guard let url = components.url else { throw StorageError.unknown(String(localized: "Enter your Nextcloud\u{2019}s address, such as https://cloud.example.com.")) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if authenticated {
            let login = Data("\(credentials.accessKeyId):\(credentials.secretAccessKey)".utf8).base64EncodedString()
            request.setValue("Basic \(login)", forHTTPHeaderField: "Authorization")
        }
        if body != nil { request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type") }
        return request
    }
}
