import CryptoKit
import Foundation
import Network

struct HTTPRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    /// Header names are lowercased.
    let headers: [String: String]
    /// Small bodies are kept in memory; larger ones are streamed to
    /// `bodyFile` instead and `body` is left empty.
    let body: Data
    let bodyFile: URL?
    /// Every query item in order, for repeatable parameters (`tag`).
    var queryItems: [URLQueryItem] = []
    /// The token the request came with (docs/api-tokens.md).
    var token: APITokenMatch?

    func queryValues(_ name: String) -> [String] {
        queryItems.filter { $0.name == name }.compactMap(\.value)
    }
}

struct HTTPResponse: Sendable {
    var status: Int
    var body: Data
    var contentType = "application/json; charset=utf-8"

    static func json(_ status: Int, _ value: some Encodable) -> HTTPResponse {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = (try? encoder.encode(value)) ?? Data("{}".utf8)
        return HTTPResponse(status: status, body: data)
    }

    static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(status, ["error": message])
    }

    static let noContent = HTTPResponse(status: 204, body: Data())
}

/// A deliberately tiny HTTP/1.1 server for the local API: loopback only,
/// one request per connection, `Content-Length` bodies only (no chunked
/// encoding), and every request must carry the bearer token. Callers are
/// local tools like the Raycast extension, never browsers, so any request
/// with an `Origin` header is refused outright.
///
/// The one request without the token is `GET /v1/hello?nonce=<nonce>`,
/// which lets a client check that this really is Aktar before it sends the
/// token to the port: the answer is
/// `{"app": "Aktar", "proof": hex(HMAC-SHA256(token, "aktar-hello-v1:" + nonce))}`,
/// which only something that knows the token can make. With
/// `client=<token id>` the proof is made with that named token instead
/// (docs/api-tokens.md).
///
/// Requests that pass the token check, and those refused with 401 or 403,
/// go to the access log; `/v1/hello` doesn't.
final class LocalHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    enum State: Sendable, Equatable {
        case starting
        case ready
        case failed(String)
    }

    private let port: UInt16
    private let tokens: APITokenRegistry
    private let accessLog: AccessLog?
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.getaktar.mac.local-api")
    private var listener: NWListener?
    /// Open connections and the bodies they're writing to disk; only
    /// touched on `queue`.
    private var openConnections = 0
    private var reservedBodyBytes: Int64 = 0

    /// More connections than any companion opens at once; the rest are
    /// closed right away.
    static let maxConnections = 32
    /// The largest object S3 takes.
    static let maxBodySize: Int64 = 5 * 1024 * 1024 * 1024 * 1024
    /// What a streamed body must leave free on the disk.
    static let minimumFreeSpace: Int64 = 2 * 1024 * 1024 * 1024

    init(port: UInt16, tokens: APITokenRegistry, accessLog: AccessLog? = nil, handler: @escaping Handler) {
        self.port = port
        self.tokens = tokens
        self.accessLog = accessLog
        self.handler = handler
    }

    /// A server that knows only a Default token.
    convenience init(port: UInt16, token: String, handler: @escaping Handler) {
        self.init(port: port, tokens: APITokenRegistry(defaultToken: token), handler: handler)
    }

    func start(onStateChange: @escaping @Sendable (State) -> Void) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw LocalAPIError.invalidPort
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.allowLocalEndpointReuse = true

        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                onStateChange(.ready)
            case .failed(let error):
                onStateChange(.failed(error.localizedDescription))
            case .waiting(let error):
                onStateChange(.failed(error.localizedDescription))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, self.openConnections < Self.maxConnections else {
                connection.cancel()
                return
            }
            self.openConnections += 1
            HTTPConnection(connection: connection, server: self).start()
        }
        self.listener = listener
        onStateChange(.starting)
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    fileprivate var connectionQueue: DispatchQueue { queue }
    fileprivate var requestHandler: Handler { handler }

    fileprivate func connectionClosed() {
        openConnections -= 1
    }

    /// Room on the disk for a body of `bytes` that's streamed to a file,
    /// counting the bodies other connections are still receiving.
    fileprivate func reserveBody(_ bytes: Int64, in folder: URL) -> Bool {
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
        if let free, bytes + reservedBodyBytes > free - Self.minimumFreeSpace { return false }
        reservedBodyBytes += bytes
        return true
    }

    fileprivate func releaseBody(_ bytes: Int64) {
        reservedBodyBytes -= bytes
    }

    /// What the token check decided for a request.
    fileprivate enum Verdict {
        /// Answered without going further.
        case answer(HTTPResponse)
        /// Goes on to the body and the router.
        case allowed
    }

    /// Checked as soon as the headers arrive, before any body is read, so an
    /// unauthorized upload is refused without buffering it first. Also
    /// answers `/v1/hello`, which needs no token. `match` is the token the
    /// request carried, if any, for the request and the access log.
    fileprivate func verdict(for head: RequestHead) -> (verdict: Verdict, match: APITokenMatch?, logged: Bool) {
        let match = head.headers["authorization"].flatMap { authorization -> APITokenMatch? in
            guard authorization.hasPrefix("Bearer ") else { return nil }
            return tokens.match(bearer: String(authorization.dropFirst(7)))
        }
        if head.headers["origin"] != nil {
            return (.answer(.error(403, "Browser requests are not allowed.")), match, true)
        }
        let allowedHosts = ["127.0.0.1:\(port)", "localhost:\(port)"]
        guard let host = head.headers["host"]?.lowercased(), allowedHosts.contains(host) else {
            return (.answer(.error(403, "Unexpected Host header.")), match, true)
        }
        if head.path == "/v1/hello" {
            let token = tokens.helloToken(client: head.query["client"])
            return (.answer(Self.hello(method: head.method, nonce: head.query["nonce"], token: token)), nil, false)
        }
        guard let match else {
            return (.answer(.error(401, "Missing or invalid API token.")), nil, true)
        }
        tokens.touch(id: match.id)
        if let refusal = Self.accessRefusal(method: head.method, path: head.path, access: match.access) {
            return (.answer(refusal), match, true)
        }
        if head.headers["transfer-encoding"] != nil {
            return (.answer(.error(411, "Send a Content-Length instead of a chunked body.")), match, true)
        }
        if Int64(head.contentLength) > Self.maxBodySize {
            return (.answer(.error(413, "The request body is too large.")), match, true)
        }
        return (.allowed, match, true)
    }

    /// A read-only token may only read: `GET` and `HEAD`, and text
    /// recognition, which changes nothing (docs/screen-recording.md, part 4).
    static func accessRefusal(method: String, path: String = "", access: APIToken.Access) -> HTTPResponse? {
        guard access == .read, !["GET", "HEAD"].contains(method) else { return nil }
        if method == "POST", path == "/v1/text-recognition" { return nil }
        return .error(403, "This token can only read.")
    }

    fileprivate func log(_ head: RequestHead, match: APITokenMatch?, status: Int) {
        accessLog?.record(
            tokenId: match?.id,
            client: match?.name,
            method: head.method,
            path: head.path,
            status: status,
            bytes: Int64(max(head.contentLength, 0))
        )
    }

    /// The answer to `/v1/hello`: proof that this server knows `token`,
    /// for a nonce the client picked, and nothing else.
    static func hello(method: String, nonce: String?, token: String) -> HTTPResponse {
        guard method == "GET" else { return .error(405, "Method not allowed.") }
        guard let nonce, isValidHelloNonce(nonce) else {
            return .error(400, "Send a nonce of 16 to 128 letters, digits, \"-\" or \"_\".")
        }
        return .json(200, ["app": "Aktar", "proof": helloProof(nonce: nonce, token: token)])
    }

    static func isValidHelloNonce(_ nonce: String) -> Bool {
        (16...128).contains(nonce.utf8.count) && nonce.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
        }
    }

    /// Lowercase hex of HMAC-SHA256 keyed with the token's UTF-8 bytes,
    /// over "aktar-hello-v1:" + nonce.
    static func helloProof(nonce: String, token: String) -> String {
        let code = HMAC<SHA256>.authenticationCode(
            for: Data("aktar-hello-v1:\(nonce)".utf8),
            using: SymmetricKey(data: Data(token.utf8))
        )
        return code.map { String(format: "%02x", $0) }.joined()
    }

}

enum LocalAPIError: Error, LocalizedError {
    case invalidPort

    var errorDescription: String? {
        switch self {
        case .invalidPort: return String(localized: "The port must be a number between 1024 and 65535.")
        }
    }
}

fileprivate struct RequestHead {
    let method: String
    let path: String
    let query: [String: String]
    let queryItems: [URLQueryItem]
    let headers: [String: String]
    let contentLength: Int

    /// Parses the request line and headers (everything before the blank line).
    init?(_ data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3 else { return nil }
        method = String(requestLine[0]).uppercased()

        guard let components = URLComponents(string: String(requestLine[1])) else { return nil }
        path = components.path
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        self.query = query
        queryItems = components.queryItems ?? []

        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        self.headers = headers
        contentLength = Int(headers["content-length"] ?? "0") ?? -1
    }
}

/// One request/response exchange. All state is touched only on the
/// server's serial queue.
private final class HTTPConnection: @unchecked Sendable {
    private static let maxHeaderSize = 64 * 1024
    private static let maxInMemoryBody = 1024 * 1024
    private static let headerTimeout: DispatchTimeInterval = .seconds(30)
    private static let headerTerminator = Data("\r\n\r\n".utf8)

    private let connection: NWConnection
    private let server: LocalHTTPServer
    private var buffer = Data()
    private var head: RequestHead?
    /// Set once the request is known to belong in the access log.
    private var logHead: RequestHead?
    private var tokenMatch: APITokenMatch?
    private var bodyFile: URL?
    private var bodyHandle: FileHandle?
    private var bodyReceived = 0
    private var reservedBytes: Int64 = 0
    private var hasResponded = false
    private var isFinished = false

    init(connection: NWConnection, server: LocalHTTPServer) {
        self.connection = connection
        self.server = server
    }

    func start() {
        let queue = server.connectionQueue
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.headerTimeout) { [self] in
            if head == nil, !isFinished { finish() }
        }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                consume(data)
            }
            if isFinished { return }
            if error != nil || isComplete {
                finish()
                return
            }
            receive()
        }
    }

    private func consume(_ data: Data) {
        guard !hasResponded else { return }
        guard head == nil else {
            appendBody(data)
            return
        }
        buffer.append(data)
        guard let range = buffer.range(of: Self.headerTerminator) else {
            if buffer.count > Self.maxHeaderSize { respond(.error(431, "Request headers are too large.")) }
            return
        }
        guard let parsed = RequestHead(buffer[..<range.lowerBound]), parsed.contentLength >= 0 else {
            respond(.error(400, "Malformed request."))
            return
        }
        let (verdict, match, logged) = server.verdict(for: parsed)
        if logged { logHead = parsed }
        tokenMatch = match
        if case .answer(let response) = verdict {
            respond(response)
            return
        }
        head = parsed
        let rest = buffer[range.upperBound...]
        buffer = Data()
        if parsed.contentLength > Self.maxInMemoryBody {
            openBodyFile(length: Int64(parsed.contentLength))
            guard !hasResponded else { return }
        }
        appendBody(Data(rest))
    }

    private func openBodyFile(length: Int64) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("AktarLocalAPI", isDirectory: true)
            .appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A body that would fill the disk is refused before it's written.
        guard server.reserveBody(length, in: url.deletingLastPathComponent()) else {
            respond(.error(413, "There isn\u{2019}t enough free disk space for this request body."))
            return
        }
        reservedBytes = length
        FileManager.default.createFile(atPath: url.path, contents: nil)
        bodyFile = url
        bodyHandle = try? FileHandle(forWritingTo: url)
        if bodyHandle == nil { respond(.error(500, "Could not buffer the request body.")) }
    }

    private func appendBody(_ data: Data) {
        guard let head, !hasResponded else { return }
        let remaining = head.contentLength - bodyReceived
        let chunk = data.prefix(max(remaining, 0))
        if let bodyHandle {
            do {
                try bodyHandle.write(contentsOf: chunk)
            } catch {
                respond(.error(500, "Could not buffer the request body."))
                return
            }
        } else {
            buffer.append(chunk)
        }
        bodyReceived += chunk.count
        if bodyReceived >= head.contentLength {
            dispatch(head)
        }
    }

    private func dispatch(_ head: RequestHead) {
        try? bodyHandle?.close()
        bodyHandle = nil
        let request = HTTPRequest(
            method: head.method,
            path: head.path,
            query: head.query,
            headers: head.headers,
            body: bodyFile == nil ? buffer : Data(),
            bodyFile: bodyFile,
            queryItems: head.queryItems,
            token: tokenMatch
        )
        buffer = Data()
        let handler = server.requestHandler
        let queue = server.connectionQueue
        Task {
            let response = await handler(request)
            queue.async { [self] in respond(response) }
        }
    }

    private func respond(_ response: HTTPResponse) {
        guard !hasResponded, !isFinished else { return }
        hasResponded = true
        if let logHead { server.log(logHead, match: tokenMatch, status: response.status) }
        var header = "HTTP/1.1 \(response.status) \(Self.reason(for: response.status))\r\n"
        header += "Content-Type: \(response.contentType)\r\n"
        header += "Content-Length: \(response.body.count)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(response.body)
        connection.send(content: payload, completion: .contentProcessed { [self] _ in finish() })
    }

    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        try? bodyHandle?.close()
        if let bodyFile { try? FileManager.default.removeItem(at: bodyFile) }
        server.releaseBody(reservedBytes)
        reservedBytes = 0
        server.connectionClosed()
        connection.cancel()
    }

    private static func reason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 411: return "Length Required"
        case 413: return "Content Too Large"
        case 422: return "Unprocessable Content"
        case 431: return "Request Header Fields Too Large"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "Internal Server Error"
        }
    }
}
