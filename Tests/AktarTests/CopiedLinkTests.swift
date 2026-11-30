import XCTest

/// Which of an upload's links is copied (docs/copied-link.md).
final class CopiedLinkTests: XCTestCase {
    private let page = URL(string: "https://f.example.com/2026/a.png.html")!
    private let short = URL(string: "https://s.example.com/x")!
    private let file = URL(string: "https://f.example.com/2026/a.png")!

    func testBestKeepsWhatAktarAlwaysCopied() {
        let chosen = CopiedLink.best.choose(link: page, shortURL: short, fileURL: file)
        XCTAssertEqual(chosen.link, page)
        XCTAssertEqual(chosen.shortURL, short)
        XCTAssertEqual(chosen.fileURL, file)
    }

    func testPageDropsTheShortLink() {
        let chosen = CopiedLink.page.choose(link: page, shortURL: short, fileURL: file)
        XCTAssertEqual(chosen.link, page)
        XCTAssertNil(chosen.shortURL)
        XCTAssertEqual(chosen.fileURL, file)
        // No page: the file's link, still not shortened.
        let noPage = CopiedLink.page.choose(link: file, shortURL: short, fileURL: nil)
        XCTAssertEqual(noPage.link, file)
        XCTAssertNil(noPage.shortURL)
    }

    func testFileIsTheFilesOwnLink() {
        let chosen = CopiedLink.file.choose(link: page, shortURL: short, fileURL: file)
        XCTAssertEqual(chosen.link, file)
        XCTAssertNil(chosen.shortURL)
        XCTAssertNil(chosen.fileURL)
        XCTAssertEqual(CopiedLink.file.choose(link: file, shortURL: nil, fileURL: nil).link, file)
    }

    func testOnlyBestShortens() {
        XCTAssertTrue(CopiedLink.best.shortens)
        XCTAssertFalse(CopiedLink.page.shortens)
        XCTAssertFalse(CopiedLink.file.shortens)
    }

    func testFormattedTextUsesTheChoice() {
        let text = OutputFormatter.format(publicURL: file, shortURL: nil, mode: .markdown, filename: "notes.txt")
        XCTAssertEqual(text, "[notes.txt](\(file.absoluteString))")
    }

    func testShiftChoiceSetting() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: CopiedLink.shiftDefaultsKey)
        defer { defaults.set(saved, forKey: CopiedLink.shiftDefaultsKey) }
        defaults.removeObject(forKey: CopiedLink.shiftDefaultsKey)
        XCTAssertEqual(CopiedLink.shiftChoice, .file)
        defaults.set("page", forKey: CopiedLink.shiftDefaultsKey)
        XCTAssertEqual(CopiedLink.shiftChoice, .page)
        defaults.set("best", forKey: CopiedLink.shiftDefaultsKey)
        XCTAssertNil(CopiedLink.shiftChoice)
        defaults.set("someday", forKey: CopiedLink.shiftDefaultsKey)
        XCTAssertNil(CopiedLink.shiftChoice)
    }

    func testDestinationReadsAndWritesIt() throws {
        var config = DestinationConfig(
            name: "N", preset: .minIO, endpoint: "https://e.example.com", region: "", bucket: "b",
            publicBaseURL: "https://p.example.com", objectPathTemplate: "{uuid}.{ext}", forcePathStyle: false, isDefault: false
        )
        config.copiedLink = .file
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(DestinationConfig.self, from: data).copiedLink, .file)
        // A choice a newer version added reads as the default.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["copiedLink"] = "embed"
        let newer = try JSONSerialization.data(withJSONObject: object)
        XCTAssertNil(try JSONDecoder().decode(DestinationConfig.self, from: newer).copiedLink)
    }
}
