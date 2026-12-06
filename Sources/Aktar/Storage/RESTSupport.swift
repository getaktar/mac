import Foundation

/// What the destinations behind a JSON API share (GitHub, Immich, pCloud,
/// Nextcloud's share API; docs/more-destinations.md): a session without
/// cookies or stored passwords, requests that never follow a redirect (a
/// token never goes to another host), S3's retry delays for what may pass,
/// and reading JSON leniently.
enum REST {
    /// No cookies, no stored passwords and no cache; 60 seconds without a
    /// byte per request, a big body takes as long as it needs.
    static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    /// A failure that may pass: a 5xx, a 429, a rate limit. `wait` is how
    /// long the server asked for, when it said.
    struct Transient: Error {
        let message: String
        var wait: Double? = nil
    }

    /// Runs `operation` again after each of `delays` while it fails in a
    /// way that may pass, then throws the last error as the app's own.
    static func withRetries<T>(delays: [Double], _ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                guard attempt < delays.count, error is Transient || S3Provider.isTransient(error) else {
                    throw finalError(error)
                }
                let wait = (error as? Transient)?.wait ?? delays[attempt]
                if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
                attempt += 1
            }
        }
    }

    static func finalError(_ error: Error) -> Error {
        if let transient = error as? Transient { return StorageError.network(transient.message) }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return CancellationError() }
            return StorageError.network(urlError.localizedDescription)
        }
        return error
    }

    // MARK: - Sending

    /// One request with its body in memory (or none). Redirects aren't
    /// followed: a 3xx comes back as the answer.
    static func send(_ request: URLRequest, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: RESTTaskDelegate())
        guard let http = response as? HTTPURLResponse else {
            throw Transient(message: String(localized: "The server didn\u{2019}t answer."))
        }
        return (data, http)
    }

    /// One request whose body is the file at `bodyFile`, with progress.
    static func upload(_ request: URLRequest, fromFile bodyFile: URL, session: URLSession, progress: (@Sendable (Int64) -> Void)? = nil) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.upload(for: request, fromFile: bodyFile, delegate: RESTTaskDelegate(onProgress: progress))
        guard let http = response as? HTTPURLResponse else {
            throw Transient(message: String(localized: "The server didn\u{2019}t answer."))
        }
        return (data, http)
    }

    /// Downloads to a temporary file; the caller moves or removes it.
    static func download(_ request: URLRequest, session: URLSession) async throws -> (URL, HTTPURLResponse) {
        let (location, response) = try await session.download(for: request, delegate: RESTTaskDelegate())
        guard let http = response as? HTTPURLResponse else {
            try? FileManager.default.removeItem(at: location)
            throw Transient(message: String(localized: "The server didn\u{2019}t answer."))
        }
        return (location, http)
    }

    /// A 5xx or 429 as `Transient`, with the wait from `Retry-After`.
    static func transientIfRetryable(_ response: HTTPURLResponse) -> Transient? {
        let status = response.statusCode
        guard status == 429 || (500..<600).contains(status) else { return nil }
        let wait = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init).map { min($0, 60) }
        return Transient(message: String(localized: "The server answered with HTTP \(status)."), wait: wait)
    }

    // MARK: - Bodies

    /// `application/x-www-form-urlencoded`, in order.
    static func formBody(_ fields: [(String, String)]) -> Data {
        Data(fields.map { encode($0.0) + "=" + encode($0.1) }.joined(separator: "&").utf8)
    }

    /// RFC 3986 unreserved characters stay; everything else is encoded.
    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlUnreservedAllowed) ?? value
    }

    /// JSON as an object, or nil.
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func json(_ value: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])) ?? Data()
    }

    /// A string, or a number written as one (ids come both ways).
    static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String: return text
        case let number as NSNumber: return number.stringValue
        default: return nil
        }
    }

    static func int64(_ value: Any?) -> Int64? {
        switch value {
        case let number as NSNumber: return number.int64Value
        case let text as String: return Int64(text)
        default: return nil
        }
    }

    /// The first 200 characters of an answer, for an error message.
    static func preview(_ data: Data) -> String {
        HTTPUploaderBackend.preview(String(decoding: data.prefix(2000), as: UTF8.self))
    }

    /// `a/b/c.png` has `..`, an empty segment or a backslash in no part,
    /// and doesn't start with `/`.
    static func isSafeKey(_ key: String) -> Bool {
        guard !key.isEmpty, !key.hasPrefix("/"), !key.contains("\\"), !key.contains("\u{0}") else { return false }
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        for (index, part) in parts.enumerated() {
            if part == ".." || part == "." { return false }
            // A folder key ends with "/", its last part empty.
            if part.isEmpty, index != parts.count - 1 { return false }
        }
        return true
    }

    static var unsafeKey: StorageError {
        .unknown(String(localized: "This file name can\u{2019}t be used here."))
    }

    /// A 70-byte PNG in a temporary folder of its own, for Test Connection.
    static func testPNG() throws -> URL {
        let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
        let file = folder.appendingPathComponent("aktar-test.png")
        try HTTPUploaderBackend.testPNG.write(to: file)
        return file
    }

    /// Opens `url` the way someone it's shared with would, a few times
    /// over `seconds` while it doesn't load yet (a CDN's first fetch).
    static func probe(_ url: URL, retryingFor seconds: Double = 0) async -> PublicLinkCheck {
        let start = Date.now
        var check = await S3Provider.probe(url: url)
        while check != .reachable, Date.now.timeIntervalSince(start) < seconds {
            try? await Task.sleep(for: .seconds(2))
            check = await S3Provider.probe(url: url)
        }
        return check
    }
}

/// No redirects, progress for uploads, and no password prompts: every
/// request carries its own token.
final class RESTTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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

/// Runs operations one at a time, in the order they asked, across tasks:
/// GitHub answers 409 when two contents writes to a repository overlap.
actor SerialGate {
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        return try await operation()
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }

    /// One gate per name (a repository), for the life of the app.
    static func named(_ name: String) -> SerialGate {
        gates.withLock { gates in
            if let gate = gates[name] { return gate }
            let gate = SerialGate()
            gates[name] = gate
            return gate
        }
    }

    private static let gates = LockedDictionary()

    final class LockedDictionary: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [String: SerialGate] = [:]
        func withLock<R>(_ body: (inout [String: SerialGate]) -> R) -> R {
            lock.withLock { body(&value) }
        }
    }
}
