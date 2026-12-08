import Network
import XCTest

/// Named API tokens, read-only access, `/v1/hello?client=` and the access
/// log (docs/api-tokens.md, "Tests").
final class APITokensTests: XCTestCase {
    private let defaultToken = "default-token-for-tests"

    private func readToken(_ secret: String = "akt_read-token-for-tests") -> APIToken {
        APIToken(id: APITokens.id(for: secret), name: "Viewer", token: secret, access: .read, createdAt: Date(), lastUsedAt: nil)
    }

    private func fullToken(_ secret: String = "akt_full-token-for-tests") -> APIToken {
        APIToken(id: APITokens.id(for: secret), name: "Raycast", token: secret, access: .full, createdAt: Date(), lastUsedAt: nil)
    }

    private func tempLog(now: @escaping @Sendable () -> Date = { Date() }) -> AccessLog {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("access-log-\(UUID().uuidString).jsonl")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return AccessLog(fileURL: url, now: now)
    }

    // MARK: - Tokens

    func testNewTokenFormatAndID() {
        let token = APITokens.generate()
        XCTAssertTrue(token.hasPrefix("akt_"))
        XCTAssertEqual(token.count, 4 + 43)
        XCTAssertNil(token.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        XCTAssertNotEqual(APITokens.generate(), token)
        // printf 'test-token' | shasum -a 256 | cut -c1-16
        XCTAssertEqual(APITokens.id(for: "test-token"), "4c5dc9b7708905f7")
        XCTAssertEqual(APITokenKeychain.generateDefault().count, 64)
    }

    func testNameRules() {
        XCTAssertEqual(try APITokens.checkName("  CLI  ", existing: []).get(), "CLI")
        XCTAssertEqual(APITokens.checkName("   ", existing: []), .failure(.init(problem: .empty)))
        XCTAssertEqual(APITokens.checkName(String(repeating: "a", count: 61), existing: []), .failure(.init(problem: .tooLong)))
        XCTAssertNoThrow(try APITokens.checkName(String(repeating: "a", count: 60), existing: []).get())
        XCTAssertEqual(APITokens.checkName("raycast", existing: ["Raycast"]), .failure(.init(problem: .taken)))
        XCTAssertEqual(APITokens.checkName("default", existing: []), .failure(.init(problem: .taken)))
    }

    func testStoredFormat() throws {
        let token = APIToken(id: "abc", name: "CLI", token: "akt_x", access: .read, createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil)
        let data = try APITokenKeychain.encoder.encode([token])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(json.first?["access"] as? String, "read")
        XCTAssertEqual(json.first?["createdAt"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertTrue(json.first?["lastUsedAt"] is NSNull)
        XCTAssertEqual(try APITokenKeychain.decoder.decode([APIToken].self, from: data), [token])
    }

    func testRegistryMatchesAndTouchesOncePerMinute() {
        let full = fullToken()
        let registry = APITokenRegistry(defaultToken: defaultToken, named: [full])
        XCTAssertEqual(registry.match(bearer: defaultToken)?.isDefault, true)
        XCTAssertEqual(registry.match(bearer: full.token)?.name, "Raycast")
        XCTAssertNil(registry.match(bearer: "nope"))
        XCTAssertEqual(registry.infos.map(\.name), ["Default", "Raycast"])

        let start = Date()
        XCTAssertTrue(registry.touch(id: full.id, now: start))
        XCTAssertFalse(registry.touch(id: full.id, now: start.addingTimeInterval(30)))
        XCTAssertTrue(registry.touch(id: full.id, now: start.addingTimeInterval(61)))
        XCTAssertTrue(registry.touch(id: APITokens.id(for: defaultToken), now: start))
        XCTAssertEqual(registry.defaultTokenLastUsedAt, start)
    }

    // MARK: - hello

    func testHelloWithNoKnownAndUnknownClient() async throws {
        let full = fullToken()
        let registry = APITokenRegistry(defaultToken: defaultToken, named: [full])
        let (server, port) = try await startServer(registry, log: nil)
        defer { server.stop() }
        let nonce = "n0nce_for-the-hello-check"

        func proof(_ query: String) async throws -> String? {
            let answer = try await send("GET /v1/hello?nonce=\(nonce)\(query) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n", port: port)
            XCTAssertTrue(answer.hasPrefix("HTTP/1.1 200 "), answer)
            let body = try XCTUnwrap(answer.components(separatedBy: "\r\n\r\n").last)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: String])
            XCTAssertEqual(json["app"], "Aktar")
            return json["proof"]
        }

        let defaultProof = LocalHTTPServer.helloProof(nonce: nonce, token: defaultToken)
        let none = try await proof("")
        XCTAssertEqual(none, defaultProof)
        let known = try await proof("&client=\(full.id)")
        XCTAssertEqual(known, LocalHTTPServer.helloProof(nonce: nonce, token: full.token))
        // An unknown id falls back to the Default token, so it can't be told
        // apart from a known one by the shape of the answer.
        let unknown = try await proof("&client=\(APITokens.id(for: "not-a-known-token"))")
        XCTAssertEqual(unknown, defaultProof)
    }

    // MARK: - Access levels and the log

    func testReadOnlyTokenCanOnlyReadAndRefusalsAreLogged() async throws {
        let read = readToken()
        let registry = APITokenRegistry(defaultToken: defaultToken, named: [read])
        let log = tempLog()
        let (server, port) = try await startServer(registry, log: log)
        defer { server.stop() }
        let auth = "Authorization: Bearer \(read.token)\r\n"

        let get = try await send("GET /v1/uploads?query=secret-name HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(auth)\r\n", port: port)
        XCTAssertTrue(get.hasPrefix("HTTP/1.1 200 "), get)
        let post = try await send("POST /v1/uploads?filename=a.txt HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(auth)Content-Length: 5\r\n\r\nhello", port: port)
        XCTAssertTrue(post.hasPrefix("HTTP/1.1 403 "), post)
        XCTAssertTrue(post.contains("This token can only read."), post)
        let delete = try await send("DELETE /v1/uploads/x HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\(auth)\r\n", port: port)
        XCTAssertTrue(delete.hasPrefix("HTTP/1.1 403 "), delete)
        let anonymous = try await send("GET /v1/status HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer wrong\r\n\r\n", port: port)
        XCTAssertTrue(anonymous.hasPrefix("HTTP/1.1 401 "), anonymous)
        _ = try await send("GET /v1/hello?nonce=n0nce_for-the-hello-check HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n\r\n", port: port)

        let entries = log.latest().reversed().map { $0 }
        XCTAssertEqual(entries.map(\.status), [200, 403, 403, 401])
        XCTAssertEqual(entries.map(\.method), ["GET", "POST", "DELETE", "GET"])
        XCTAssertEqual(entries[0].path, "/v1/uploads")
        XCTAssertEqual(entries[0].client, "Viewer")
        XCTAssertEqual(entries[1].tokenId, read.id)
        XCTAssertEqual(entries[1].bytes, 5)
        XCTAssertNil(entries[3].tokenId)
        XCTAssertNil(entries[3].client)
        let file = String(decoding: log.contents(), as: UTF8.self)
        XCTAssertFalse(file.contains("secret-name"))
        XCTAssertFalse(file.contains("filename"))
        XCTAssertFalse(file.contains("hello"))
        XCTAssertFalse(file.contains(read.token))
        XCTAssertTrue(file.contains("\"tokenId\":null"), file)
    }

    func testRevokedTokenGets401() async throws {
        let full = fullToken()
        let registry = APITokenRegistry(defaultToken: defaultToken, named: [full])
        let (server, port) = try await startServer(registry, log: nil)
        defer { server.stop() }
        let request = "POST /v1/uploads HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(full.token)\r\nContent-Length: 0\r\n\r\n"

        let before = try await send(request, port: port)
        XCTAssertTrue(before.hasPrefix("HTTP/1.1 200 "), before)
        registry.setNamed([])
        let after = try await send(request, port: port)
        XCTAssertTrue(after.hasPrefix("HTTP/1.1 401 "), after)
        // The Default token is untouched.
        let viaDefault = try await send("GET /v1/status HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAuthorization: Bearer \(defaultToken)\r\n\r\n", port: port)
        XCTAssertTrue(viaDefault.hasPrefix("HTTP/1.1 200 "), viaDefault)
    }

    @MainActor
    func testTokenListNeedsFullAccessAndHasNoSecrets() throws {
        let read = readToken()
        let full = fullToken()
        let registry = APITokenRegistry(defaultToken: defaultToken, named: [full, read])
        func request(_ token: APIToken?) -> HTTPRequest {
            var request = HTTPRequest(method: "GET", path: "/v1/tokens", query: [:], headers: [:], body: Data(), bodyFile: nil)
            request.token = token.flatMap { registry.match(bearer: $0.token) }
            return request
        }
        XCTAssertEqual(APITokenAPI.list(registry, request: request(read)).status, 403)
        let answer = APITokenAPI.list(registry, request: request(full))
        XCTAssertEqual(answer.status, 200)
        let text = String(decoding: answer.body, as: UTF8.self)
        XCTAssertFalse(text.contains(full.token))
        XCTAssertFalse(text.contains(defaultToken))
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: answer.body) as? [[String: Any]])
        XCTAssertEqual(list.map { $0["name"] as? String }, ["Default", "Raycast", "Viewer"])
        XCTAssertEqual(list.first?["isDefault"] as? Bool, true)
        XCTAssertEqual(list.last?["access"] as? String, "read")
    }

    // MARK: - Trimming

    func testLogTrimsByCountAndAge() throws {
        let clock = Clock(Date(timeIntervalSince1970: 2_000_000_000))
        let log = tempLog(now: { clock.now })
        // 10 lines from 40 days ago, then more than the cap.
        clock.now = Date(timeIntervalSince1970: 2_000_000_000 - 40 * 86_400)
        for _ in 0..<10 { log.record(tokenId: nil, client: nil, method: "GET", path: "/old", status: 200, bytes: 0) }
        clock.now = Date(timeIntervalSince1970: 2_000_000_000)
        for index in 0..<(AccessLog.maxLines + 50) {
            log.record(tokenId: "t", client: "c", method: "GET", path: "/v1/n\(index)?q=secret", status: 200, bytes: 0)
        }
        log.trim()
        let lines = String(decoding: log.contents(), as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, AccessLog.maxLines)
        XCTAssertFalse(lines.contains { $0.contains("/old") })
        XCTAssertTrue(lines.last?.contains("/v1/n\(AccessLog.maxLines + 49)\"") == true)
        XCTAssertFalse(lines.contains { $0.contains("secret") })
        XCTAssertEqual(log.latest(1).first?.path, "/v1/n\(AccessLog.maxLines + 49)")

        // Old lines alone are dropped by age.
        clock.now = Date(timeIntervalSince1970: 2_000_000_000 + 31 * 86_400)
        log.trim()
        XCTAssertTrue(log.latest().isEmpty)
    }

    func testTurningTheLogOffDeletesIt() {
        let log = tempLog()
        log.record(tokenId: nil, client: nil, method: "GET", path: "/v1/status", status: 200, bytes: 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: log.fileURL.path))
        log.setEnabled(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.fileURL.path))
        log.record(tokenId: nil, client: nil, method: "GET", path: "/v1/status", status: 200, bytes: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.fileURL.path))
    }

    // MARK: - Helpers

    private func startServer(_ registry: APITokenRegistry, log: AccessLog?) async throws -> (LocalHTTPServer, UInt16) {
        for _ in 0..<20 {
            let port = UInt16.random(in: 49152...64000)
            let server = LocalHTTPServer(port: port, tokens: registry, accessLog: log) { _ in .json(200, ["ok": true]) }
            let ready = ServerState()
            try server.start { state in ready.set(state) }
            for _ in 0..<100 where ready.state == nil || ready.state == .starting {
                try await Task.sleep(for: .milliseconds(20))
            }
            if ready.state == .ready { return (server, port) }
            server.stop()
        }
        throw XCTSkip("No free port for the local API server.")
    }

    private func send(_ request: String, port: UInt16) async throws -> String {
        let connection = NWConnection(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.start(queue: DispatchQueue(label: "APITokensTests.client"))
        defer { connection.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(request.utf8), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
        var received = Data()
        while true {
            let (data, done) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool), Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let error, data == nil { continuation.resume(throwing: error) } else { continuation.resume(returning: (data, isComplete)) }
                }
            }
            if let data { received.append(data) }
            if done || data == nil { break }
        }
        return String(decoding: received, as: UTF8.self)
    }
}

private final class ServerState: @unchecked Sendable {
    private let lock = NSLock()
    private var value: LocalHTTPServer.State?

    var state: LocalHTTPServer.State? {
        lock.withLock { value }
    }

    func set(_ state: LocalHTTPServer.State) {
        lock.withLock { value = state }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ date: Date) { value = date }

    var now: Date {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
