import XCTest

/// File request additions (docs/share-pages.md, part 4): file types, the
/// sender's message and the notify URL.
final class FileRequestNotifyTests: XCTestCase {
    func testFileTypesAreParsed() throws {
        XCTAssertEqual(try FileRequests.parseAccept(""), [])
        XCTAssertEqual(try FileRequests.parseAccept(" png, .JPG  pdf;png "), ["png", "jpg", "pdf"])
        XCTAssertThrowsError(try FileRequests.parseAccept("png, image/*")) { error in
            XCTAssertEqual(error as? FileRequests.AcceptError, .invalid("image/*"))
        }
        XCTAssertThrowsError(try FileRequests.parseAccept("averyveryverylongext"))
        XCTAssertThrowsError(try FileRequests.parseAccept((1...31).map { "e\($0)" }.joined(separator: ","))) { error in
            XCTAssertEqual(error as? FileRequests.AcceptError, .tooMany)
        }
    }

    func testFileTypesAreChecked() {
        XCTAssertTrue(FileRequests.isAccepted("a.exe", accept: nil))
        XCTAssertTrue(FileRequests.isAccepted("a", accept: []))
        XCTAssertTrue(FileRequests.isAccepted("Shot.PNG", accept: ["png"]))
        XCTAssertFalse(FileRequests.isAccepted("shot.png.exe", accept: ["png"]))
        XCTAssertFalse(FileRequests.isAccepted("upload-3", accept: ["png"]))
    }

    func testSenderNoteIsReadAndCleaned() {
        let meta = Data(#"{"v":1,"name":"a.png","note":"  Hi\u0007 there\nsecond line  "}"#.utf8)
        XCTAssertEqual(FileRequests.metadataName(meta), "a.png")
        XCTAssertEqual(FileRequests.metadataNote(meta), "Hi there\nsecond line")
        XCTAssertNil(FileRequests.metadataNote(Data(#"{"v":1,"name":"a"}"#.utf8)))
        XCTAssertNil(FileRequests.sanitizedNote("   "))
        XCTAssertEqual(FileRequests.sanitizedNote(String(repeating: "x", count: 600))?.count, 500)
    }

    func testOlderRequestsStillLoad() throws {
        let json = #"[{"id":"r1","destinationId":"7F0C5C7A-8D7B-4C3C-9C55-2C5E2B1E9A11","title":"","note":"","createdAt":"2026-11-10T10:00:00Z","expiresAt":"2026-11-11T10:00:00Z","slotCount":5,"maxBytes":100,"link":"https://x/y","received":0}]"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let requests = try decoder.decode([FileRequest].self, from: Data(json.utf8))
        XCTAssertNil(requests[0].accept)
        XCTAssertNil(requests[0].webhook)
    }

    func testNotifyURLMustBeHTTPS() throws {
        XCTAssertNil(try RequestWebhook.normalized("  "))
        XCTAssertEqual(try RequestWebhook.normalized(" https://ntfy.sh/my-topic "), "https://ntfy.sh/my-topic")
        XCTAssertThrowsError(try RequestWebhook.normalized("http://ntfy.sh/x"))
        XCTAssertThrowsError(try RequestWebhook.normalized("ntfy.sh/x"))
        XCTAssertThrowsError(try RequestWebhook.normalized("https://"))
    }

    func testNotifyURLKinds() {
        XCTAssertEqual(RequestWebhook.kind(of: "https://hooks.slack.com/services/T/B/x"), .slack)
        XCTAssertEqual(RequestWebhook.kind(of: "https://discord.com/api/webhooks/1/abc"), .discord)
        XCTAssertEqual(RequestWebhook.kind(of: "https://ptb.discord.com/api/webhooks/1/abc"), .discord)
        XCTAssertEqual(RequestWebhook.kind(of: "https://discord.com/channels/1"), .json)
        XCTAssertEqual(RequestWebhook.kind(of: "https://ntfy.sh/topic"), .ntfy)
        XCTAssertEqual(RequestWebhook.kind(of: "https://ntfy.example.com/topic"), .ntfy)
        XCTAssertEqual(RequestWebhook.kind(of: "https://example.com/hook"), .json)
    }

    private let request = FileRequest(
        id: "abc", destinationId: UUID(), title: "Logs", note: "", createdAt: .now, expiresAt: .now,
        slotCount: 5, maxBytes: 100, link: "https://cdn.example.com/.aktar/requests/abc/index.html", received: 2, closedAt: nil
    )
    private let files = [
        RequestWebhook.File(name: "a.log", size: 12, url: "https://cdn.example.com/a.log", note: "From the crash"),
        RequestWebhook.File(name: "b.png", size: 34, url: nil, note: nil),
    ]

    func testGenericPayload() throws {
        let urlRequest = try XCTUnwrap(RequestWebhook.urlRequest(url: "https://example.com/hook", request: request, files: files, now: Date(timeIntervalSince1970: 0)))
        XCTAssertEqual(urlRequest.httpMethod, "POST")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
        XCTAssertEqual(object["event"] as? String, "request.files")
        XCTAssertEqual(object["at"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertEqual((object["request"] as? [String: String])?["id"], "abc")
        let sent = try XCTUnwrap(object["files"] as? [[String: Any]])
        XCTAssertEqual(sent[0]["note"] as? String, "From the crash")
        XCTAssertEqual(sent[0]["url"] as? String, "https://cdn.example.com/a.log")
        XCTAssertNil(sent[1]["url"])
        XCTAssertEqual(sent[1]["size"] as? Int, 34)
    }

    func testMessageShapes() throws {
        let slack = try XCTUnwrap(RequestWebhook.urlRequest(url: "https://hooks.slack.com/services/x", request: request, files: files))
        let slackBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(slack.httpBody)) as? [String: String])
        XCTAssertEqual(Array(slackBody.keys), ["text"])
        XCTAssertTrue(slackBody["text"]!.contains("a.log: https://cdn.example.com/a.log\n\u{201C}From the crash\u{201D}\nb.png"))

        let discord = try XCTUnwrap(RequestWebhook.urlRequest(url: "https://discord.com/api/webhooks/1/x", request: request, files: files))
        let discordBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(discord.httpBody)) as? [String: String])
        XCTAssertEqual(Array(discordBody.keys), ["content"])

        let ntfy = try XCTUnwrap(RequestWebhook.urlRequest(url: "https://ntfy.sh/topic", request: request, files: files))
        XCTAssertEqual(ntfy.value(forHTTPHeaderField: "Content-Type"), "text/plain; charset=utf-8")
        XCTAssertNotNil(ntfy.value(forHTTPHeaderField: "Title"))
        XCTAssertTrue(String(decoding: try XCTUnwrap(ntfy.httpBody), as: UTF8.self).hasSuffix("b.png"))
    }

    func testHeaderEncoding() {
        XCTAssertEqual(RequestWebhook.encodedHeader("Received 2 files"), "Received 2 files")
        XCTAssertEqual(RequestWebhook.encodedHeader("2 dosya alındı"), "=?UTF-8?B?MiBkb3N5YSBhbMSxbmTEsQ==?=")
    }

    // MARK: - AKT-90

    func testClosedPage() {
        let page = SharePage(kind: .closed, lang: "en", created: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(SharePages.dataJSON(page), #"{"v":1,"kind":"closed","lang":"en","created":"2027-01-15T08:00:00Z","expires":null}"#)
        let head = SharePages.head(for: page)
        XCTAssertEqual(head.title, "Link closed")
        XCTAssertTrue(head.meta.contains("This link was closed by its owner."))
        XCTAssertEqual(SharePages.closedKey(of: "2026/12/x.png.html"), "2026/12/x.png.html.closed")
    }

    func testCloneDuration() {
        XCTAssertEqual(FileRequests.nearestDuration(to: 3600), 3600)
        XCTAssertEqual(FileRequests.nearestDuration(to: 5 * 3600), 3600)
        XCTAssertEqual(FileRequests.nearestDuration(to: 2 * 86_400), 86_400)
        XCTAssertEqual(FileRequests.nearestDuration(to: 6 * 86_400), 7 * 86_400)
    }
}
