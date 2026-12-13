import XCTest

/// Aktar Edge's counts and events (docs/aktar-edge.md, E1), with the
/// Worker answered by a mocked URLProtocol (`RESTStub`).
final class EdgeEventsTests: XCTestCase {
    private let record1 = UUID()
    private let record2 = UUID()

    private func lookup(_ key: String) -> EdgeEventPlanner.RecordRef? {
        switch key {
        case "2026/12/a.png", "2026/12/a.html": return EdgeEventPlanner.RecordRef(id: record1, name: "a.png")
        case "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/report.pdf": return EdgeEventPlanner.RecordRef(id: record2, name: "report.pdf")
        default: return nil
        }
    }

    private func event(_ id: Int, _ kind: String, _ key: String, detail: String? = nil) -> EdgeEvent {
        EdgeEvent(id: id, kind: EdgeEvent.Kind(rawValue: kind), key: key, at: 1_800_000_000 + id, country: "TR", detail: detail)
    }

    func testOneNotificationPerRecordAndUnknownKeysSkipped() {
        let events = [
            event(5, "first_view", "2026/12/a.html"),
            event(6, "first_view", "2026/12/a.png"), // the same record's file
            event(7, "first_view", "someone/else.png"), // not a history record
            event(8, "something_new", "2026/12/a.png"), // a kind this version doesn't know
            event(9, "limit_reached", "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/report.pdf", detail: "deleted"),
            event(10, "comment", "2026/12/a.html", detail: String(repeating: "x", count: 140)),
        ]
        let result = EdgeEventPlanner.plan(events: events, last: 10, state: EdgeEventsState(last: 4), notify: .init(), record: lookup)
        XCTAssertEqual(result.notes.map(\.kind), [.firstView, .limitReached, .comment])
        XCTAssertEqual(result.notes.map(\.recordID), [record1, record2, record1])
        XCTAssertEqual(result.notes[0].body, "a.png was opened for the first time.")
        XCTAssertEqual(result.notes[1].body, "report.pdf: the last allowed download is done. The file was deleted.")
        XCTAssertEqual(result.notes[2].body, "a.png: " + String(repeating: "x", count: 100) + "\u{2026}")
        XCTAssertEqual(result.state.last, 10)
        XCTAssertEqual(result.state.firstViews, [record1])

        // A later pull doesn't announce the record's first view again.
        let again = EdgeEventPlanner.plan(events: [event(11, "first_view", "2026/12/a.png")], last: 11, state: result.state, notify: .init(), record: lookup)
        XCTAssertTrue(again.notes.isEmpty)
        XCTAssertEqual(again.state.last, 11)

        // Events at or before the last id are never repeated.
        let old = EdgeEventPlanner.plan(events: events, last: 10, state: result.state, notify: .init(), record: lookup)
        XCTAssertTrue(old.notes.isEmpty)
    }

    func testNotifyTogglesAndKeptFile() {
        let notify = EdgeSettings.Notify(firstView: false, limit: true, comments: false)
        let events = [
            event(1, "first_view", "2026/12/a.png"),
            event(2, "comment", "2026/12/a.html", detail: "hi"),
            event(3, "limit_reached", "aktar-limited/Q2xd8LmP0aZk3VbN7rT1yW/report.pdf"),
        ]
        let result = EdgeEventPlanner.plan(events: events, last: 3, state: EdgeEventsState(last: 0), notify: notify, record: lookup)
        XCTAssertEqual(result.notes.map(\.kind), [.limitReached])
        XCTAssertEqual(result.notes.first?.body, "report.pdf: the last allowed download is done.")
        // Switched off, the first view still counts as announced.
        XCTAssertEqual(result.state.firstViews, [record1])
        XCTAssertEqual(notify.kinds, ["limit_reached"])
        XCTAssertEqual(EdgeSettings.Notify().kinds, ["first_view", "limit_reached", "comment"])
    }

    func testEventsStateIsKeptPerDestination() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "EdgeEventsTests-\(UUID().uuidString)"))
        let id = UUID()
        XCTAssertNil(EdgeEventsStore.load(id, defaults: defaults), "no state: the first pull only stores the id")
        EdgeEventsStore.save(EdgeEventsState(last: 42, firstViews: [record1]), for: id, defaults: defaults)
        XCTAssertEqual(EdgeEventsStore.load(id, defaults: defaults), EdgeEventsState(last: 42, firstViews: [record1]))
        XCTAssertNil(EdgeEventsStore.load(UUID(), defaults: defaults))
        EdgeEventsStore.forget(id, defaults: defaults)
        XCTAssertNil(EdgeEventsStore.load(id, defaults: defaults))
    }

    func testRecordStats() {
        let stats = [
            "p.html": EdgeStats(views: 12, downloads: 0, bots: 3, firstAt: 1_800_000_100, lastAt: 1_800_000_900),
            "f.png": EdgeStats(views: 2, downloads: 7, bots: 0, firstAt: 1_800_000_050, lastAt: 1_800_000_500),
        ]
        let withPage = EdgeCounting.stats(fileKey: "f.png", pageKey: "p.html", from: stats)
        XCTAssertEqual(withPage.views, 12)
        XCTAssertEqual(withPage.downloads, 7)
        XCTAssertEqual(withPage.firstViewedAt, Date(timeIntervalSince1970: 1_800_000_050))

        let fileOnly = EdgeCounting.stats(fileKey: "f.png", pageKey: nil, from: stats)
        XCTAssertEqual(fileOnly, EdgeCounting.RecordStats(views: 2, downloads: 7, firstViewedAt: Date(timeIntervalSince1970: 1_800_000_050)))

        let none = EdgeCounting.stats(fileKey: "new.png", pageKey: nil, from: stats)
        XCTAssertEqual(none, EdgeCounting.RecordStats(views: 0, downloads: 0, firstViewedAt: nil))
    }

    func testWhatIsCounted() {
        let route = EdgeSettings(url: "https://files.example.com", mode: .route, accountId: "a", worker: "w", databaseId: "d")
        XCTAssertTrue(EdgeCounting.isCounted(edge: route, fileKey: "x.png", linkHosts: ["files.example.com"]))
        let dev = EdgeSettings(url: "https://aktar-edge-aktar.me.workers.dev", mode: .workersDev, accountId: "a", worker: "w", databaseId: "d")
        XCTAssertFalse(EdgeCounting.isCounted(edge: dev, fileKey: "x.png", linkHosts: ["pub-1.r2.dev"]))
        XCTAssertTrue(EdgeCounting.isCounted(edge: dev, fileKey: "aktar-limited/abc/x.png", linkHosts: ["pub-1.r2.dev"]))
        XCTAssertTrue(EdgeCounting.isCounted(edge: dev, fileKey: "x.png", linkHosts: ["AKTAR-EDGE-AKTAR.me.workers.dev"]))
    }

    // MARK: - The Worker's answers

    private let edgeKey = "edge_test-vector-key-0000000000000000000000000000"

    private func client() -> EdgeClient {
        EdgeClient(base: "https://files.example.com", edgeKey: edgeKey, session: RESTStub.session())
    }

    func testStatsRequest() async throws {
        RESTStub.shared.reset { request in
            guard request.method == "POST", request.path == "/_aktar/v1/admin/stats" else { return .status(404) }
            return .json(["stats": ["f.png": ["views": 2, "downloads": 7, "bots": 1, "firstAt": 1_800_000_050, "lastAt": NSNull()]]])
        }
        let stats = try await client().stats(keys: ["f.png", "p.html", "f.png"])
        XCTAssertEqual(stats, ["f.png": EdgeStats(views: 2, downloads: 7, bots: 1, firstAt: 1_800_000_050, lastAt: nil)])
        let request = try XCTUnwrap(RESTStub.shared.requests.first)
        XCTAssertEqual(request.header("Authorization"), "Bearer \(edgeKey)")
        XCTAssertEqual(request.json?["keys"] as? [String], ["f.png", "p.html"])

        // More than 500 keys go in several calls.
        RESTStub.shared.reset { _ in .json(["stats": [:]]) }
        _ = try await client().stats(keys: (0..<1200).map { "k\($0)" })
        XCTAssertEqual(RESTStub.shared.requests.map { ($0.json?["keys"] as? [String])?.count ?? 0 }, [500, 500, 200])
    }

    func testEventsAndStatusRequests() async throws {
        RESTStub.shared.reset { request in
            switch request.path {
            case "/_aktar/v1/admin/events":
                return .json(["events": [
                    ["id": 8, "kind": "first_view", "key": "a.png", "at": 1_800_000_000, "country": "DE", "detail": NSNull()],
                    ["id": 9, "kind": "comment", "key": "a.html", "at": 1_800_000_001, "country": NSNull(), "detail": "Nice"],
                ], "last": 9])
            case "/_aktar/v1/admin/status":
                return .json(["app": "aktar-edge", "version": "1.0.0", "config": ["notifyUrl": "https://ntfy.sh/topic", "notifyFormat": "ntfy", "notifyKinds": ["first_view"], "turnstileSiteKey": NSNull(), "hasTurnstileSecret": false],
                              "counts": ["keys": 3, "lastEvent": 41, "openLimits": 0, "comments": 1, "redirects": 0]])
            case "/_aktar/v1/admin/config":
                return .json(["notifyUrl": NSNull(), "notifyFormat": "json", "notifyKinds": ["first_view", "comment"], "turnstileSiteKey": NSNull(), "hasTurnstileSecret": false])
            default:
                return .status(404)
            }
        }
        let page = try await client().events(since: 7)
        XCTAssertEqual(page.last, 9)
        XCTAssertEqual(page.events.map(\.kind), [.firstView, .comment])
        XCTAssertEqual(page.events[1].detail, "Nice")
        XCTAssertNil(page.events[1].country)
        let query = try XCTUnwrap(RESTStub.shared.requests.first?.query)
        XCTAssertEqual(query["since"], "7")
        XCTAssertEqual(query["limit"], "500")

        let status = try await client().status()
        XCTAssertEqual(status.lastEvent, 41)
        XCTAssertEqual(status.config.notifyUrl, "https://ntfy.sh/topic")
        XCTAssertEqual(status.config.notifyFormat, .ntfy)

        // Also send to: a cleared URL is sent as null.
        let saved = try await client().putConfig(["notifyUrl": NSNull(), "notifyFormat": "json", "notifyKinds": ["first_view", "comment"]])
        XCTAssertNil(saved.notifyUrl)
        let sent = try XCTUnwrap(RESTStub.shared.requests.last)
        XCTAssertEqual(sent.method, "PUT")
        XCTAssertTrue(sent.json?["notifyUrl"] is NSNull)
        XCTAssertEqual(sent.json?["notifyKinds"] as? [String], ["first_view", "comment"])
    }
}
