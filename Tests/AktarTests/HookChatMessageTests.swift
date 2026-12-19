import XCTest
@testable import Aktar

/// Slack and Discord webhooks get a chat message (docs/destination-automation.md, 4).
final class HookChatMessageTests: XCTestCase {
    private func object(_ data: Data?) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? NSDictionary)
    }

    func testSlackGetsText() throws {
        let body = RequestWebhook.chatBody(for: " https://hooks.slack.com/services/T0/B0/x ", text: "shot.png: https://cdn.example.com/a/shot.png")
        XCTAssertEqual(try object(body), ["text": "shot.png: https://cdn.example.com/a/shot.png"])
    }

    func testDiscordGetsContentCutTo2000() throws {
        let long = String(repeating: "a", count: 2100)
        let body = try object(RequestWebhook.chatBody(for: "https://discord.com/api/webhooks/1/abc", text: long))
        XCTAssertEqual((body["content"] as? String)?.count, 2000)
    }

    func testOtherAddressesGetTheJSONPayload() {
        for address in ["https://discord.com/channels/1", "https://example.com/hook", "https://ntfy.sh/topic"] {
            XCTAssertNil(RequestWebhook.chatBody(for: address, text: "x"), address)
        }
    }

    func testChatTextPrefersTheShortLink() {
        func payload(_ short: String?) -> WatchHookPayload {
            WatchHookPayload(
                event: "upload.succeeded",
                destination: .init(id: "d1", name: "R2"),
                file: .init(path: "/tmp/shot.png", name: "shot.png", size: 10),
                upload: .init(key: "a/shot.png", url: "https://cdn.example.com/a/shot.png", destinationID: "d1", reused: false, shortUrl: short)
            )
        }
        XCTAssertEqual(payload(nil).chatText, "shot.png: https://cdn.example.com/a/shot.png")
        XCTAssertEqual(payload("https://s.example/x").chatText, "shot.png: https://s.example/x")
    }
}
