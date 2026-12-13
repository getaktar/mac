import XCTest

/// The local API's comments routes (docs/aktar-edge.md, "Local API and
/// CLI"): which page they use, the errors without Edge or a page, and the
/// answers of GET, PUT and DELETE against a fake Worker.
final class EdgeCommentsAPITests: XCTestCase {
    private final class FakeAdmin: EdgeFeedbackAdmin, @unchecked Sendable {
        var settings = EdgePageSettings(page: "a.html", comments: true, reactions: true, reactionCounts: ["❤️": 2, "👍": 5, "🦊": 1])
        var list = [EdgeComment(id: 9, name: "", body: "Second", at: 1_800_000_100), EdgeComment(id: 4, name: "Ada", body: "First", at: 1_800_000_000)]
        var turnstile: Result<Bool, Error> = .success(true)
        var failure: Error?
        var calls: [String] = []

        func page(_ page: String) async throws -> EdgePageSettings {
            calls.append("page \(page)")
            if let failure { throw failure }
            return settings
        }

        func setPage(_ page: String, on: Bool) async throws -> EdgePageSettings {
            calls.append("setPage \(page) \(on)")
            if let failure { throw failure }
            settings = EdgePageSettings(page: page, comments: on, reactions: on, reactionCounts: settings.reactionCounts)
            return settings
        }

        func comments(page: String) async throws -> [EdgeComment] {
            calls.append("comments \(page)")
            if let failure { throw failure }
            return list
        }

        func deleteComment(id: Int) async throws {
            calls.append("delete \(id)")
            if let failure { throw failure }
        }

        func hasTurnstileSecret() async throws -> Bool {
            try turnstile.get()
        }
    }

    private func json(_ outcome: EdgeCommentsAPI.Outcome, file: StaticString = #filePath, line: UInt = #line) throws -> (String, [String: Any]) {
        guard case .ok(let data) = outcome else {
            XCTFail("Expected an answer, got \(outcome)", file: file, line: line)
            return ("", [:])
        }
        let text = String(decoding: data, as: UTF8.self)
        return (text, try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]))
    }

    private func problem(_ outcome: EdgeCommentsAPI.Outcome) -> EdgeCommentsAPI.Problem? {
        if case .problem(let status, let message) = outcome { return EdgeCommentsAPI.Problem(status: status, message: message) }
        return nil
    }

    // MARK: - Which page

    func testNoEdgeIs404AndNoPageIs400() {
        XCTAssertEqual(EdgeCommentsAPI.pageKey(hasEdge: false, sharePageKey: "a.html", isEncrypted: false),
                       .failure(.init(status: 404, message: "This upload's destination has no Aktar Edge.")))
        // Without Edge the page doesn't matter.
        XCTAssertEqual(EdgeCommentsAPI.pageKey(hasEdge: false, sharePageKey: nil, isEncrypted: false),
                       .failure(.init(status: 404, message: "This upload's destination has no Aktar Edge.")))
        XCTAssertEqual(EdgeCommentsAPI.pageKey(hasEdge: true, sharePageKey: nil, isEncrypted: false),
                       .failure(.init(status: 400, message: "This upload has no share page.")))
        // Encrypted pages and keys the Worker doesn't take as pages.
        XCTAssertEqual(EdgeCommentsAPI.pageKey(hasEdge: true, sharePageKey: "a.html", isEncrypted: true),
                       .failure(.init(status: 400, message: "This upload has no share page.")))
        XCTAssertEqual(EdgeCommentsAPI.pageKey(hasEdge: true, sharePageKey: "a.html.closed", isEncrypted: false),
                       .failure(.init(status: 400, message: "This upload has no share page.")))
        XCTAssertEqual(EdgeCommentsAPI.pageKey(hasEdge: true, sharePageKey: "2026/12/a.gallery.html", isEncrypted: false),
                       .success("2026/12/a.gallery.html"))
    }

    // MARK: - Routes

    func testGetListsReactionsInTheWidgetsOrderAndCommentsNewestLast() async throws {
        let admin = FakeAdmin()
        let got = await EdgeCommentsAPI.get(admin, page: "a.html")
        let (text, object) = try json(got)
        XCTAssertEqual(object["enabled"] as? Bool, true)
        XCTAssertEqual(object["turnstile"] as? Bool, true)
        XCTAssertTrue(text.contains(#""reactions":{"👍":5,"❤️":2,"🦊":1}"#), text)
        let comments = try XCTUnwrap(object["comments"] as? [[String: Any]])
        XCTAssertEqual(comments.map { $0["id"] as? Int }, [4, 9])
        XCTAssertEqual(comments.first?["name"] as? String, "Ada")
        XCTAssertEqual(comments.first?["body"] as? String, "First")
        XCTAssertEqual(comments.first?["at"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(admin.calls, ["page a.html", "comments a.html"])
    }

    func testTurnstileIsFalseWhenUnknown() async throws {
        let admin = FakeAdmin()
        admin.turnstile = .failure(EdgeError.unreachable("x"))
        let got = await EdgeCommentsAPI.get(admin, page: "a.html")
        let (_, object) = try json(got)
        XCTAssertEqual(object["turnstile"] as? Bool, false)
    }

    func testPutTurnsBothOnOrOffThenAnswersLikeGet() async throws {
        let admin = FakeAdmin()
        let put = await EdgeCommentsAPI.put(admin, page: "a.html", body: Data(#"{"enabled":false}"#.utf8))
        let (_, object) = try json(put)
        XCTAssertEqual(object["enabled"] as? Bool, false)
        XCTAssertNotNil(object["comments"])
        XCTAssertEqual(admin.calls, ["setPage a.html false", "comments a.html"])

        for body in ["", "{}", #"{"enabled":1}"#, #"{"enabled":"true"}"#] {
            let outcome = await EdgeCommentsAPI.put(admin, page: "a.html", body: Data(body.utf8))
            XCTAssertEqual(problem(outcome), .init(status: 400, message: EdgeCommentsAPI.badEnabled), body)
        }
    }

    func testDeleteAnswersOk() async throws {
        let admin = FakeAdmin()
        let deleted = await EdgeCommentsAPI.delete(admin, commentID: "12")
        let (text, _) = try json(deleted)
        XCTAssertEqual(text, #"{"ok":true}"#)
        XCTAssertEqual(admin.calls, ["delete 12"])
        for raw in ["", "abc", "-1", "1.5"] {
            let outcome = await EdgeCommentsAPI.delete(admin, commentID: raw)
            XCTAssertEqual(problem(outcome), .init(status: 400, message: EdgeCommentsAPI.badCommentID), raw)
        }
    }

    func testWorkerFailuresAre503() async {
        let admin = FakeAdmin()
        admin.failure = EdgeError.unreachable("timed out")
        let unreachable = await EdgeCommentsAPI.get(admin, page: "a.html")
        XCTAssertEqual(problem(unreachable), .init(status: 503, message: "Aktar Edge can\u{2019}t be reached right now."))
        admin.failure = EdgeError.answered("page not found")
        let answered = await EdgeCommentsAPI.delete(admin, commentID: "3")
        XCTAssertEqual(problem(answered), .init(status: 503, message: "Aktar Edge answered: page not found"))
    }
}
