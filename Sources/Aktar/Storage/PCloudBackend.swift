import Foundation

/// pCloud (docs/more-destinations.md, "pCloud"): files go into a folder of
/// the user's pCloud through its HTTP JSON API, on the API host the sign-in
/// named (`api.pcloud.com` in the US, `eapi.pcloud.com` in Europe); links
/// are pCloud public links, a request each (`keyLinks` is false).
final class PCloudBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    private let token: String
    private let session: URLSession
    private let retryDelays: [Double]

    static let defaultFolder = "/Aktar"

    init(config: DestinationConfig, credentials: StorageCredentials, session: URLSession = REST.sharedSession, retryDelays: [Double] = S3Provider.retryDelays) {
        self.config = config
        token = credentials.secretAccessKey
        self.session = session
        self.retryDelays = retryDelays
    }

    /// The API host, only one of pCloud's own.
    var host: String {
        var host = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = host.range(of: "://") { host = String(host[range.upperBound...]) }
        while host.hasSuffix("/") { host.removeLast() }
        return host.isEmpty ? "api.pcloud.com" : host
    }

    /// The folder, absolute, without a trailing slash ("" is the root).
    var folder: String {
        var folder = config.bucket.trimmingCharacters(in: .whitespacesAndNewlines)
        if folder.isEmpty { folder = Self.defaultFolder }
        if !folder.hasPrefix("/") { folder = "/" + folder }
        while folder.hasSuffix("/") { folder.removeLast() }
        return folder
    }

    /// `<folder>/<key>`, the path pCloud takes.
    func path(for key: String) -> String {
        var key = key
        while key.hasSuffix("/") { key.removeLast() }
        return key.isEmpty ? (folder.isEmpty ? "/" : folder) : folder + "/" + key
    }

    // MARK: - Test Connection

    /// `userinfo` (the email and quota shown), the folder made when
    /// missing, then a test upload, its public link, a link check, and
    /// both deleted.
    func testConnection() async throws -> ConnectionResult {
        let info = try await api("userinfo")
        var notes: [String] = []
        if let email = REST.string(info["email"]) {
            notes.append(String(localized: "Signed in as \(email)"))
        }
        if let quota = REST.int64(info["quota"]), let used = REST.int64(info["usedquota"]) {
            let free = ByteCountFormatter.string(fromByteCount: max(0, quota - used), countStyle: .file)
            notes.append(String(localized: "\(free) free"))
        }
        _ = try await makeFolder(folder)
        let file = try REST.testPNG()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let key = "aktar-test-\(UUID().uuidString.prefix(8)).png"
        let result = try await upload(fileURL: file, objectKey: key, contentType: "image/png", onlyIfNew: false, progress: nil)
        let publicLink = await REST.probe(result.publicURL)
        try? await deleteUpload(objectKey: key, remote: result.remote)
        return ConnectionResult(bucketReachable: true, writable: true, publicLink: publicLink, uploadedLink: result.publicURL, notes: notes)
    }

    // MARK: - Writing

    /// The parents made (`createfolderifnotexists`), a file already at the
    /// name deleted first (its public link goes with it), `uploadfile` with
    /// `nopartial=1`, then its public link.
    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/") else { throw REST.unsafeKey }
        let size = try S3Provider.fileSize(of: fileURL)
        await progress?(0)
        let fileID = try await send(fileURL: fileURL, key: objectKey, contentType: contentType, onlyIfNew: onlyIfNew, size: size, progress: progress)
        await progress?(1)
        do {
            let link = try await publicLink(fileID: fileID)
            return UploadResult(objectKey: objectKey, publicURL: link.url, byteSize: Int(size), remote: UploadRemote(id: fileID, linkId: link.id))
        } catch {
            // A file nobody can open isn't an upload.
            _ = try? await api("deletefile", ["fileid": fileID])
            throw error
        }
    }

    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws {
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/") else { throw REST.unsafeKey }
        let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("data")
        try data.write(to: file)
        _ = try await send(fileURL: file, key: objectKey, contentType: contentType, onlyIfNew: false, size: Int64(data.count), progress: nil)
    }

    /// The new file's id.
    private func send(fileURL: URL, key: String, contentType: String, onlyIfNew: Bool, size: Int64, progress: (@MainActor (Double) -> Void)?) async throws -> String {
        let target = path(for: key)
        let parent = (target as NSString).deletingLastPathComponent
        let folderID = try await makeFolder(parent)
        if let existing = try await stat(target), !existing.isFolder {
            if onlyIfNew { throw StorageError.alreadyExists }
            _ = try await api("deletefile", ["fileid": existing.id])
        }
        let boundary = "aktar-\(UUID().uuidString)"
        let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
        defer { try? FileManager.default.removeItem(at: folder) }
        let body = folder.appendingPathComponent("body")
        let filename = (target as NSString).lastPathComponent
        try HTTPUploaderBackend.writeMultipart(to: body, boundary: boundary, fields: [], fileField: "file", filename: filename, contentType: contentType, fileURL: fileURL)
        let bodySize = try S3Provider.fileSize(of: body)
        var request = try request("uploadfile", ["folderid": folderID, "filename": filename, "nopartial": "1"])
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let reporter = ProgressReporter(total: bodySize, report: progress)
        let object = try await REST.withRetries(delays: retryDelays) {
            reporter.update(part: 0, sent: 0)
            let (data, response) = try await REST.upload(request, fromFile: body, session: session) { sent in reporter.update(part: 0, sent: sent) }
            return try Self.answer(data, response)
        }
        if let id = (object["fileids"] as? [Any])?.first.flatMap(REST.string) { return id }
        if let id = ((object["metadata"] as? [[String: Any]])?.first?["fileid"]).flatMap(REST.string) { return id }
        throw StorageError.unknown(String(localized: "pCloud\u{2019}s answer couldn\u{2019}t be read."))
    }

    /// `createfolderifnotexists` for each segment of `path`: the last
    /// one's folder id ("0" is the root).
    @discardableResult
    func makeFolder(_ path: String) async throws -> String {
        var current = ""
        var id = "0"
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            current += "/" + part
            let object = try await api("createfolderifnotexists", ["path": current])
            guard let folderID = ((object["metadata"] as? [String: Any])?["folderid"]).flatMap(REST.string) else {
                throw StorageError.unknown(String(localized: "pCloud\u{2019}s answer couldn\u{2019}t be read."))
            }
            id = folderID
        }
        return id
    }

    /// `getfilepublink`: the link and its id.
    func publicLink(fileID: String) async throws -> (id: String, url: URL) {
        let object = try await api("getfilepublink", ["fileid": fileID])
        guard let text = REST.string(object["link"]), let url = URL(string: text), let id = REST.string(object["linkid"]) else {
            throw StorageError.unknown(String(localized: "pCloud\u{2019}s answer couldn\u{2019}t be read."))
        }
        return (id, url)
    }

    func link(for objectKey: String) async throws -> URL {
        guard let file = try await stat(path(for: objectKey)), !file.isFolder else {
            throw StorageError.unknown(String(localized: "The file isn\u{2019}t in pCloud anymore."))
        }
        return try await publicLink(fileID: file.id).url
    }

    // MARK: - Reading

    struct Entry {
        let id: String
        let isFolder: Bool
        let size: Int64
        let modified: Date?
    }

    /// `stat`; nil when there's nothing at `path` (2009, 2002, 2005).
    func stat(_ path: String) async throws -> Entry? {
        do {
            let object = try await api("stat", ["path": path])
            return (object["metadata"] as? [String: Any]).flatMap(Self.entry)
        } catch let error as PCloudError where Self.missingCodes.contains(error.code) {
            return nil
        }
    }

    /// 2055 ("File or folder not found.") is what pCloud answers `stat` with
    /// now; its docs only list the older codes.
    static let missingCodes: Set<Int> = [2002, 2005, 2009, 2055]

    static func entry(_ metadata: [String: Any]) -> Entry? {
        let isFolder = metadata["isfolder"] as? Bool ?? false
        guard let id = REST.string(isFolder ? metadata["folderid"] : metadata["fileid"]) ?? REST.string(metadata["id"]) else { return nil }
        return Entry(id: id, isFolder: isFolder, size: REST.int64(metadata["size"]) ?? 0, modified: REST.string(metadata["modified"]).flatMap(date))
    }

    /// "Thu, 26 Nov 2026 08:30:00 +0000".
    static func date(_ text: String) -> Date? {
        dateFormatter.date(from: text) ?? WebDAVListing.date(text)
    }

    /// Kept for the next file of a listing.
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter
    }()

    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        guard let file = try await stat(path(for: key)), !file.isFolder else { return nil }
        guard file.size <= maxBytes else { throw StorageError.unknown("The object is too large.") }
        let url = try await contentURL(key: key)
        let (data, response) = try await REST.send(URLRequest(url: url), session: session)
        guard (200..<300).contains(response.statusCode) else { throw StorageError.unknown(String(localized: "pCloud answered with HTTP \(response.statusCode).")) }
        return (data, file.modified)
    }

    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool {
        guard let file = try await stat(path(for: key)), !file.isFolder else { return false }
        guard file.size <= maxBytes else { throw StorageError.unknown("The object is too large.") }
        let url = try await contentURL(key: key)
        let (location, response) = try await REST.download(URLRequest(url: url), session: session)
        defer { try? FileManager.default.removeItem(at: location) }
        guard (200..<300).contains(response.statusCode) else { throw StorageError.unknown(String(localized: "pCloud answered with HTTP \(response.statusCode).")) }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: location, to: destination)
        return true
    }

    /// `getfilelink`: `https://<hosts[0]><path>`, good for a while.
    private func contentURL(key: String) async throws -> URL {
        let object = try await api("getfilelink", ["path": path(for: key)])
        guard let host = (object["hosts"] as? [Any])?.first.flatMap(REST.string), let path = REST.string(object["path"]),
              let url = URL(string: "https://\(host)\(path)") else {
            throw StorageError.unknown(String(localized: "pCloud\u{2019}s answer couldn\u{2019}t be read."))
        }
        return url
    }

    func objectExists(key: String) async throws -> Bool {
        try await objectInfo(key: key) != nil
    }

    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? {
        guard let file = try await stat(path(for: key)), !file.isFolder else { return nil }
        return (file.size, file.modified)
    }

    /// `listfolder` of the folder `prefix` is in, one page.
    func list(prefix: String, continuationToken: String?) async throws -> BucketListing {
        let folder = WebDAVBackend.folder(of: prefix)
        let entries = try await listFolder(folder, recursive: false)
        var folders: [String] = []
        var objects: [BucketObject] = []
        for (key, entry) in entries where key.hasPrefix(prefix) && key != prefix {
            if entry.isFolder { folders.append(key) } else { objects.append(BucketObject(key: key, size: entry.size, lastModified: entry.modified)) }
        }
        return BucketListing(prefix: prefix, folders: folders.sorted(), objects: objects.sorted { $0.key < $1.key }, nextContinuationToken: nil)
    }

    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing {
        let entries = try await listFolder(WebDAVBackend.folder(of: prefix), recursive: true)
        var folders: [String] = []
        var objects: [BucketObject] = []
        for (key, entry) in entries where key.hasPrefix(prefix) && key != prefix {
            if entry.isFolder { folders.append(key) } else { objects.append(BucketObject(key: key, size: entry.size, lastModified: entry.modified)) }
        }
        return BucketListing(prefix: prefix, folders: folders, objects: objects, nextContinuationToken: nil)
    }

    /// Keys under the destination's folder (a folder's ends with "/");
    /// empty when `folder` isn't there.
    private func listFolder(_ folder: String, recursive: Bool) async throws -> [(String, Entry)] {
        var parameters = ["path": path(for: folder)]
        if recursive { parameters["recursive"] = "1" }
        let object: [String: Any]
        do {
            object = try await api("listfolder", parameters)
        } catch let error as PCloudError where Self.missingCodes.contains(error.code) {
            return []
        }
        return Self.flatten(contents: (object["metadata"] as? [String: Any])?["contents"] as? [[String: Any]] ?? [], under: folder, recursive: recursive)
    }

    /// A `listfolder` answer's nested `contents` as keys.
    static func flatten(contents: [[String: Any]], under folder: String, recursive: Bool = true) -> [(String, Entry)] {
        var result: [(String, Entry)] = []
        for item in contents {
            guard let name = REST.string(item["name"]), let entry = entry(item) else { continue }
            let key = folder + name + (entry.isFolder ? "/" : "")
            result.append((key, entry))
            if recursive, entry.isFolder, let children = item["contents"] as? [[String: Any]] {
                result += flatten(contents: children, under: key)
            }
        }
        return result
    }

    // MARK: - Changing

    /// `deletefile` by path (a missing one counts as done); a folder key
    /// with `deletefolder`, which pCloud only does for an empty one.
    func delete(objectKey: String) async throws {
        guard REST.isSafeKey(objectKey) else { throw REST.unsafeKey }
        do {
            if objectKey.hasSuffix("/") {
                _ = try await api("deletefolder", ["path": path(for: objectKey)])
            } else {
                _ = try await api("deletefile", ["path": path(for: objectKey)])
            }
        } catch let error as PCloudError where Self.missingCodes.contains(error.code) || (objectKey.hasSuffix("/") && error.code == 2006) {
            return
        }
    }

    func delete(objectKeys: [String]) async throws {
        for key in objectKeys { try await delete(objectKey: key) }
    }

    /// The public link (when the upload kept its id), then the file by id,
    /// else by path.
    func deleteUpload(objectKey: String, remote: UploadRemote?) async throws {
        if let linkID = remote?.linkId, !linkID.isEmpty {
            do {
                _ = try await api("deletepublink", ["linkid": linkID])
            } catch let error as PCloudError where error.code == 2015 || Self.missingCodes.contains(error.code) {
                // The link is gone already.
            }
        }
        guard let fileID = remote?.id, !fileID.isEmpty else { return try await delete(objectKey: objectKey) }
        do {
            _ = try await api("deletefile", ["fileid": fileID])
        } catch let error as PCloudError where Self.missingCodes.contains(error.code) {
            return
        }
    }

    func copy(from sourceKey: String, to destinationKey: String) async throws {
        guard REST.isSafeKey(sourceKey), REST.isSafeKey(destinationKey) else { throw REST.unsafeKey }
        let target = path(for: destinationKey)
        try await makeFolder((target as NSString).deletingLastPathComponent)
        _ = try await api("copyfile", ["path": path(for: sourceKey), "topath": target])
    }

    /// `renamefile`: a public link follows its file, so short links don't
    /// need updating.
    func move(from sourceKey: String, to destinationKey: String) async throws {
        guard REST.isSafeKey(sourceKey), REST.isSafeKey(destinationKey) else { throw REST.unsafeKey }
        let target = path(for: destinationKey)
        try await makeFolder((target as NSString).deletingLastPathComponent)
        _ = try await api("renamefile", ["path": path(for: sourceKey), "topath": target])
    }

    func createFolder(prefix: String) async throws {
        try await makeFolder(path(for: prefix))
    }

    /// Nil: a pCloud link is a request (`link(for:)`).
    func publicURL(for objectKey: String) -> URL? { nil }

    // MARK: - Requests

    func request(_ method: String, _ parameters: [String: String]) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/" + method
        let items = [("access_token", token)] + parameters.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        components.percentEncodedQuery = items.map { REST.encode($0.0) + "=" + REST.encode($0.1) }.joined(separator: "&")
        guard Self.isPCloudHost(host), let url = components.url else {
            throw StorageError.unknown(String(localized: "Sign in with pCloud again."))
        }
        return URLRequest(url: url)
    }

    /// The token only goes to pCloud's own API hosts.
    static func isPCloudHost(_ host: String) -> Bool {
        host == "pcloud.com" || host.hasSuffix(".pcloud.com")
    }

    /// One method, retried for network errors and pCloud's 5000 / 5001.
    @discardableResult
    func api(_ method: String, _ parameters: [String: String] = [:]) async throws -> [String: Any] {
        let request = try request(method, parameters)
        return try await REST.withRetries(delays: retryDelays) {
            let (data, response) = try await REST.send(request, session: session)
            return try Self.answer(data, response)
        }
    }

    /// The answer's object when `result` is 0; otherwise its error.
    static func answer(_ data: Data, _ response: HTTPURLResponse) throws -> [String: Any] {
        if let transient = REST.transientIfRetryable(response) { throw transient }
        guard let object = REST.object(data), let result = REST.int64(object["result"]) else {
            throw StorageError.unknown(String(localized: "pCloud answered with HTTP \(response.statusCode).") + REST.preview(data))
        }
        guard result == 0 else {
            let error = PCloudError(code: Int(result), message: REST.string(object["error"]) ?? "")
            if error.code == 5000 || error.code == 5001 { throw REST.Transient(message: error.errorDescription ?? "") }
            throw error
        }
        return object
    }
}

/// A pCloud answer with `result` other than 0.
struct PCloudError: Error, LocalizedError, Equatable {
    let code: Int
    let message: String

    var errorDescription: String? {
        switch code {
        case 1000, 2000, 2094:
            return String(localized: "pCloud signed you out. Sign in again.")
        case 2003:
            return String(localized: "Not allowed to write here.")
        case 2005:
            return String(localized: "Folder not found.")
        case 2008:
            return String(localized: "Your pCloud is full.")
        case 2014:
            return String(localized: "Verify your pCloud email address to make public links.")
        case 4000:
            return String(localized: "Too many sign-in attempts. Wait a few minutes.")
        default:
            return message.isEmpty ? String(localized: "pCloud refused this (error \(code)).") : "\(message) (\(code))"
        }
    }
}

/// Signing in with pCloud (docs/more-destinations.md, "pCloud"): OAuth's
/// token flow in the browser, back through `aktar://pcloud`. The app
/// carries no client secret.
enum PCloudAuth {
    /// Aktar's app at pCloud (redirect `aktar://pcloud`). If it were
    /// empty, the form would say pCloud isn't set up in this build.
    static let clientID = "k5XVD2l2EiV"

    static let redirectURI = "aktar://pcloud"

    static var isConfigured: Bool { !clientID.isEmpty }

    /// The authorize page, with `state` to tell this sign-in's answer.
    static func authorizeURL(state: String) -> URL? {
        guard isConfigured else { return nil }
        var components = URLComponents(string: "https://my.pcloud.com/oauth2/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "token"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
        ]
        return components?.url
    }

    struct Answer: Equatable {
        let accessToken: String
        /// `api.pcloud.com` or `eapi.pcloud.com`.
        let hostname: String
        let state: String?
    }

    enum Failure: Error, Equatable, LocalizedError {
        case denied(String)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .denied(let reason): return String(localized: "pCloud didn\u{2019}t sign you in (\(reason)).")
            case .unreadable: return String(localized: "pCloud\u{2019}s answer couldn\u{2019}t be read.")
            }
        }
    }

    /// `aktar://pcloud#access_token=...&locationid=2&hostname=eapi.pcloud.com`
    /// (the fragment; a query is read the same way). The host falls back
    /// to the location id's, and only pCloud's own API hosts are taken.
    static func parse(_ url: URL) -> Result<Answer, Failure> {
        let text = url.fragment ?? url.query ?? ""
        var values: [String: String] = [:]
        for pair in text.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard let name = parts.first else { continue }
            let value = parts.count > 1 ? parts[1] : ""
            values[name] = value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? value
        }
        if let error = values["error"] { return .failure(.denied(error)) }
        guard let token = values["access_token"], !token.isEmpty else { return .failure(.unreadable) }
        var hostname = (values["hostname"] ?? "").lowercased()
        if !PCloudBackend.isPCloudHost(hostname) {
            hostname = values["locationid"] == "2" ? "eapi.pcloud.com" : "api.pcloud.com"
        }
        return .success(Answer(accessToken: token, hostname: hostname, state: values["state"]))
    }
}
