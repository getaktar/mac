import XCTest

/// Download limits and one-time links (docs/aktar-edge.md, E2): limited
/// keys against the vectors, registering, cleaning up after a failed
/// registration, closing, the local list and the local API's checks.
final class EdgeLinksTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "edge-vectors", withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static let edge = EdgeSettings(url: "https://files.example.com", mode: .route, accountId: "acc", worker: "aktar-edge-aktar", databaseId: "db")
    private static let edgeKey = "edge_test-vector-key-0000000000000000000000000000"

    private func maker() -> EdgeLinkMaker {
        EdgeLinkMaker(edge: Self.edge, edgeKey: Self.edgeKey, session: RESTStub.session())
    }

    /// Records the storage calls a step makes.
    private final class Storage: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []
        var log: [String] { lock.withLock { calls } }
        func note(_ call: String) { lock.withLock { calls.append(call) } }
    }

    // MARK: - Keys

    func testLimitedKeysMatchVectors() throws {
        let keys = try XCTUnwrap(try vectors()["limitedKeys"] as? [[String: String]])
        XCTAssertFalse(keys.isEmpty)
        for entry in keys {
            let random = try XCTUnwrap(entry["random"])
            XCTAssertEqual(random.count, EdgeLimits.randomLength)
            XCTAssertEqual(EdgeLimits.key(random: random, filename: try XCTUnwrap(entry["name"])), entry["key"])
        }
    }

    func testNewLimitedKeys() {
        let key = EdgeLimits.newKey(filename: "a/b report.pdf")
        XCTAssertTrue(key.hasPrefix("aktar-limited/"))
        XCTAssertTrue(EdgeLimits.isLimited(key))
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts[1].count, 22)
        XCTAssertTrue(parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
        // The name as uploaded, its slashes made hyphens.
        XCTAssertEqual(parts[2], "a-b report.pdf")
        XCTAssertNotEqual(key, EdgeLimits.newKey(filename: "a/b report.pdf"))
        XCTAssertFalse(EdgeLimits.isLimited("2026/12/x.png"))

        // Bytes past 247 are skipped so each character is as likely.
        var calls = 0
        let random = EdgeLimits.randomPart { count in
            calls += 1
            return Data(repeating: calls == 1 ? 255 : 61, count: count)
        }
        XCTAssertEqual(random, String(repeating: "z", count: 22))
        XCTAssertEqual(calls, 2)
    }

    func testLimitedLinks() {
        XCTAssertEqual(EdgeLimits.link(base: "https://files.example.com/", key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/report.pdf"),
                       "https://files.example.com/aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/report.pdf")
        XCTAssertEqual(EdgeLimits.link(base: "https://e.x.workers.dev", key: "aktar-limited/b7Hc2Jk9LmN4pQ6rS8tU0v/Ekran Görüntüsü 1.png"),
                       "https://e.x.workers.dev/aktar-limited/b7Hc2Jk9LmN4pQ6rS8tU0v/Ekran%20G%C3%B6r%C3%BCnt%C3%BCs%C3%BC%201.png")
    }

    func testDownloadsChoice() {
        XCTAssertEqual(EdgeLimits.downloads(from: "1"), 1)
        XCTAssertEqual(EdgeLimits.downloads(from: " 100 "), 100)
        XCTAssertNil(EdgeLimits.downloads(from: "0"))
        XCTAssertNil(EdgeLimits.downloads(from: "101"))
        XCTAssertNil(EdgeLimits.downloads(from: "2.5"))
        XCTAssertNil(EdgeLimits.downloads(from: nil))
    }

    // MARK: - Registering

    func testRegisteringPutsTheLimit() async throws {
        RESTStub.shared.reset { request in
            .json(["key": request.json?["key"] ?? "", "max": 3, "used": 0, "remaining": 3, "deleteFile": true, "createdAt": 1_800_000_000, "doneAt": NSNull()])
        }
        let storage = Storage()
        let key = "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/report.pdf"
        let link = try await maker().register(uploadedKey: key, max: 3) { storage.note("delete \($0)") }
        XCTAssertEqual(link, "https://files.example.com/aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/report.pdf")
        XCTAssertEqual(storage.log, [])
        let request = try XCTUnwrap(RESTStub.shared.requests.first)
        XCTAssertEqual(request.method, "PUT")
        XCTAssertEqual(request.url.absoluteString, "https://files.example.com/_aktar/v1/admin/limits")
        XCTAssertEqual(request.header("Authorization"), "Bearer \(Self.edgeKey)")
        XCTAssertEqual(request.json?["key"] as? String, key)
        XCTAssertEqual(request.json?["max"] as? Int, 3)
        XCTAssertEqual(request.json?["deleteFile"] as? Bool, true)
    }

    func testFailedRegistrationDeletesTheUpload() async throws {
        let storage = Storage()
        let key = "aktar-limited/b7Hc2Jk9LmN4pQ6rS8tU0v/a.png"
        for answer in [RESTStub.Answer.json(["error": "max must be 1 to 100"], status: 400), .status(500), .status(401)] {
            RESTStub.shared.reset { _ in answer }
            do {
                _ = try await maker().register(uploadedKey: key, max: 1) { storage.note("delete \($0)") }
                XCTFail("A link without a limit was handed out")
            } catch {
                XCTAssertNotNil(error as? EdgeError)
            }
        }
        XCTAssertEqual(storage.log, Array(repeating: "delete \(key)", count: 3))

        // Edge that can't be reached: the same.
        let unreachable = EdgeLinkMaker(edge: Self.edge, edgeKey: Self.edgeKey, session: RESTStub.session())
        RESTStub.shared.reset { _ in .status(503) }
        await edgeAssertThrows(try await unreachable.register(uploadedKey: key, max: 1) { storage.note("delete \($0)") })
        XCTAssertEqual(storage.log.count, 4)
    }

    func testLimitedLinkCopiesThenRegisters() async throws {
        RESTStub.shared.reset { request in .json(["key": request.json?["key"] ?? "", "max": 2, "used": 0]) }
        let storage = Storage()
        let recordID = UUID(), destinationID = UUID()
        let entry = try await maker().limitedCopy(
            of: "2026/12/x7Kp2.png", filename: "Screen Shot.png", max: 2, recordID: recordID, destinationID: destinationID,
            copy: { storage.note("copy \($0) \($1)") }, delete: { storage.note("delete \($0)") }
        )
        XCTAssertEqual(entry.kind, .limit)
        XCTAssertEqual(entry.max, 2)
        XCTAssertEqual(entry.recordId, recordID)
        XCTAssertEqual(entry.destinationId, destinationID)
        XCTAssertTrue(entry.key.hasPrefix("aktar-limited/") && entry.key.hasSuffix("/Screen Shot.png"))
        XCTAssertEqual(entry.url, EdgeLimits.link(base: Self.edge.url, key: entry.key))
        XCTAssertEqual(storage.log, ["copy 2026/12/x7Kp2.png \(entry.key)"])
        XCTAssertEqual(RESTStub.shared.requests.first?.json?["key"] as? String, entry.key)

        // Registering fails: the copy goes, the original stays.
        RESTStub.shared.reset { _ in .json(["error": "nope"], status: 400) }
        let failed = Storage()
        await edgeAssertThrows(try await maker().limitedCopy(
            of: "2026/12/x7Kp2.png", filename: "x.png", max: 1, recordID: recordID, destinationID: destinationID,
            copy: { failed.note("copy \($0) \($1)") }, delete: { failed.note("delete \($0)") }
        ))
        XCTAssertEqual(failed.log.count, 2)
        let copied = try XCTUnwrap(failed.log.first?.split(separator: " ").last.map(String.init))
        XCTAssertTrue(EdgeLimits.isLimited(copied))
        XCTAssertEqual(failed.log.last, "delete \(copied)")
    }

    func testClosing() async throws {
        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let storage = Storage()
        let limit = EdgeLinkEntry(recordId: UUID(), kind: .limit, key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a b.pdf", url: "https://files.example.com/aktar-limited/x", max: 1)
        try await maker().close(limit, deleteFile: true) { storage.note("delete \($0)") }
        let deleted = try XCTUnwrap(RESTStub.shared.requests.first)
        XCTAssertEqual(deleted.method, "DELETE")
        XCTAssertEqual(deleted.path, "/_aktar/v1/admin/limits")
        XCTAssertEqual(deleted.query["key"], limit.key)
        XCTAssertEqual(storage.log, ["delete \(limit.key)"])
        // Then the Worker forgets the copy.
        XCTAssertEqual(RESTStub.shared.requests.count, 2)
        let forgot = try XCTUnwrap(RESTStub.shared.requests.last)
        XCTAssertEqual(forgot.method, "POST")
        XCTAssertEqual(forgot.path, "/_aktar/v1/admin/forget")
        XCTAssertEqual(forgot.json?["keys"] as? [String], [limit.key])

        // A Worker without forget (404) or a failing one: Close still works.
        for answer in [RESTStub.Answer.json(["error": "Not found"], status: 404), .status(500)] {
            RESTStub.shared.reset { request in request.path.hasSuffix("/forget") ? answer : .json(["ok": true]) }
            try await maker().close(limit, deleteFile: true) { storage.note("delete \($0)") }
            XCTAssertEqual(RESTStub.shared.requests.last?.path, "/_aktar/v1/admin/forget")
        }
        XCTAssertEqual(storage.log.count, 3)

        // Never a file outside aktar-limited/.
        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let normal = EdgeLinkEntry(recordId: UUID(), kind: .limit, key: "2026/12/a.png", url: "u", max: 1)
        try await maker().close(normal, deleteFile: true) { storage.note("delete \($0)") }
        XCTAssertEqual(storage.log.count, 3)
        // A file that stays isn't forgotten.
        XCTAssertEqual(RESTStub.shared.requests.map(\.path), ["/_aktar/v1/admin/limits"])

        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let signed = EdgeLinkEntry(recordId: UUID(), kind: .signed, key: "2026/12/a.png", token: "eyJ.sig", url: "https://files.example.com/_aktar/s/eyJ.sig/a.png", expires: 1_900_000_000)
        try await maker().close(signed, deleteFile: true) { storage.note("delete \($0)") }
        let revoked = try XCTUnwrap(RESTStub.shared.requests.first)
        XCTAssertEqual(revoked.method, "POST")
        XCTAssertEqual(revoked.path, "/_aktar/v1/admin/links/revoke")
        XCTAssertEqual(revoked.json?["token"] as? String, "eyJ.sig")
        XCTAssertEqual(storage.log.count, 3)
    }

    // MARK: - Forgetting a deleted record

    private func cleanup(_ key: String, page: String? = nil, copies: [EdgeLinkEntry], forgetOwn: Bool) -> EdgeCleanup {
        EdgeCleanup(destinationId: UUID(), recordId: UUID(), objectKey: key, sharePageKey: page, copies: copies, forgetOwn: forgetOwn)
    }

    /// Deleting a record: its Limited Link copies are closed and deleted,
    /// then one `POST forget` with its key, its page's and the copies'.
    func testDeletingARecordForgetsItsKeys() async throws {
        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let storage = Storage()
        let recordID = UUID()
        let recordKey = "2026/12/a b.png"
        let copy = EdgeLinkEntry(recordId: recordID, kind: .limit, key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a b.png", url: "https://files.example.com/aktar-limited/c", max: 2)
        let signed = EdgeLinkEntry(recordId: recordID, kind: .signed, key: recordKey, token: "eyJ.sig", url: "https://files.example.com/_aktar/s/eyJ.sig/a.png", expires: 1_900_000_000)
        let done = await maker().run(cleanup(recordKey, page: "2026/12/a b.html", copies: [copy, signed], forgetOwn: true)) { storage.note("delete \($0)") }
        XCTAssertTrue(done)

        let requests = RESTStub.shared.requests
        XCTAssertEqual(requests.map(\.method), ["DELETE", "POST"])
        XCTAssertEqual(requests[0].path, "/_aktar/v1/admin/limits")
        XCTAssertEqual(requests[0].query["key"], copy.key)
        XCTAssertEqual(requests[1].path, "/_aktar/v1/admin/forget")
        XCTAssertEqual(requests[1].header("Authorization"), "Bearer \(Self.edgeKey)")
        XCTAssertEqual(requests[1].json?["keys"] as? [String], [recordKey, "2026/12/a b.html", copy.key])
        XCTAssertEqual(storage.log, ["delete \(copy.key)"])

        // A limited upload: its own limit closed, its key forgotten once, nothing else deleted.
        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let ownKey = "aktar-limited/Abcdefghijklmnopqrstuv/x.pdf"
        let own = EdgeLinkEntry(recordId: recordID, kind: .limit, key: ownKey, url: "https://files.example.com/x", max: 1)
        _ = await maker().run(cleanup(ownKey, copies: [own], forgetOwn: true)) { storage.note("delete \($0)") }
        XCTAssertEqual(RESTStub.shared.requests.map(\.path), ["/_aktar/v1/admin/limits", "/_aktar/v1/admin/forget"])
        XCTAssertEqual(RESTStub.shared.requests.first?.query["key"], ownKey)
        XCTAssertEqual(RESTStub.shared.requests.last?.json?["keys"] as? [String], [ownKey])
        XCTAssertEqual(storage.log.count, 1)
    }

    /// Moving a record to the Trash: only its Limited Link copies are
    /// closed (`DELETE limits`, deleted, `forget` for the copy's key); its
    /// own key, own limit, page and long links stay.
    func testTrashingARecordClosesItsLimitedCopies() async throws {
        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let storage = Storage()
        let recordID = UUID()
        let recordKey = "2026/12/a.png"
        let copies = [
            EdgeLinkEntry(recordId: recordID, kind: .limit, key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a.png", url: "https://files.example.com/c1", max: 2),
            EdgeLinkEntry(recordId: recordID, kind: .limit, key: "aktar-limited/Abcdefghijklmnopqrstuv/a.png", url: "https://files.example.com/c2", max: 1),
        ]
        let signed = EdgeLinkEntry(recordId: recordID, kind: .signed, key: recordKey, token: "eyJ.sig", url: "https://files.example.com/_aktar/s/eyJ.sig/a.png", expires: 1_900_000_000)
        let done = await maker().run(cleanup(recordKey, page: "2026/12/a.html", copies: copies + [signed], forgetOwn: false)) { storage.note("delete \($0)") }
        XCTAssertTrue(done)

        let requests = RESTStub.shared.requests
        XCTAssertEqual(requests.map(\.method), ["DELETE", "DELETE", "POST"])
        XCTAssertEqual(requests[0].path, "/_aktar/v1/admin/limits")
        XCTAssertEqual(requests[0].query["key"], copies[0].key)
        XCTAssertEqual(requests[1].query["key"], copies[1].key)
        XCTAssertEqual(requests[2].path, "/_aktar/v1/admin/forget")
        XCTAssertEqual(requests[2].json?["keys"] as? [String], copies.map(\.key))
        XCTAssertEqual(storage.log, copies.map { "delete \($0.key)" })

        // No copies (only a long link, or a limited upload's own key, which keeps its limit): nothing is sent.
        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let ownKey = "aktar-limited/Abcdefghijklmnopqrstuv/x.pdf"
        let none = [cleanup(recordKey, copies: [signed], forgetOwn: false),
                    cleanup(ownKey, copies: [EdgeLinkEntry(recordId: recordID, kind: .limit, key: ownKey, url: "u", max: 1)], forgetOwn: false)]
        for item in none {
            XCTAssertTrue(item.isEmpty)
            _ = await maker().run(item) { storage.note("delete \($0)") }
        }
        XCTAssertTrue(RESTStub.shared.requests.isEmpty)
        XCTAssertEqual(storage.log.count, 2)

        // A failing Worker or bucket throws nothing, every copy is still tried, and the clean-up is kept.
        RESTStub.shared.reset { _ in .json(["error": "boom"], status: 500) }
        let failing = Storage()
        let kept = await maker().run(cleanup(recordKey, copies: copies, forgetOwn: false)) { key in
            failing.note("delete \(key)")
            throw StorageError.unknown("gone")
        }
        XCTAssertFalse(kept)
        XCTAssertEqual(failing.log, copies.map { "delete \($0.key)" })
        XCTAssertEqual(RESTStub.shared.requests.last?.path, "/_aktar/v1/admin/forget")
    }

    /// A 4xx from the Worker (a 404 from one made before forget, a refused
    /// key) is final: the clean-up is done. No Aktar answer or a 5xx keeps
    /// it for the next launch, and the copies still go either way.
    func testCleanupRetriesOnlyWhatARetryCanChange() async throws {
        let copy = EdgeLinkEntry(recordId: UUID(), kind: .limit, key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a.png", url: "u", max: 1)
        let answers: [(RESTStub.Answer, Bool)] = [
            (.json(["error": "No such admin endpoint."], status: 404), true),
            (.status(401), true),
            (.status(404), false),
            (.json(["error": "boom"], status: 500), false),
        ]
        for (answer, final) in answers {
            RESTStub.shared.reset { _ in answer }
            let storage = Storage()
            let done = await maker().run(cleanup("a.png", copies: [copy], forgetOwn: true)) { storage.note("delete \($0)") }
            XCTAssertEqual(done, final)
            XCTAssertEqual(storage.log, ["delete \(copy.key)"])
            XCTAssertEqual(RESTStub.shared.requests.last?.path, "/_aktar/v1/admin/forget")
        }
        // The client itself reports the 404.
        RESTStub.shared.reset { _ in .json(["error": "Not found"], status: 404) }
        do {
            try await maker().client.forget(keys: ["a.png"])
            XCTFail("a 404 should throw")
        } catch {}
        XCTAssertTrue(EdgeCleanup.isRetryable(workerError: EdgeError.unreachable("offline")))
        XCTAssertTrue(EdgeCleanup.isRetryable(workerError: EdgeError.failed(status: 503, message: "x")))
        XCTAssertFalse(EdgeCleanup.isRetryable(workerError: EdgeError.refusedKey))
        XCTAssertFalse(EdgeCleanup.isRetryable(workerError: EdgeError.answered("x")))
    }

    /// The saved list: written before the run, removed when done, kept
    /// with one more try when not, dropped at 20 tries or 7 days, resumed
    /// once (not while this session runs it), read leniently.
    @MainActor
    func testCleanupStore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("edge-cleanups.json")
        let copy = EdgeLinkEntry(recordId: UUID(), kind: .limit, key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a.png", url: "u", max: 1)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let a = EdgeCleanup(destinationId: UUID(), recordId: UUID(), objectKey: "a.png", sharePageKey: "", copies: [copy], forgetOwn: true, now: now, id: "a")
        let b = EdgeCleanup(destinationId: UUID(), recordId: UUID(), objectKey: "b.png", sharePageKey: "b.html", copies: [], forgetOwn: true, now: now, id: "b")
        XCTAssertNil(a.sharePageKey)

        let store = EdgeCleanupStore(fileURL: file)
        store.add(a)
        store.add(b)
        XCTAssertTrue(store.takeWaiting().isEmpty, "this session's runs aren't resumed")
        let saved = EdgeCleanupStore(fileURL: file).cleanups
        XCTAssertEqual(saved.map(\.id), ["a", "b"], "saved before the run")
        XCTAssertEqual(saved.map(\.forgetKeys), [a.forgetKeys, b.forgetKeys])
        XCTAssertEqual(saved.map(\.createdAt), [a.createdAt, b.createdAt])
        XCTAssertEqual(saved.first?.copies.map(\.key), [copy.key])

        store.finish("a", done: false, now: now)
        store.finish("b", done: true, now: now)
        XCTAssertEqual(store.cleanups.map(\.id), ["a"])
        XCTAssertEqual(store.cleanups.first?.tries, 1)

        // The next launch: each saved one once.
        let next = EdgeCleanupStore(fileURL: file)
        XCTAssertEqual(next.takeWaiting().map(\.id), ["a"])
        XCTAssertTrue(next.takeWaiting().isEmpty)
        for _ in 1..<(EdgeCleanup.maxTries - 1) { next.finish("a", done: false, now: now); _ = next.takeWaiting() }
        XCTAssertEqual(next.cleanups.first?.tries, EdgeCleanup.maxTries - 1)
        next.finish("a", done: false, now: now)
        XCTAssertTrue(next.cleanups.isEmpty, "dropped at 20 tries")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "an empty list leaves no file")

        var old = a
        XCTAssertFalse(old.isOverCap(now: now.addingTimeInterval(6 * 86_400)))
        old.tries = 0
        XCTAssertTrue(old.isOverCap(now: now.addingTimeInterval(7 * 86_400)), "dropped after 7 days")

        // An older list without createdAt or tries; an unreadable entry is left out.
        let json = """
        [{"id":"x","destinationId":"\(UUID().uuidString)","recordId":"\(UUID().uuidString)","objectKey":"x.png","sharePageKey":null,"copies":[],"forgetOwn":true},
         {"id":"broken"}]
        """
        let read = EdgeCleanupStore.decode(Data(json.utf8))
        XCTAssertEqual(read.map(\.id), ["x"])
        XCTAssertEqual(read.first?.tries, 0)
        XCTAssertFalse(read.first?.isOverCap() ?? true)
        XCTAssertEqual(read.first?.forgetKeys, ["x.png"])
    }

    /// At most 100 keys a request, empty and repeated keys left out.
    func testForgetSendsAtMost100Keys() async throws {
        RESTStub.shared.reset { _ in .json(["ok": true]) }
        let keys = (0..<150).map { "k\($0)" } + ["", "k0"]
        try await maker().client.forget(keys: keys)
        let sent = RESTStub.shared.requests.map { $0.json?["keys"] as? [String] ?? [] }
        XCTAssertEqual(sent.map(\.count), [100, 50])
        XCTAssertEqual(sent.flatMap { $0 }, (0..<150).map { "k\($0)" })

        RESTStub.shared.reset { _ in .json(["ok": true]) }
        try await maker().client.forget(keys: [""])
        XCTAssertTrue(RESTStub.shared.requests.isEmpty)
    }

    func testForgetKeys() {
        let id = UUID()
        let entries = [
            EdgeLinkEntry(recordId: id, kind: .limit, key: "aktar-limited/a/x.png", url: "u1", max: 1),
            EdgeLinkEntry(recordId: id, kind: .signed, key: "x.png", token: "t", url: "u2", expires: 1),
            EdgeLinkEntry(recordId: id, kind: .limit, key: "x.png", url: "u3", max: 1),
        ]
        XCTAssertEqual(EdgeForget.keys(recordKey: "x.png", pageKey: "x.html", copies: entries), ["x.png", "x.html", "aktar-limited/a/x.png"])
        XCTAssertEqual(EdgeForget.keys(recordKey: "x.png", pageKey: nil, copies: []), ["x.png"])
        XCTAssertEqual(EdgeForget.keys(recordKey: "x.png", pageKey: "", copies: []), ["x.png"])
    }

    // MARK: - The record's own link row

    /// "Used up" on a limited upload's link row once GET limits says so;
    /// the usual row while that isn't known or for other records.
    func testUsedUpLinkRow() {
        XCTAssertTrue(EdgeLimit.isUsedUp(nil))
        XCTAssertTrue(EdgeLimit.isUsedUp(EdgeLimit(key: "k", max: 1, used: 1)))
        XCTAssertTrue(EdgeLimit.isUsedUp(EdgeLimit(key: "k", max: 3, used: 1, doneAt: 5)))
        XCTAssertFalse(EdgeLimit.isUsedUp(EdgeLimit(key: "k", max: 3, used: 1)))

        XCTAssertTrue(EdgeOwnLimitRow.showsUsedUp(edgeLimit: 1, usedUp: true))
        XCTAssertFalse(EdgeOwnLimitRow.showsUsedUp(edgeLimit: 1, usedUp: false))
        XCTAssertFalse(EdgeOwnLimitRow.showsUsedUp(edgeLimit: 1, usedUp: nil))
        XCTAssertFalse(EdgeOwnLimitRow.showsUsedUp(edgeLimit: nil, usedUp: true))
    }

    /// The details, the zoomed preview, the context menu and Command-C read
    /// the same answer: a limited record known to be used up offers its
    /// link nowhere; not known, or not limited, keeps today's actions.
    @MainActor
    func testUsedUpStateIsShared() {
        let state = EdgeOwnLimitState()
        let limited = UploadRecord(localFilename: "a.png", objectKey: "aktar-limited/k/a.png", publicURLString: "https://e.example.com/aktar-limited/k/a.png",
                                   destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        limited.edgeLimit = 1
        let plain = UploadRecord(localFilename: "b.png", objectKey: "b.png", publicURLString: "https://e.example.com/b.png",
                                 destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        XCTAssertFalse(state.isUsedUp(limited), "not known yet")
        state.set(false, for: limited)
        XCTAssertFalse(state.isUsedUp(limited))
        state.set(true, for: limited)
        XCTAssertTrue(state.isUsedUp(limited))
        state.set(true, for: plain)
        XCTAssertFalse(state.isUsedUp(plain), "only a record uploaded with a Download Limit")
    }

    /// A used-up link never comes back: the keys seen used up are kept
    /// across launches, and a key leaves the list when its record is
    /// deleted for good. A list that isn't an array of strings reads empty.
    @MainActor
    func testUsedUpKeysAreKeptAcrossLaunches() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("edge-used-up.json")
        let limited = UploadRecord(localFilename: "a.png", objectKey: "aktar-limited/k/a.png", publicURLString: "https://e.example.com/aktar-limited/k/a.png",
                                   destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        limited.edgeLimit = 1
        let other = UploadRecord(localFilename: "b.png", objectKey: "aktar-limited/j/b.png", publicURLString: "https://e.example.com/aktar-limited/j/b.png",
                                 destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        other.edgeLimit = 2

        let first = EdgeOwnLimitState(fileURL: file)
        first.set(true, for: limited)
        first.set(false, for: other)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String], ["aktar-limited/k/a.png"])

        let relaunched = EdgeOwnLimitState(fileURL: file)
        XCTAssertTrue(relaunched.isUsedUp(limited), "known after a relaunch without asking again")
        XCTAssertFalse(relaunched.isUsedUp(other))
        XCTAssertEqual(relaunched.copyable([limited, other]).map(\.id), [other.id])

        relaunched.forget(key: limited.objectKey)
        XCTAssertFalse(relaunched.isUsedUp(limited))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "nothing left: no file")
        XCTAssertFalse(EdgeOwnLimitState(fileURL: file).isUsedUp(limited))

        try Data(#"{"a":1}"#.utf8).write(to: file)
        XCTAssertTrue(EdgeOwnLimitState(fileURL: file).usedUpKeys.isEmpty)
        try Data(#"["aktar-limited/k/a.png", 3, ""]"#.utf8).write(to: file)
        XCTAssertEqual(EdgeOwnLimitState(fileURL: file).usedUpKeys, ["aktar-limited/k/a.png"])
    }

    /// The "Edge links" row of a record's own limited link says Used up
    /// without Copy once it's known used up (also after a relaunch, with
    /// the Worker out of reach); other rows keep asking the Worker.
    @MainActor
    func testEdgeLinksRowOfUsedUpOwnLink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("edge-used-up.json")
        let limited = UploadRecord(localFilename: "a.png", objectKey: "aktar-limited/k/a.png", publicURLString: "https://e.example.com/aktar-limited/k/a.png",
                                   destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        limited.edgeLimit = 1
        let own = EdgeLinkEntry(recordId: limited.id, kind: .limit, key: limited.objectKey, url: limited.publicURLString, max: 1)
        let copy = EdgeLinkEntry(recordId: limited.id, kind: .limit, key: "aktar-limited/j/a.png", url: "https://e.example.com/aktar-limited/j/a.png", max: 3)
        let signed = EdgeLinkEntry(recordId: limited.id, kind: .signed, key: limited.objectKey, url: "https://e.example.com/s", expires: Int.max)

        XCTAssertFalse(EdgeOwnLimitState(fileURL: file).isUsedUp(own, of: limited), "not known yet")
        EdgeOwnLimitState(fileURL: file).set(true, for: limited)

        let relaunched = EdgeOwnLimitState(fileURL: file)
        XCTAssertTrue(relaunched.isUsedUp(own, of: limited))
        XCTAssertFalse(own.offersCopy(limitOpen: relaunched.isUsedUp(own, of: limited) ? false : nil), "no Copy while the Worker can't be reached")
        XCTAssertFalse(relaunched.isUsedUp(copy, of: limited), "another limited link asks the Worker")
        XCTAssertFalse(relaunched.isUsedUp(signed, of: limited))
    }

    /// Bulk Copy URLs / Markdown skip a used-up own link; with every one
    /// used up there's nothing to copy (and the Library says so).
    @MainActor
    func testBulkCopySkipsUsedUp() {
        let state = EdgeOwnLimitState()
        let limited = UploadRecord(localFilename: "a.png", objectKey: "aktar-limited/k/a.png", publicURLString: "https://e.example.com/aktar-limited/k/a.png",
                                   destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        limited.edgeLimit = 1
        let plain = UploadRecord(localFilename: "b.png", objectKey: "b.png", publicURLString: "https://e.example.com/b.png",
                                 destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        XCTAssertEqual(state.copyable([limited, plain]).map(\.id), [limited.id, plain.id], "not known yet: copied")
        state.set(true, for: limited)
        XCTAssertEqual(state.copyable([limited, plain]).map(\.id), [plain.id])
        XCTAssertTrue(state.copyable([limited]).isEmpty)
    }

    func testLimitStatus() async throws {
        RESTStub.shared.reset { _ in .json(["key": "aktar-limited/k/a", "max": 3, "used": 1, "remaining": 2, "deleteFile": true, "createdAt": 1, "doneAt": NSNull()]) }
        let limit = try await maker().client.limit(key: "aktar-limited/k/a b")
        XCTAssertEqual(limit, EdgeLimit(key: "aktar-limited/k/a", max: 3, used: 1, remaining: 2, deleteFile: true, createdAt: 1, doneAt: nil))
        XCTAssertEqual(RESTStub.shared.requests.first?.query["key"], "aktar-limited/k/a b")

        RESTStub.shared.reset { _ in .json(["error": "No limit for this key."], status: 404) }
        let missing = try await maker().client.limit(key: "aktar-limited/k/a")
        XCTAssertNil(missing)
    }

    // MARK: - The local list

    @MainActor
    func testStoreRoundTripsAndSkipsWhatItCantRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("edge-links-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("edge-links.json")
        let recordID = UUID()
        let store = EdgeLinkStore(fileURL: file)
        store.add(EdgeLinkEntry(recordId: recordID, kind: .limit, key: "aktar-limited/a/x.png", url: "https://f.example.com/aktar-limited/a/x.png", max: 1,
                                createdAt: Date(timeIntervalSince1970: 1_800_000_000)))
        store.add(EdgeLinkEntry(recordId: recordID, kind: .signed, key: "x.png", token: "p.s", url: "https://f.example.com/_aktar/s/p.s/x.png", expires: 1_900_000_000,
                                createdAt: Date(timeIntervalSince1970: 1_800_000_100)))
        XCTAssertEqual(store.links(for: recordID).map(\.kind), [.signed, .limit])
        XCTAssertEqual(store.recordID(forKey: "aktar-limited/a/x.png"), recordID)

        let again = EdgeLinkStore(fileURL: file)
        XCTAssertEqual(again.entries, store.entries)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        XCTAssertEqual(json.first?["recordId"] as? String, recordID.uuidString)
        XCTAssertEqual(json.first?["kind"] as? String, "limit")
        XCTAssertEqual(json.last?["token"] as? String, "p.s")

        // An entry of a kind this version doesn't know is skipped.
        var raw = json
        raw.append(["recordId": UUID().uuidString, "kind": "somethingNew", "key": "k", "url": "u", "createdAt": "2026-12-13T10:00:00Z"])
        raw.append(["broken": true])
        try JSONSerialization.data(withJSONObject: raw).write(to: file)
        XCTAssertEqual(EdgeLinkStore(fileURL: file).entries.count, 2)

        again.remove(again.entries[0])
        XCTAssertEqual(EdgeLinkStore(fileURL: file).entries.count, 1)
        again.removeAll(recordID: recordID)
        XCTAssertTrue(EdgeLinkStore(fileURL: file).entries.isEmpty)
    }

    // MARK: - Local API

    func testUploadLimitQuery() {
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["filename": "a.png"], hasEdge: false, encrypts: false), .none)
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "3"], hasEdge: true, encrypts: false), .limit(3))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "3", "expires": "0"], hasEdge: true, encrypts: false), .limit(3))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "3"], hasEdge: false, encrypts: false), .problem("This destination has no Aktar Edge."))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "0"], hasEdge: true, encrypts: false), .problem(EdgeLocalAPI.badDownloads))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "abc"], hasEdge: true, encrypts: false), .problem(EdgeLocalAPI.badDownloads))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "1"], hasEdge: true, encrypts: true), .problem(EdgeLocalAPI.encrypted))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "1", "expires": "7"], hasEdge: true, encrypts: false), .problem(EdgeLocalAPI.combined))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "1", "prefix": "a/"], hasEdge: true, encrypts: false), .problem(EdgeLocalAPI.combined))
        XCTAssertEqual(EdgeLocalAPI.uploadLimit(query: ["downloads": "1", "short": "1"], hasEdge: true, encrypts: false), .problem(EdgeLocalAPI.combined))
    }

    /// `POST /v1/destinations/{id}/links` refuses a limited key, for a
    /// presigned link and a long one alike.
    func testLinksRefuseLimitedKeys() {
        XCTAssertEqual(EdgeLocalAPI.linkProblem(key: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a.png"), EdgeLocalAPI.limitedKey)
        XCTAssertNil(EdgeLocalAPI.linkProblem(key: "2026/12/a.png"))
        XCTAssertNil(EdgeLocalAPI.linkProblem(key: "shots/aktar-limited/a.png"))
    }

    /// A limited upload never gets a share page: `ensureSharePage` and
    /// `POST /v1/uploads/{id}/share-page` refuse it (400).
    func testLimitedUploadsGetNoSharePage() {
        let message = "A file with a download limit never gets a share page."
        XCTAssertEqual(EdgeLocalAPI.sharePageProblem(objectKey: "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/a.png", edgeLimit: nil), message)
        XCTAssertEqual(EdgeLocalAPI.sharePageProblem(objectKey: "2026/12/a.png", edgeLimit: 3), message)
        XCTAssertNil(EdgeLocalAPI.sharePageProblem(objectKey: "2026/12/a.png", edgeLimit: nil))
    }

    /// A limited upload never gets a temporary link; its error is the
    /// "Download limit" string. Previews read it through `signedURL`.
    func testLimitedRecordsHaveNoTemporaryLink() {
        XCTAssertEqual(EdgeLimits.noTemporaryLink.errorDescription, "Download limit")
    }

    func testLimitedLinkBody() {
        XCTAssertEqual(EdgeLocalAPI.limitedLinkDownloads(body: Data()), 1)
        XCTAssertEqual(EdgeLocalAPI.limitedLinkDownloads(body: Data(#"{}"#.utf8)), 1)
        XCTAssertEqual(EdgeLocalAPI.limitedLinkDownloads(body: Data(#"{"downloads":7}"#.utf8)), 7)
        XCTAssertNil(EdgeLocalAPI.limitedLinkDownloads(body: Data(#"{"downloads":0}"#.utf8)))
        XCTAssertNil(EdgeLocalAPI.limitedLinkDownloads(body: Data(#"{"downloads":101}"#.utf8)))
        XCTAssertNil(EdgeLocalAPI.limitedLinkDownloads(body: Data(#"{"downloads":2.5}"#.utf8)))
        XCTAssertNil(EdgeLocalAPI.limitedLinkDownloads(body: Data(#"{"downloads":true}"#.utf8)))
        XCTAssertNil(EdgeLocalAPI.limitedLinkDownloads(body: Data(#"{"downloads":"3"}"#.utf8)))
        XCTAssertNil(EdgeLocalAPI.limitedLinkDownloads(body: Data("nope".utf8)))
    }

    /// Copy is hidden for used-up or closed limited links and expired
    /// private links; shown while a limit's state is still loading.
    func testCopyOfferedOnlyWhileTheLinkWorks() {
        let limit = EdgeLinkEntry(recordId: UUID(), kind: .limit, key: "l/k", url: "https://files.example.com/l/k", max: 1)
        XCTAssertTrue(limit.offersCopy(limitOpen: true))
        XCTAssertFalse(limit.offersCopy(limitOpen: false))
        XCTAssertTrue(limit.offersCopy(limitOpen: nil))
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let signed = EdgeLinkEntry(recordId: UUID(), kind: .signed, key: "a.png", token: "t", url: "https://files.example.com/_aktar/s/t", expires: 2_000_000_100)
        XCTAssertTrue(signed.offersCopy(limitOpen: nil, now: now))
        XCTAssertFalse(signed.offersCopy(limitOpen: nil, now: now.addingTimeInterval(200)))
    }

    /// The app's own reads (previews, the viewer, the transcript player)
    /// of a destination with Edge go to the bucket, never the Edge link.
    func testOwnReadsOfAnEdgeDestinationReadTheBucket() {
        func r2(edge: EdgeSettings?) -> DestinationConfig {
            DestinationConfig(name: "R2", preset: .cloudflareR2, accountID: "acc", endpoint: "https://acc.r2.cloudflarestorage.com", region: "auto",
                              bucket: "aktar", publicBaseURL: "https://files.example.com", objectPathTemplate: "{short}.{ext}",
                              forcePathStyle: false, isDefault: true, edge: edge)
        }
        let link = URL(string: "https://files.example.com/a.png")!
        XCTAssertTrue(EdgeOwnReads.readsBucket(r2(edge: Self.edge)))
        XCTAssertEqual(EdgeOwnReads.source(loadableURL: link, destination: r2(edge: Self.edge)), .bucket)
        // A limited upload has no loadable link but is read from the bucket.
        XCTAssertEqual(EdgeOwnReads.source(loadableURL: nil, destination: r2(edge: Self.edge)), .bucket)
        // Without Edge, or without its destination here: the link as before.
        XCTAssertFalse(EdgeOwnReads.readsBucket(r2(edge: nil)))
        XCTAssertEqual(EdgeOwnReads.source(loadableURL: link, destination: r2(edge: nil)), .link(link))
        XCTAssertEqual(EdgeOwnReads.source(loadableURL: link, destination: nil), .link(link))
        let webdav = DestinationConfig(name: "DAV", preset: .webdav, endpoint: "https://dav.example.com", region: "", bucket: "",
                                       publicBaseURL: "https://dav.example.com", objectPathTemplate: "{filename}", forcePathStyle: false,
                                       isDefault: false, edge: Self.edge)
        XCTAssertFalse(EdgeOwnReads.readsBucket(webdav))
    }
}

/// `XCTAssertThrowsError` for async calls that return something.
func edgeAssertThrows<T>(_ expression: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        _ = try await expression()
        XCTFail("No error was thrown", file: file, line: line)
    } catch {}
}
