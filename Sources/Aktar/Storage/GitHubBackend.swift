import Foundation

/// A GitHub repository (docs/more-destinations.md, "GitHub repository"):
/// files are committed to a branch through the REST contents API and
/// linked through jsDelivr, raw.githubusercontent.com or any address in
/// front of the repository (the Public Base URL). Copies and moves are one
/// commit each through the Git Data API.
///
/// Writes to one repository go one at a time (GitHub answers 409 when
/// contents writes overlap). The token never follows a redirect.
final class GitHubBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    private let token: String
    private let session: URLSession
    private let retryDelays: [Double]

    /// Bigger files are refused before sending (a choice: the contents API
    /// takes the file base64 in one JSON body).
    static let maxBytes: Int64 = 50 * 1024 * 1024
    /// jsDelivr doesn't serve bigger files.
    static let jsDelivrMaxBytes: Int64 = 20 * 1024 * 1024
    static let apiVersion = "2022-11-28"

    init(config: DestinationConfig, credentials: StorageCredentials, session: URLSession = REST.sharedSession, retryDelays: [Double] = S3Provider.retryDelays) {
        self.config = config
        token = credentials.secretAccessKey
        self.session = session
        self.retryDelays = retryDelays
    }

    /// `owner/repo`.
    var repository: String { GitHubLinks.normalizedRepository(config.bucket) ?? config.bucket }

    var branch: String {
        let trimmed = (config.githubBranch ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "main" : trimmed
    }

    /// `https://api.github.com`, or a GitHub Enterprise Server's `/api/v3`.
    var apiBase: String {
        var base = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = GitHubLinks.apiBase }
        if !base.contains("://") { base = "https://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    private var gate: SerialGate { SerialGate.named(apiBase + "/" + repository.lowercased()) }

    // MARK: - Test Connection

    /// The repository (can the token push, is it private), the branch, then
    /// a test upload under the path template's folder, its link and its
    /// removal: two commits.
    func testConnection() async throws -> ConnectionResult {
        guard GitHubLinks.normalizedRepository(config.bucket) != nil else { throw Self.badRepository }
        let (data, response) = try await call("GET", "/repos/\(repository)")
        if response.statusCode == 404 || response.statusCode == 403, !Self.isRateLimit(response, data: data) {
            throw cantWrite
        }
        try check(response, data: data)
        let repo = REST.object(data) ?? [:]
        let permissions = repo["permissions"] as? [String: Any]
        if permissions?["push"] as? Bool == false { throw cantWrite }
        var warnings: [String] = []
        if repo["private"] as? Bool == true, GitHubLinks.style(of: config.publicBaseURL) != .custom {
            warnings.append(String(localized: "This repository is private, so these links won\u{2019}t open for others."))
        }
        var discovered = ConnectionDiscoveries()
        discovered.githubDefaultBranch = REST.string(repo["default_branch"])

        var tested = config
        if (tested.githubBranch ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            tested.githubBranch = discovered.githubDefaultBranch ?? "main"
            let style = GitHubLinks.style(of: tested.publicBaseURL)
            if style != .custom, let base = style.baseURL(repository: repository, branch: tested.githubBranch ?? "main") {
                tested.publicBaseURL = base
            }
        }
        let backend = GitHubBackend(config: tested, credentials: StorageCredentials(accessKeyId: "", secretAccessKey: token, sessionToken: nil), session: session, retryDelays: retryDelays)
        let (branchData, branchResponse) = try await backend.call("GET", "/repos/\(repository)/branches/\(REST.encode(backend.branch))")
        if branchResponse.statusCode == 404 {
            throw StorageError.unknown(String(localized: "Branch not found: \(backend.branch)"))
        }
        try check(branchResponse, data: branchData)

        let file = try REST.testPNG()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let key = Self.testFolder(of: tested.objectPathTemplate) + "aktar-test-\(UUID().uuidString.prefix(8)).png"
        let result = try await backend.upload(fileURL: file, objectKey: key, contentType: "image/png", onlyIfNew: true, progress: nil)
        // jsDelivr can take a few seconds the first time.
        let publicLink = await REST.probe(result.publicURL, retryingFor: 10)
        try? await backend.deleteUpload(objectKey: key, remote: result.remote)
        return ConnectionResult(
            bucketReachable: true,
            writable: true,
            publicLink: publicLink,
            notes: [String(localized: "The test made two commits: the test file and its removal.")],
            warnings: warnings,
            discovered: discovered
        )
    }

    /// The fixed folders at the start of a path template, where the test
    /// file goes: `images/` for `images/{year}/{month}/{filename}.{ext}`.
    static func testFolder(of template: String) -> String {
        var folder = ""
        for part in template.split(separator: "/", omittingEmptySubsequences: true).dropLast() {
            guard !part.contains("{") else { break }
            folder += part + "/"
        }
        return folder
    }

    private static var badRepository: StorageError {
        .unknown(String(localized: "Enter the repository as owner/repo."))
    }

    private var cantWrite: StorageError {
        .unknown(String(localized: "The token can\u{2019}t write to \(repository). Give it Contents: Read and write for this repository."))
    }

    // MARK: - Writing

    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/") else { throw REST.unsafeKey }
        let size = try S3Provider.fileSize(of: fileURL)
        guard size <= Self.maxBytes else {
            throw StorageError.unknown(String(localized: "GitHub repositories aren\u{2019}t meant for files over 50 MB."))
        }
        guard let link = publicURL(for: objectKey) else { throw StorageError.invalidPublicBaseURL }
        await progress?(0)
        let reporter = ProgressReporter(total: size, report: progress)
        let (sha, replaced) = try await write(key: objectKey, onlyIfNew: onlyIfNew, message: "Upload \(objectKey)") { body in
            try Self.writeContentsBody(to: body, fileURL: fileURL)
        } progress: { sent, total in
            reporter.update(part: 0, sent: total > 0 ? sent * size / total : 0)
        }
        await progress?(1)
        if replaced { purgeJsDelivr(key: objectKey) }
        return UploadResult(objectKey: objectKey, publicURL: link, byteSize: Int(size), remote: sha.map { UploadRemote(id: $0) })
    }

    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws {
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/") else { throw REST.unsafeKey }
        let (_, replaced) = try await write(key: objectKey, onlyIfNew: false, message: "Upload \(objectKey)") { body in
            try Self.writeContentsBody(to: body, data: data)
        } progress: { _, _ in }
        if replaced { purgeJsDelivr(key: objectKey) }
    }

    /// `PUT .../contents/<key>`: without `sha` it only makes a new file
    /// (422 when the path is taken, which is "only if new"); otherwise the
    /// file's current sha is looked up first and sent. A 409 (the branch
    /// moved) is tried once more. The new blob's sha, and whether a file
    /// was replaced.
    private func write(
        key: String,
        onlyIfNew: Bool,
        message: String,
        content: @escaping @Sendable (FileHandle) throws -> Void,
        progress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> (sha: String?, replaced: Bool) {
        try await gate.run {
            var attempt = 0
            while true {
                let existing = onlyIfNew ? nil : try await self.blobSHA(key: key)
                let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
                defer { try? FileManager.default.removeItem(at: folder) }
                let bodyFile = folder.appendingPathComponent("body.json")
                FileManager.default.createFile(atPath: bodyFile.path, contents: nil)
                let handle = try FileHandle(forWritingTo: bodyFile)
                do {
                    var head = "{\"message\":\(Self.jsonString(message)),\"branch\":\(Self.jsonString(self.branch)),"
                    if let existing { head += "\"sha\":\(Self.jsonString(existing))," }
                    head += "\"content\":\""
                    try handle.write(contentsOf: Data(head.utf8))
                    try content(handle)
                    try handle.write(contentsOf: Data("\"}".utf8))
                    try handle.close()
                } catch {
                    try? handle.close()
                    throw error
                }
                let total = try S3Provider.fileSize(of: bodyFile)
                var request = try self.request("PUT", self.contentsPath(key))
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let (data, response) = try await REST.withRetries(delays: self.retryDelays) {
                    let answer = try await REST.upload(request, fromFile: bodyFile, session: self.session) { sent in progress(sent, total) }
                    if let transient = Self.transient(answer.1, data: answer.0) { throw transient }
                    return answer
                }
                if response.statusCode == 409, attempt == 0 {
                    attempt += 1
                    continue
                }
                if response.statusCode == 422 {
                    // A PUT without sha for a path that exists.
                    if onlyIfNew { throw StorageError.alreadyExists }
                    if attempt == 0 {
                        attempt += 1
                        continue
                    }
                    throw StorageError.unknown(String(localized: "A file with this name is already in the repository."))
                }
                try self.check(response, data: data, writing: true)
                let sha = ((REST.object(data)?["content"] as? [String: Any])?["sha"]).flatMap(REST.string)
                return (sha, existing != nil)
            }
        }
    }

    /// The contents API's base64 of `fileURL`, written in pieces that are
    /// a multiple of 3 bytes so they join into one base64 string.
    static func writeContentsBody(to handle: FileHandle, fileURL: URL) throws {
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 3 * 256 * 1024), !chunk.isEmpty {
            try handle.write(contentsOf: Data(chunk.base64EncodedString().utf8))
        }
    }

    static func writeContentsBody(to handle: FileHandle, data: Data) throws {
        try handle.write(contentsOf: Data(data.base64EncodedString().utf8))
    }

    static func jsonString(_ value: String) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    // MARK: - Reading

    /// `GET .../contents/<key>?ref=<branch>`: the file's size and blob sha,
    /// nil when there's none (or the key is a folder).
    func contentsInfo(key: String) async throws -> (size: Int64, sha: String)? {
        let (data, response) = try await call("GET", contentsPath(key), query: [("ref", branch)])
        if response.statusCode == 404 { return nil }
        try check(response, data: data)
        guard let object = REST.object(data), REST.string(object["type"]) == "file",
              let sha = REST.string(object["sha"]) else { return nil }
        return (REST.int64(object["size"]) ?? 0, sha)
    }

    func blobSHA(key: String) async throws -> String? {
        try await contentsInfo(key: key)?.sha
    }

    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        let (data, response) = try await call("GET", contentsPath(key), query: [("ref", branch)], accept: "application/vnd.github.raw+json")
        if response.statusCode == 404 { return nil }
        try check(response, data: data)
        guard data.count <= maxBytes else { throw StorageError.unknown("The object is too large.") }
        return (data, nil)
    }

    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool {
        let request = try request("GET", contentsPath(key), query: [("ref", branch)], accept: "application/vnd.github.raw+json")
        let (location, response) = try await REST.withRetries(delays: retryDelays) {
            let answer = try await REST.download(request, session: session)
            if let transient = Self.transient(answer.1, data: Data()) {
                try? FileManager.default.removeItem(at: answer.0)
                throw transient
            }
            return answer
        }
        defer { try? FileManager.default.removeItem(at: location) }
        if response.statusCode == 404 { return false }
        try check(response, data: (try? Data(contentsOf: location)) ?? Data())
        guard try S3Provider.fileSize(of: location) <= maxBytes else { throw StorageError.unknown("The object is too large.") }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: location, to: destination)
        return true
    }

    func objectExists(key: String) async throws -> Bool {
        try await contentsInfo(key: key) != nil
    }

    /// No modification date: the contents API doesn't give one.
    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? {
        try await contentsInfo(key: key).map { ($0.size, nil) }
    }

    /// `GET .../contents/<folder>`: one page (GitHub lists up to 1000
    /// entries of a folder). A folder that isn't there lists as empty.
    func list(prefix: String, continuationToken: String?) async throws -> BucketListing {
        let folder = WebDAVBackend.folder(of: prefix)
        let path = folder.isEmpty ? "/repos/\(repository)/contents" : contentsPath(String(folder.dropLast()))
        let (data, response) = try await call("GET", path, query: [("ref", branch)])
        if response.statusCode == 404 { return BucketListing(prefix: prefix, folders: [], objects: [], nextContinuationToken: nil) }
        try check(response, data: data)
        let items = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        var folders: [String] = []
        var objects: [BucketObject] = []
        for item in items {
            guard let path = REST.string(item["path"]) else { continue }
            switch REST.string(item["type"]) {
            case "dir":
                let key = path + "/"
                if key.hasPrefix(prefix), key != prefix { folders.append(key) }
            case "file":
                if path.hasPrefix(prefix) { objects.append(BucketObject(key: path, size: REST.int64(item["size"]) ?? 0, lastModified: nil)) }
            default:
                break
            }
        }
        return BucketListing(prefix: prefix, folders: folders.sorted(), objects: objects.sorted { $0.key < $1.key }, nextContinuationToken: nil)
    }

    /// The branch's whole tree in one request; when GitHub cuts it short
    /// (`truncated`), one folder at a time.
    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing {
        let (data, response) = try await call("GET", "/repos/\(repository)/git/trees/\(REST.encode(branch))", query: [("recursive", "1")])
        if response.statusCode == 404 || response.statusCode == 409 {
            // No such branch, or an empty repository.
            return BucketListing(prefix: prefix, folders: [], objects: [], nextContinuationToken: nil)
        }
        try check(response, data: data)
        let object = REST.object(data) ?? [:]
        if object["truncated"] as? Bool == true {
            return try await listFolderByFolder(prefix: prefix)
        }
        var folders: [String] = []
        var objects: [BucketObject] = []
        for item in object["tree"] as? [[String: Any]] ?? [] {
            guard let path = REST.string(item["path"]) else { continue }
            switch REST.string(item["type"]) {
            case "tree" where (path + "/").hasPrefix(prefix) && path + "/" != prefix:
                folders.append(path + "/")
            case "blob" where path.hasPrefix(prefix):
                objects.append(BucketObject(key: path, size: REST.int64(item["size"]) ?? 0, lastModified: nil))
            default:
                break
            }
        }
        return BucketListing(prefix: prefix, folders: folders, objects: objects, nextContinuationToken: nil)
    }

    private func listFolderByFolder(prefix: String) async throws -> BucketListing {
        var pending = [WebDAVBackend.folder(of: prefix)]
        var folders: [String] = []
        var objects: [BucketObject] = []
        while !pending.isEmpty {
            let folder = pending.removeFirst()
            let listing = try await list(prefix: folder, continuationToken: nil)
            for sub in listing.folders {
                if sub.hasPrefix(prefix) { folders.append(sub) }
                if sub.hasPrefix(prefix) || prefix.hasPrefix(sub) { pending.append(sub) }
            }
            objects += listing.objects.filter { $0.key.hasPrefix(prefix) }
        }
        return BucketListing(prefix: prefix, folders: folders, objects: objects, nextContinuationToken: nil)
    }

    // MARK: - Changing

    func delete(objectKey: String) async throws {
        try await delete(key: objectKey, knownSHA: nil)
    }

    /// With the blob sha the upload kept, so no lookup is needed while the
    /// file is still that one.
    func deleteUpload(objectKey: String, remote: UploadRemote?) async throws {
        try await delete(key: objectKey, knownSHA: remote?.id)
    }

    func delete(objectKeys: [String]) async throws {
        for key in objectKeys { try await delete(objectKey: key) }
    }

    /// `DELETE .../contents/<key>` with the file's sha; a file that's gone
    /// counts as deleted. Git has no empty folders, so a folder key is
    /// nothing to delete.
    private func delete(key: String, knownSHA: String?) async throws {
        guard !key.hasSuffix("/") else { return }
        guard REST.isSafeKey(key) else { throw REST.unsafeKey }
        let deleted: Bool = try await gate.run {
            var sha = knownSHA
            var attempt = 0
            while true {
                if sha == nil { sha = try await self.blobSHA(key: key) }
                guard let current = sha else { return false }
                var request = try self.request("DELETE", self.contentsPath(key))
                request.httpBody = REST.json(["message": "Delete \(key)", "sha": current, "branch": self.branch])
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let (data, response) = try await REST.withRetries(delays: self.retryDelays) {
                    let answer = try await REST.send(request, session: self.session)
                    if let transient = Self.transient(answer.1, data: answer.0) { throw transient }
                    return answer
                }
                if response.statusCode == 404 { return false }
                // The sha was stale (the file was replaced) or the branch
                // moved: look it up again, once.
                if response.statusCode == 409 || response.statusCode == 422, attempt == 0 {
                    attempt += 1
                    sha = nil
                    continue
                }
                try self.check(response, data: data, writing: true)
                return true
            }
        }
        if deleted { purgeJsDelivr(key: key) }
    }

    func copy(from sourceKey: String, to destinationKey: String) async throws {
        try await commitChange(from: sourceKey, to: destinationKey, removingSource: false)
    }

    /// One commit: the new path added and the old one removed.
    func move(from sourceKey: String, to destinationKey: String) async throws {
        try await commitChange(from: sourceKey, to: destinationKey, removingSource: true)
        purgeJsDelivr(key: sourceKey)
    }

    /// Git has no empty folders: the bucket browser shows a new folder
    /// until it's left.
    func createFolder(prefix: String) async throws {}

    func publicURL(for objectKey: String) -> URL? {
        PublicURLResolver.resolve(baseURL: config.publicBaseURL, objectKey: objectKey)
    }

    /// Through the Git Data API: the branch's commit and tree, a tree with
    /// the new entry (and the old one removed), a commit, and the branch
    /// moved to it. A branch that moved meanwhile (409 or 422 on the ref)
    /// is read again once.
    private func commitChange(from sourceKey: String, to destinationKey: String, removingSource: Bool) async throws {
        guard REST.isSafeKey(sourceKey), REST.isSafeKey(destinationKey) else { throw REST.unsafeKey }
        try await gate.run {
            guard let blob = try await self.blobSHA(key: sourceKey) else {
                throw StorageError.unknown(String(localized: "The file isn\u{2019}t in the repository anymore."))
            }
            for attempt in 0..<2 {
                let (refData, refResponse) = try await self.call("GET", "/repos/\(self.repository)/git/ref/heads/\(REST.encode(self.branch))")
                try self.check(refResponse, data: refData)
                guard let head = ((REST.object(refData)?["object"] as? [String: Any])?["sha"]).flatMap(REST.string) else {
                    throw StorageError.unknown(String(localized: "GitHub\u{2019}s answer couldn\u{2019}t be read."))
                }
                let (commitData, commitResponse) = try await self.call("GET", "/repos/\(self.repository)/git/commits/\(head)")
                try self.check(commitResponse, data: commitData)
                guard let baseTree = ((REST.object(commitData)?["tree"] as? [String: Any])?["sha"]).flatMap(REST.string) else {
                    throw StorageError.unknown(String(localized: "GitHub\u{2019}s answer couldn\u{2019}t be read."))
                }
                let tree = Self.treeEdits(from: sourceKey, to: destinationKey, blob: blob, removingSource: removingSource)
                let (treeData, treeResponse) = try await self.call("POST", "/repos/\(self.repository)/git/trees", json: ["base_tree": baseTree, "tree": tree])
                try self.check(treeResponse, data: treeData, writing: true)
                guard let newTree = REST.object(treeData).flatMap({ REST.string($0["sha"]) }) else {
                    throw StorageError.unknown(String(localized: "GitHub\u{2019}s answer couldn\u{2019}t be read."))
                }
                let message = removingSource ? "Move \(sourceKey) to \(destinationKey)" : "Copy \(sourceKey) to \(destinationKey)"
                let (newCommitData, newCommitResponse) = try await self.call("POST", "/repos/\(self.repository)/git/commits", json: ["message": message, "tree": newTree, "parents": [head]])
                try self.check(newCommitResponse, data: newCommitData, writing: true)
                guard let newCommit = REST.object(newCommitData).flatMap({ REST.string($0["sha"]) }) else {
                    throw StorageError.unknown(String(localized: "GitHub\u{2019}s answer couldn\u{2019}t be read."))
                }
                let (updateData, updateResponse) = try await self.call("PATCH", "/repos/\(self.repository)/git/refs/heads/\(REST.encode(self.branch))", json: ["sha": newCommit])
                if (updateResponse.statusCode == 409 || updateResponse.statusCode == 422), attempt == 0 { continue }
                try self.check(updateResponse, data: updateData, writing: true)
                return
            }
        }
    }

    /// The tree entries of a copy or move: the new path with the blob, and
    /// for a move the old path with `sha: null`, which removes it.
    static func treeEdits(from sourceKey: String, to destinationKey: String, blob: String, removingSource: Bool) -> [[String: Any]] {
        var tree: [[String: Any]] = [["path": destinationKey, "mode": "100644", "type": "blob", "sha": blob]]
        if removingSource {
            tree.append(["path": sourceKey, "mode": "100644", "type": "blob", "sha": NSNull()])
        }
        return tree
    }

    /// jsDelivr keeps a branch link for up to 12 hours: a replaced or
    /// deleted file's link is purged, best effort and not waited for.
    private func purgeJsDelivr(key: String) {
        guard let url = Self.purgeURL(publicBaseURL: config.publicBaseURL, key: key) else { return }
        Task.detached {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            _ = try? await REST.sharedSession.data(for: request)
        }
    }

    /// `https://purge.jsdelivr.net/gh/<owner>/<repo>@<branch>/<key>` for a
    /// jsDelivr Public Base URL; nil for another.
    static func purgeURL(publicBaseURL: String, key: String) -> URL? {
        guard GitHubLinks.style(of: publicBaseURL) == .jsDelivr,
              let link = PublicURLResolver.resolve(baseURL: publicBaseURL, objectKey: key),
              var components = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return nil }
        components.host = "purge.jsdelivr.net"
        return components.url
    }

    // MARK: - Requests

    /// `/repos/<owner>/<repo>/contents/<key>`, each part of the key encoded.
    func contentsPath(_ key: String) -> String {
        "/repos/\(repository)/contents/" + WebDAVBackend.encodeKey(key)
    }

    func request(_ method: String, _ path: String, query: [(String, String)] = [], accept: String = "application/vnd.github+json") throws -> URLRequest {
        var address = apiBase + path
        if !query.isEmpty { address += "?" + query.map { REST.encode($0.0) + "=" + REST.encode($0.1) }.joined(separator: "&") }
        guard let url = URL(string: address), url.scheme?.lowercased() == "https" || HTTPUploaderBackend.isLocal(url) else {
            throw StorageError.unknown(String(localized: "The GitHub API address has to start with https://."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static var userAgent: String {
        "Aktar/" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1")
    }

    /// One request with retries for 5xx, 429 and short rate limits.
    func call(_ method: String, _ path: String, query: [(String, String)] = [], json: Any? = nil, accept: String = "application/vnd.github+json") async throws -> (Data, HTTPURLResponse) {
        var request = try request(method, path, query: query, accept: accept)
        if let json {
            request.httpBody = REST.json(json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await REST.withRetries(delays: retryDelays) {
            let answer = try await REST.send(request, session: session)
            if let transient = Self.transient(answer.1, data: answer.0) { throw transient }
            return answer
        }
    }

    /// 5xx and 429, and a rate limit that resets within a minute, are
    /// tried again; a longer rate limit is an error saying when it ends.
    static func transient(_ response: HTTPURLResponse, data: Data) -> REST.Transient? {
        if isRateLimit(response, data: data) {
            let wait = rateLimitWait(response)
            guard wait <= 60 else { return nil }
            return REST.Transient(message: rateLimitMessage(response), wait: max(wait, 1))
        }
        return REST.transientIfRetryable(response)
    }

    static func isRateLimit(_ response: HTTPURLResponse, data: Data) -> Bool {
        guard response.statusCode == 403 || response.statusCode == 429 else { return false }
        if response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" { return true }
        let message = (REST.object(data).flatMap { REST.string($0["message"]) } ?? "").lowercased()
        return message.contains("rate limit")
    }

    /// Seconds until the limit resets: `retry-after`, else
    /// `x-ratelimit-reset` (Unix seconds), else a minute.
    static func rateLimitWait(_ response: HTTPURLResponse, now: Date = .now) -> Double {
        if let retry = response.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) { return retry }
        if let reset = response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(Double.init) {
            return max(0, reset - now.timeIntervalSince1970)
        }
        return 60
    }

    static func rateLimitMessage(_ response: HTTPURLResponse) -> String {
        let time = Date.now.addingTimeInterval(rateLimitWait(response)).formatted(date: .omitted, time: .shortened)
        return String(localized: "GitHub\u{2019}s rate limit was reached. Try again at \(time).")
    }

    /// What a status means (docs/more-destinations.md, "Errors").
    func check(_ response: HTTPURLResponse, data: Data, writing: Bool = false) throws {
        let status = response.statusCode
        if (200..<300).contains(status) { return }
        if Self.isRateLimit(response, data: data) { throw StorageError.unknown(Self.rateLimitMessage(response)) }
        let message = REST.object(data).flatMap { REST.string($0["message"]) } ?? ""
        switch status {
        case 401:
            throw StorageError.unknown(String(localized: "The token is wrong or expired."))
        case 403:
            throw cantWrite
        case 404 where writing:
            throw cantWrite
        case 409:
            throw StorageError.unknown(String(localized: "The branch changed while uploading."))
        case 300..<400:
            throw StorageError.unknown(String(localized: "GitHub answered with HTTP \(status).") + REST.preview(data))
        default:
            throw StorageError.unknown(String(localized: "GitHub answered with HTTP \(status).") + (message.isEmpty ? "" : " " + message))
        }
    }
}
