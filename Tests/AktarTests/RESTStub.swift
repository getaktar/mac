import Foundation

/// A fake server for the REST destinations' tests: every request a session
/// made with `RESTStub.session()` is recorded (with its body, also one
/// streamed from a file) and answered by the handler the test set.
final class RESTStub: @unchecked Sendable {
    struct Request {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data

        var path: String { url.path }
        var query: [String: String] {
            Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        }
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
        func header(_ name: String) -> String? {
            headers.first { $0.key.lowercased() == name.lowercased() }?.value
        }
        var bodyText: String { String(decoding: body, as: UTF8.self) }
    }

    struct Answer {
        var status: Int
        var body: Data
        var headers: [String: String]

        static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) -> Answer {
            Answer(status: status, body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a })
        }

        static func status(_ status: Int, _ text: String = "", headers: [String: String] = [:]) -> Answer {
            Answer(status: status, body: Data(text.utf8), headers: headers)
        }
    }

    static let shared = RESTStub()

    private let lock = NSLock()
    private var handler: (Request) -> Answer = { _ in .status(404) }
    private var recorded: [Request] = []

    /// Starts over with `handler` answering.
    func reset(_ handler: @escaping (Request) -> Answer) {
        lock.withLock {
            self.handler = handler
            recorded = []
        }
    }

    var requests: [Request] { lock.withLock { recorded } }

    fileprivate func answer(_ request: Request) -> Answer {
        lock.withLock {
            recorded.append(request)
            return handler(request)
        }
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RESTStubProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private final class RESTStubProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let recorded = RESTStub.Request(
            method: request.httpMethod ?? "GET",
            url: request.url!,
            headers: request.allHTTPHeaderFields ?? [:],
            body: body
        )
        let answer = RESTStub.shared.answer(recorded)
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A small file in a temporary folder of its own.
func makeTempFile(named name: String, contents: Data) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AktarTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(name)
    try contents.write(to: file)
    return file
}
