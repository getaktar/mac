import XCTest

/// docs/checks-and-extras.md, parts 5 and 6: the Finder extension's index
/// and its requests, and the widgets' snapshot and links.
final class FinderWidgetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_796_904_000)

    private func entry(_ path: String, _ state: FinderIndex.State, minutesAgo: Double) -> FinderIndex.Entry {
        FinderIndex.Entry(path: path, state: state, id: state == .uploaded ? UUID().uuidString : nil,
                          link: "https://cdn.example.com/x", shortLink: nil, temporaryLinks: true,
                          date: now.addingTimeInterval(-minutesAgo * 60))
    }

    func testIndexKeepsOneEntryPerPathWithPendingFirst() {
        let index = FinderIndex.make(entries: [
            entry("/Users/a/Desktop/one.png", .uploaded, minutesAgo: 1),
            entry("/Users/a/Desktop/one.png", .pending, minutesAgo: 5),
            entry("/Users/a/Documents/two.pdf", .uploaded, minutesAgo: 10),
            entry("/Users/a/Documents/two.pdf", .uploaded, minutesAgo: 20),
        ], watched: ["/Users/a/Screenshots"], now: now)
        XCTAssertEqual(index.entries.count, 2)
        XCTAssertEqual(index.byPath["/Users/a/Desktop/one.png"]?.state, .pending)
        XCTAssertEqual(index.byPath["/Users/a/Documents/two.pdf"]?.date, now.addingTimeInterval(-600))
        // Watched folders first, then the newest entries' folders.
        XCTAssertEqual(index.folders, ["/Users/a/Screenshots", "/Users/a/Desktop", "/Users/a/Documents"])
    }

    func testIndexWatchesAtMost500Folders() {
        let entries = (0..<700).map { entry("/Users/a/f\($0)/x.png", .uploaded, minutesAgo: Double($0)) }
        let index = FinderIndex.make(entries: entries, watched: [], now: now)
        XCTAssertEqual(index.folders.count, FinderIndex.maxFolders)
        XCTAssertEqual(index.folders.first, "/Users/a/f0")
        XCTAssertEqual(index.entries.count, 700)
    }

    func testIndexRoundTrips() throws {
        let index = FinderIndex.make(entries: [entry("/Users/a/x.png", .uploaded, minutesAgo: 0)], watched: [], now: now)
        let data = try XCTUnwrap(index.data())
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(FinderIndex.self, from: data), index)
    }

    func testRequestsParse() {
        let id = UUID()
        let request = FinderRequest(action: .copyTemporaryLink, id: id, seconds: 3600)
        XCTAssertEqual(FinderRequest(request.string), request)
        XCTAssertEqual(FinderRequest("show|\(id.uuidString)|0")?.action, .show)
        XCTAssertNil(FinderRequest("upload|\(id.uuidString)|0"))
        XCTAssertNil(FinderRequest("show|not-a-uuid|0"))
        XCTAssertNil(FinderRequest("show|\(id.uuidString)|-1"))
        XCTAssertNil(FinderRequest("show|\(id.uuidString)"))
    }

    func testPingAndPongAreDistinctAppNotifications() {
        XCTAssertNotEqual(FinderRequest.ping, FinderRequest.pong)
        for name in [FinderRequest.ping, FinderRequest.pong] {
            XCTAssertTrue(name.rawValue.hasPrefix("com.getaktar.mac."))
            XCTAssertNotEqual(name, FinderRequest.notification)
            XCTAssertNotEqual(name, FinderRequest.indexChanged)
        }
    }

    func testWidgetLinks() {
        XCTAssertEqual(WidgetSnapshot.link(.paste, token: "abc")?.absoluteString, "aktar://widget/paste?token=abc")
        XCTAssertEqual(WidgetSnapshot.showLink(id: "X")?.absoluteString, "aktar://widget/show?id=X")
        XCTAssertNil(WidgetSnapshot.thumbnailURL("../A.png"))
        XCTAssertNil(WidgetSnapshot.thumbnailURL(".hidden"))
    }
}
