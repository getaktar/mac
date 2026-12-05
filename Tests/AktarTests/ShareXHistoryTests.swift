import SQLite3
import XCTest

/// ShareX's history on the Mac (docs/custom-uploaders.md, "ShareX history
/// on the Mac").
final class ShareXHistoryTests: XCTestCase {
    private func destination(_ base: String) -> DestinationConfig {
        DestinationConfig(name: "S3", preset: .amazonS3, endpoint: "https://s3.amazonaws.com", region: "us-east-1", bucket: "b", publicBaseURL: base, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false)
    }

    private func uploader() -> DestinationConfig {
        DestinationConfig(name: "ShareX: catbox", preset: .customHTTP, endpoint: "https://catbox.moe/user/api.php", region: "", bucket: "", publicBaseURL: "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false, httpUploader: HTTPUploader())
    }

    func testJSONWithoutBrackets() throws {
        let json = #"{"FileName":"a b.png","DateTime":"2024-03-01T10:20:30.1234567+01:00","Host":"Amazon S3","URL":"https://cdn.example.com/x/a%20b.png"},{"FileName":"c.png","DateTime":"2024-03-02T10:20:30","Host":"Imgur","URL":"https://i.imgur.com/c.png"},"#
        let entries = try ShareXHistory.json(Data(json.utf8))
        XCTAssertEqual(entries.count, 2)
        XCTAssertNotNil(entries[0].date)
        XCTAssertNotNil(entries[1].date)

        let (matches, skipped) = ShareXHistory.match(entries, destinations: [destination("https://cdn.example.com/x/")])
        XCTAssertEqual(matches.map(\.key), ["a b.png"])
        XCTAssertEqual(skipped, 1)
    }

    func testObjectKeyRules() {
        func key(_ url: String, _ base: String) -> String? { ShareXHistory.objectKey(URLComponents(string: url)!, base: base) }
        XCTAssertEqual(key("https://a.com/p/q.png", "https://a.com/p"), "q.png")
        XCTAssertNil(key("http://a.com/p/q.png", "https://a.com/p"))
        XCTAssertNil(key("https://a.com:8443/p/q.png", "https://a.com/p"))
        XCTAssertNil(key("https://a.com/pq/r.png", "https://a.com/p"))
        XCTAssertEqual(key("https://A.com/2024/03/q.png", "https://a.com"), "2024/03/q.png")
    }

    func testCustomUploaderEntries() throws {
        let entries = [
            ShareXHistory.Entry(fileName: "a.png", date: nil, url: "https://files.catbox.moe/abc123.png", thumbnailURL: nil, deletionURL: nil, host: "Custom image uploader: catbox"),
            ShareXHistory.Entry(fileName: "b.png", date: nil, url: "https://catbox.moe/x.png", thumbnailURL: nil, deletionURL: "https://catbox.moe/d", host: "Other"),
            ShareXHistory.Entry(fileName: "c.png", date: nil, url: "https://elsewhere.com/c.png", thumbnailURL: nil, deletionURL: nil, host: "Custom image uploader: zipline"),
        ]
        let (matches, skipped) = ShareXHistory.match(entries, destinations: [uploader()])
        XCTAssertEqual(matches.map(\.key), ["abc123.png", "x.png"])
        XCTAssertEqual(matches[1].entry.deletionURL, "https://catbox.moe/d")
        XCTAssertEqual(skipped, 1)
    }

    func testSQLite() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("History.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path, &db), SQLITE_OK)
        let sql = """
        CREATE TABLE History (Id INTEGER PRIMARY KEY, FileName TEXT, FilePath TEXT, DateTime TEXT, Type TEXT, Host TEXT, URL TEXT, ThumbnailURL TEXT, DeletionURL TEXT, ShortenedURL TEXT, Tags TEXT);
        INSERT INTO History (FileName, DateTime, Host, URL, DeletionURL) VALUES ('q.png', '2025-01-02T03:04:05.0000000Z', 'Amazon S3', 'https://cdn.example.com/q.png', '');
        INSERT INTO History (FileName, DateTime, Host, URL) VALUES ('none', '2025-01-02T03:04:05Z', 'x', NULL);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let entries = try ShareXHistory.read(fileAt: file)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].fileName, "q.png")
        XCTAssertNil(entries[0].deletionURL)
        XCTAssertEqual(entries[0].date, Date(timeIntervalSince1970: 1_735_787_045))
    }

    func testNotHistory() {
        XCTAssertThrowsError(try ShareXHistory.json(Data("{oops".utf8)))
    }
}
