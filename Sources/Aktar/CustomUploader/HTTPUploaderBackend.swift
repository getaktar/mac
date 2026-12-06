import Foundation

/// A custom uploader as a destination (docs/custom-uploaders.md): the file
/// goes to the server in the request the destination describes (multipart
/// or the raw body), and the link is read from the answer with its
/// templates. The server picks the name, so nothing here can address a
/// file by key: those operations throw `StorageError.unsupported`, and the
/// controls asking for them are hidden (`StorageCapabilities.keys`).
///
/// Redirects are never followed for the upload or a delete, so the token
/// can't end up on another host.
final class HTTPUploaderBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    private let token: String

    init(config: DestinationConfig, credentials: StorageCredentials) {
        self.config = config
        token = credentials.secretAccessKey
    }

    private var uploader: HTTPUploader { config.httpUploader ?? HTTPUploader() }

    // MARK: - Test Connection

    /// Uploads a tiny PNG, opens the link it gets back the way someone it's
    /// shared with would, and deletes it again when the server gave a
    /// deletion link.
    func testConnection() async throws -> ConnectionResult {
        let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("aktar-test.png")
        try Self.testPNG.write(to: file)
        let result = try await upload(fileURL: file, objectKey: "aktar-test.png", contentType: "image/png", onlyIfNew: false, progress: nil)
        let publicLink = await S3Provider.probe(url: result.publicURL)
        var deleted = false
        if let deletion = result.deletionURL {
            deleted = (try? await delete(deletionURL: deletion)) != nil
        }
        return ConnectionResult(
            bucketReachable: true,
            writable: true,
            publicLink: publicLink,
            uploadedLink: result.publicURL,
            testFileStays: !deleted
        )
    }

    /// A 1×1 transparent PNG (70 bytes).
    static let testPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

    // MARK: - Uploading

    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        let definition = uploader
        if let problem = definition.problem() { throw StorageError.unknown(problem.localizedDescription) }
        if let problem = definition.endpointProblem(config.endpoint) { throw StorageError.unknown(problem) }
        let size = try S3Provider.fileSize(of: fileURL)
        // A service from the provider list says what it takes (Imgur:
        // images); checked before anything is sent.
        if let provider = UploadProviders.find(config.uploadProvider), let problem = provider.problem(contentType: contentType, size: size) {
            throw StorageError.unknown(problem)
        }
        // The name sent is the rendered path template's last part.
        let filename = (objectKey as NSString).lastPathComponent
        let file = HTTPUploader.FileInfo(filename: filename, mime: contentType)
        var request = try Self.request(
            method: definition.method,
            endpoint: config.endpoint,
            query: definition.query,
            headers: definition.headers,
            token: token,
            file: file
        )

        var bodyFile = fileURL
        var madeBody: URL?
        defer { if let madeBody { try? FileManager.default.removeItem(at: madeBody.deletingLastPathComponent()) } }
        switch definition.body {
        case .binary:
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        case .multipart:
            let boundary = "aktar-\(UUID().uuidString)"
            let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
            let body = folder.appendingPathComponent("body")
            try Self.writeMultipart(
                to: body,
                boundary: boundary,
                fields: definition.formFields.map { ($0.name, HTTPUploader.fill($0.value, token: token, file: file)) },
                fileField: HTTPUploader.fill(definition.fileField, token: token, file: file),
                filename: filename,
                contentType: contentType,
                fileURL: fileURL
            )
            madeBody = body
            bodyFile = body
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        }
        let bodySize = try S3Provider.fileSize(of: bodyFile)

        await progress?(0)
        let reporter = ProgressReporter(total: bodySize, report: progress)
        // Only a PUT can be sent again safely: a POST that timed out may
        // have made the file already.
        let retries = definition.method == "PUT" ? S3Provider.retryDelays.count : 0
        var attempt = 0
        while true {
            do {
                reporter.update(part: 0, sent: 0)
                let delegate = UploaderTaskDelegate { sent in reporter.update(part: 0, sent: sent) }
                let (data, response) = try await Self.session.upload(for: request, fromFile: bodyFile, delegate: delegate)
                guard let http = response as? HTTPURLResponse else { throw StorageError.network(String(localized: "No answer from the server.")) }
                let answer = UploaderTemplate.Answer(
                    body: data,
                    headers: Self.headers(of: http),
                    url: http.url,
                    filename: filename
                )
                try Self.check(http, answer: answer, definition: definition)
                await progress?(1)
                return try Self.result(answer: answer, definition: definition, byteSize: Int(size))
            } catch {
                if Task.isCancelled { throw CancellationError() }
                guard attempt < retries, error is UploaderTransient || S3Provider.isTransient(error) else {
                    throw Self.finalError(error)
                }
                try await Task.sleep(for: .seconds(S3Provider.retryDelays[attempt]))
                attempt += 1
            }
        }
    }

    /// The link, thumbnail and deletion link read from a 2xx answer.
    static func result(answer: UploaderTemplate.Answer, definition: HTTPUploader, byteSize: Int) throws -> UploadResult {
        let template = definition.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{response}" : definition.url
        let text = (try? UploaderTemplate.evaluate(template, answer: answer))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let link = webURL(text) else {
            throw StorageError.unknown(String(localized: "The server\u{2019}s answer didn\u{2019}t have a link.") + preview(answer.text))
        }
        func optional(_ template: String?) -> URL? {
            guard let template, !template.isEmpty,
                  let value = try? UploaderTemplate.evaluate(template, answer: answer) else { return nil }
            return webURL(value.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var key = link.path
        while key.hasPrefix("/") { key.removeFirst() }
        if key.isEmpty { key = answer.filename }
        return UploadResult(
            objectKey: key,
            publicURL: link,
            byteSize: byteSize,
            deletionURL: optional(definition.deletionURL),
            thumbnailURL: optional(definition.thumbnailURL)
        )
    }

    /// An absolute http(s) address, or nil.
    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host() != nil else { return nil }
        return url
    }

    /// " The answer began: …" with the first 200 characters, or nothing.
    static func preview(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let start = trimmed.count > 200 ? String(trimmed.prefix(200)) + "\u{2026}" : trimmed
        return " " + String(localized: "The answer began: \(start)")
    }

    /// A 2xx passes. A 3xx names where it pointed (not followed). Otherwise
    /// the definition's error message, when it reads anything, or a
    /// message for the status.
    private static func check(_ response: HTTPURLResponse, answer: UploaderTemplate.Answer, definition: HTTPUploader) throws {
        let status = response.statusCode
        if (200..<300).contains(status) { return }
        if (300..<400).contains(status) {
            let location = answer.header("Location") ?? ""
            throw StorageError.unknown(String(localized: "The server redirected the upload to \(location). Use that address as the Request URL."))
        }
        let custom = definition.errorMessage.flatMap { template in
            (try? UploaderTemplate.evaluate(template, answer: answer))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let message: String
        if let custom, !custom.isEmpty {
            message = String(localized: "The server said: \(custom)")
        } else {
            switch status {
            case 401, 403: message = String(localized: "The server turned the upload down (\(status)). Check the token.")
            case 404: message = String(localized: "The server has nothing at the Request URL (404).")
            case 413: message = String(localized: "The file is too big for this server (413).")
            default: message = String(localized: "The server answered \(status).") + preview(answer.text)
            }
        }
        if status == 429 || (500..<600).contains(status) { throw UploaderTransient(message: message) }
        throw StorageError.unknown(message)
    }

    private static func finalError(_ error: Error) -> Error {
        if let transient = error as? UploaderTransient { return StorageError.unknown(transient.message) }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return CancellationError() }
            return StorageError.network(urlError.localizedDescription)
        }
        return error
    }

    static func headers(of response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            if let name = name as? String { headers[name] = "\(value)" }
        }
        return headers
    }

    /// The request without its body: the endpoint and query with the
    /// request tokens filled in (file name parts percent-encoded), and the
    /// headers.
    static func request(
        method: String,
        endpoint: String,
        query: [HTTPUploader.Field],
        headers: [HTTPUploader.Field],
        token: String,
        file: HTTPUploader.FileInfo?
    ) throws -> URLRequest {
        let filled = HTTPUploader.fill(endpoint.trimmingCharacters(in: .whitespacesAndNewlines), token: token, file: file, encode: true)
        guard var components = URLComponents(string: filled), let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http", components.host != nil else {
            throw StorageError.unknown(String(localized: "The Request URL isn\u{2019}t a valid web address."))
        }
        if !query.isEmpty {
            var items = components.queryItems ?? []
            for field in query {
                items.append(URLQueryItem(name: field.name, value: HTTPUploader.fill(field.value, token: token, file: file)))
            }
            components.queryItems = items
        }
        guard let url = components.url else {
            throw StorageError.unknown(String(localized: "The Request URL isn\u{2019}t a valid web address."))
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for field in headers where !field.name.trimmingCharacters(in: .whitespaces).isEmpty {
            request.setValue(HTTPUploader.fill(field.value, token: token, file: file), forHTTPHeaderField: field.name)
        }
        return request
    }

    /// `multipart/form-data`: the fields in order, then the file, streamed
    /// into `url` a megabyte at a time.
    static func writeMultipart(
        to url: URL,
        boundary: String,
        fields: [(String, String)],
        fileField: String,
        filename: String,
        contentType: String,
        fileURL: URL
    ) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        func quoted(_ s: String) -> String {
            s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        }
        var head = ""
        for (name, value) in fields {
            head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(name))\"\r\n\r\n\(value)\r\n"
        }
        head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(quoted(fileField))\"; filename=\"\(quoted(filename))\"\r\nContent-Type: \(contentType)\r\n\r\n"
        try out.write(contentsOf: Data(head.utf8))
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try out.write(contentsOf: chunk)
        }
        try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
    }

    // MARK: - Deleting

    /// Sends the definition's delete method to an upload's deletion link.
    /// The request's headers go along only to the endpoint's own host. 2xx
    /// and 404 count as deleted.
    func delete(deletionURL: URL) async throws {
        let definition = uploader
        guard let scheme = deletionURL.scheme?.lowercased(), scheme == "https" || (scheme == "http" && Self.isLocal(deletionURL)) else {
            throw StorageError.unknown(String(localized: "The deletion link isn\u{2019}t https, so Aktar didn\u{2019}t open it."))
        }
        var request = URLRequest(url: deletionURL)
        request.httpMethod = HTTPUploader.deleteMethods.contains(definition.deleteMethod) ? definition.deleteMethod : "GET"
        if let endpoint = URL(string: config.endpoint), endpoint.host()?.lowercased() == deletionURL.host()?.lowercased() {
            for field in definition.headers where !field.name.trimmingCharacters(in: .whitespaces).isEmpty {
                request.setValue(HTTPUploader.fill(field.value, token: token, file: nil), forHTTPHeaderField: field.name)
            }
        }
        let (data, response) = try await Self.session.data(for: request, delegate: UploaderTaskDelegate())
        guard let http = response as? HTTPURLResponse else { throw StorageError.network(String(localized: "No answer from the server.")) }
        if (200..<300).contains(http.statusCode) || http.statusCode == 404 { return }
        throw StorageError.unknown(String(localized: "The server didn\u{2019}t delete the file (\(http.statusCode)).") + Self.preview(String(decoding: data, as: UTF8.self)))
    }

    static func isLocal(_ url: URL) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host()?.lowercased() ?? "")
    }

    // MARK: - What a custom uploader can't do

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

    /// No cookies, no stored passwords and no cache; 60 seconds without a
    /// byte per request.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()
}

/// A 429 or 5xx, retried for a PUT.
private struct UploaderTransient: Error {
    let message: String
}

/// Upload progress, no redirects, and no password prompts.
private final class UploaderTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let onProgress: (@Sendable (Int64) -> Void)?

    init(onProgress: (@Sendable (Int64) -> Void)? = nil) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        onProgress?(totalBytesSent)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM, NSURLAuthenticationMethodNegotiate:
            completionHandler(.rejectProtectionSpace, nil)
        default:
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
