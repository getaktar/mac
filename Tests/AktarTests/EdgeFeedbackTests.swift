import XCTest

/// Comments and reactions on share pages (docs/aktar-edge.md, E4): which
/// pages get them, the link copied in workers.dev mode, the admin calls
/// for a page's toggle, its reactions and its comments, and how a comment
/// reads as a notification.
final class EdgeFeedbackTests: XCTestCase {
    private static let edgeKey = "edge_test-vector-key-0000000000000000000000000000"

    private func edge(_ mode: EdgeSettings.Mode = .route, comments: Bool? = true) -> EdgeSettings {
        var edge = EdgeSettings(url: mode == .route ? "https://files.example.com" : "https://aktar-edge-b.sub.workers.dev",
                                mode: mode, accountId: "acc", worker: "aktar-edge-b", databaseId: "db")
        edge.comments = comments
        return edge
    }

    private func client(_ base: String = "https://files.example.com") -> EdgeClient {
        EdgeClient(base: base, edgeKey: Self.edgeKey, session: RESTStub.session())
    }

    // MARK: - Which pages

    func testOnlyNewFileAndGalleryPagesWithTheDefaultOn() {
        XCTAssertTrue(EdgeFeedback.turnsOn(.file, pageKey: "2026/12/a.html", edge: edge()))
        XCTAssertTrue(EdgeFeedback.turnsOn(.gallery, pageKey: "2026/12/a-gallery.html", edge: edge()))
        XCTAssertTrue(EdgeFeedback.turnsOn(.text, pageKey: "2026/12/a.html", edge: edge()))
        // Off by default, and without Edge nothing happens.
        XCTAssertFalse(EdgeFeedback.turnsOn(.file, pageKey: "2026/12/a.html", edge: edge(comments: nil)))
        XCTAssertFalse(EdgeFeedback.turnsOn(.file, pageKey: "2026/12/a.html", edge: edge(comments: false)))
        XCTAssertFalse(EdgeFeedback.turnsOn(.file, pageKey: "2026/12/a.html", edge: nil))
        // Encrypted, closed and request pages never get them.
        for kind: SharePage.Kind in [.encrypted, .closed, .request] {
            XCTAssertFalse(EdgeFeedback.turnsOn(kind, pageKey: "2026/12/a.html", edge: edge()))
        }
        // The Worker only takes .html keys.
        XCTAssertFalse(EdgeFeedback.turnsOn(.file, pageKey: "2026/12/a", edge: edge()))
    }

    func testWorkersDevCopiesThePageWithTheEdgeHost() {
        let devEdge = edge(.workersDev)
        XCTAssertEqual(EdgeFeedback.copiedPageLink(edge: devEdge, pageKey: "2026/12/my page.html", commentsOn: true)?.absoluteString,
                       "https://aktar-edge-b.sub.workers.dev/2026/12/my%20page.html")
        // Route mode: the domain already goes through the Worker.
        XCTAssertNil(EdgeFeedback.copiedPageLink(edge: edge(.route), pageKey: "2026/12/a.html", commentsOn: true))
        // Comments off: the usual link.
        XCTAssertNil(EdgeFeedback.copiedPageLink(edge: devEdge, pageKey: "2026/12/a.html", commentsOn: false))
        XCTAssertNil(EdgeFeedback.copiedPageLink(edge: nil, pageKey: "2026/12/a.html", commentsOn: true))
    }

    // MARK: - Admin calls

    func testPageToggleAndReactionCounts() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/_aktar/v1/admin/pages"):
                return .json(["page": request.query["page"] ?? "", "comments": true, "reactions": true,
                              "reactionCounts": ["❤️": 2, "👍": 5, "🦊": 1, "😂": 0]])
            case ("PUT", "/_aktar/v1/admin/pages"):
                return .json(["page": request.json?["page"] ?? "", "comments": request.json?["comments"] ?? false, "reactions": request.json?["reactions"] ?? false])
            default:
                return .status(404)
            }
        }
        let settings = try await client().page("2026/12/a b.html")
        XCTAssertTrue(settings.isOn)
        XCTAssertEqual(settings.page, "2026/12/a b.html")
        // Zero counts are left out; the widget's order first, unknown emoji after.
        XCTAssertEqual(settings.orderedReactions.map(\.emoji), ["👍", "❤️", "🦊"])
        XCTAssertEqual(settings.orderedReactions.map(\.count), [5, 2, 1])
        let asked = try XCTUnwrap(RESTStub.shared.requests.first)
        XCTAssertEqual(asked.header("Authorization"), "Bearer \(Self.edgeKey)")
        XCTAssertEqual(asked.query["page"], "2026/12/a b.html")
        XCTAssertTrue(asked.url.absoluteString.contains("page=2026%2F12%2Fa%20b.html"))

        // Comments and reactions go on and off together.
        let off = try await client().setPage("2026/12/a b.html", on: false)
        XCTAssertFalse(off.isOn)
        let sent = try XCTUnwrap(RESTStub.shared.requests.last)
        XCTAssertEqual(sent.method, "PUT")
        XCTAssertEqual(sent.json?["page"] as? String, "2026/12/a b.html")
        XCTAssertEqual(sent.json?["comments"] as? Bool, false)
        XCTAssertEqual(sent.json?["reactions"] as? Bool, false)
        _ = try await client().setPage("2026/12/a b.html", on: true)
        XCTAssertEqual(RESTStub.shared.requests.last?.json?["comments"] as? Bool, true)
        XCTAssertEqual(RESTStub.shared.requests.last?.json?["reactions"] as? Bool, true)
    }

    /// A page whose comments and reactions are off keeps its counts (the
    /// Worker returns them since edge 17cdeac), so the details show them.
    func testOffPageKeepsItsReactionCounts() {
        let settings = EdgePageSettings(["page": "x.html", "comments": false, "reactions": false, "reactionCounts": ["👍": 3]], page: "x.html")
        XCTAssertFalse(settings.isOn)
        XCTAssertEqual(settings.orderedReactions.map(\.count), [3])
    }

    func testPageWithoutSettingsIsOff() async throws {
        RESTStub.shared.reset { _ in .json(["page": "x.html", "comments": false, "reactions": false, "reactionCounts": [:]]) }
        let settings = try await client().page("x.html")
        XCTAssertFalse(settings.isOn)
        XCTAssertTrue(settings.orderedReactions.isEmpty)
    }

    func testCommentsListAndDelete() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/_aktar/v1/admin/comments"):
                return .json(["comments": [
                    ["id": 3, "name": "Ada", "body": "Nice one", "at": 1_800_000_000],
                    ["id": 4, "name": "", "body": "Second", "at": 1_800_000_100],
                    ["name": "no id"],
                ]])
            case ("DELETE", "/_aktar/v1/admin/comments"):
                return .json(["ok": true])
            default:
                return .status(404)
            }
        }
        let comments = try await client().comments(page: "2026/12/a.html")
        XCTAssertEqual(comments.map(\.id), [3, 4])
        XCTAssertEqual(comments[0].name, "Ada")
        XCTAssertEqual(comments[0].body, "Nice one")
        XCTAssertEqual(comments[0].date, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(RESTStub.shared.requests.last?.query["page"], "2026/12/a.html")

        try await client().deleteComment(id: 4)
        let deleted = try XCTUnwrap(RESTStub.shared.requests.last)
        XCTAssertEqual(deleted.method, "DELETE")
        XCTAssertEqual(deleted.query["id"], "4")
    }

    func testRefusedKeyAndWorkerErrors() async {
        RESTStub.shared.reset { _ in .status(401) }
        do {
            _ = try await client().comments(page: "a.html")
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeError, .refusedKey)
        }
        RESTStub.shared.reset { _ in .json(["error": "page must be a share page key (.html)."], status: 400) }
        do {
            try await client().setPage("a.png", on: true)
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? EdgeError, .answered("page must be a share page key (.html)."))
        }
    }

    // MARK: - Notifications

    func testCommentSnippetReadsAsOneLine() {
        XCTAssertEqual(EdgeFeedback.snippet("Nice\n\n  one\tthere"), "Nice one there")
        XCTAssertEqual(EdgeFeedback.snippet(String(repeating: "a", count: 100)), String(repeating: "a", count: 100))
        XCTAssertEqual(EdgeFeedback.snippet(String(repeating: "a", count: 101)), String(repeating: "a", count: 100) + "\u{2026}")
        XCTAssertEqual(EdgeFeedback.snippet(""), "")

        let ref = EdgeEventPlanner.RecordRef(id: UUID(), name: "a.png")
        XCTAssertEqual(EdgeEventPlanner.note(kind: .comment, ref: ref, detail: "Great\nshot").body, "a.png: Great shot")
        XCTAssertEqual(EdgeEventPlanner.note(kind: .comment, ref: ref, detail: nil).body, "a.png")
        XCTAssertEqual(EdgeEventPlanner.note(kind: .comment, ref: ref, detail: "x").title, "New comment")
    }
}
