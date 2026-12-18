import SQLite3
import UniformTypeIdentifiers
import XCTest

/// Import from Zipline, XBackBone and chibisafe (docs/aktar-edge.md, N4)
/// against docs/edge/import-vectors.json: listings, old URLs with the
/// pinned path encoding, short links, redirect maps; the resumable import,
/// the redirects and counts sent to Edge, XBackBone's SQLite file, the
/// service's requests, Add <old host> to Edge and `edge.hosts`.
@MainActor
final class EdgeImportTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "import-vectors", withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func section(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(try vectors()[name] as? [String: Any])
    }

    /// An item as the vectors' `expected.items` have it (only the keys they list).
    private static func object(_ item: ImportItem, keys: [String]) -> [String: Any] {
        var object: [String: Any] = [:]
        for key in keys {
            switch key {
            case "sourceId": object[key] = item.sourceId
            case "fileName": object[key] = item.fileName
            case "size": object[key] = item.size.map { NSNumber(value: $0) } ?? NSNull()
            case "contentType": object[key] = item.contentType ?? NSNull()
            case "createdAt": object[key] = item.createdAt.map { NSNumber(value: $0) } ?? NSNull()
            case "views": object[key] = item.views.map { NSNumber(value: $0) } ?? NSNull()
            case "download": object[key] = item.download ?? NSNull()
            case "storagePath": object[key] = item.storagePath ?? NSNull()
            case "published": object[key] = item.published.map { NSNumber(value: $0) } ?? NSNull()
            case "oldURLs": object[key] = item.oldURLs
            default: XCTFail("unknown key \(key)")
            }
        }
        return object
    }

    private static func assertItems(_ items: [ImportItem], _ expected: [[String: Any]], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(items.count, expected.count, file: file, line: line)
        for (item, want) in zip(items, expected) {
            let got = object(item, keys: Array(want.keys))
            XCTAssertEqual(got as NSDictionary, want as NSDictionary, file: file, line: line)
        }
    }

    /// A `get` that answers the vectors' pages by the requested path.
    private final class Pages: @unchecked Sendable {
        let pages: [Any]
        let template: String
        private(set) var asked: [String] = []
        private let lock = NSLock()

        init(pages: [Any], template: String) {
            self.pages = pages
            self.template = template
        }

        func get(_ path: String) throws -> Any? {
            lock.withLock { asked.append(path) }
            for (index, page) in pages.enumerated() where path == template.replacingOccurrences(of: "<n>", with: "\(index + 1)") {
                return page
            }
            // As a server without that route answers (chibisafe v6 to v7's listing).
            throw EdgeImport.NotFound(message: "unexpected \(path)")
        }
    }

    // MARK: - Vectors

    func testZiplineListingAndShortLinks() async throws {
        let zipline = try section("zipline")
        let base = try XCTUnwrap(zipline["base"] as? String)
        let input = try XCTUnwrap(zipline["input"] as? [String: Any])
        let expected = try XCTUnwrap(zipline["expected"] as? [String: Any])
        let requests = try XCTUnwrap(zipline["requests"] as? [String: String])
        XCTAssertEqual(EdgeImport.filesPath(.zipline, page: 3), requests["files"]?.replacingOccurrences(of: "<n>", with: "3"))
        XCTAssertEqual(EdgeImport.ziplineURLsPath, requests["urls"])
        XCTAssertEqual(EdgeImport.authHeader(.zipline), (zipline["auth"] as? [String: String])?["header"])

        let pages = Pages(pages: try XCTUnwrap(input["files"] as? [Any]), template: try XCTUnwrap(requests["files"]))
        var counts: [Int] = []
        let items = try await EdgeImport.listItems(.zipline, base: base, get: { try pages.get($0) }) { counts.append($0) }
        XCTAssertEqual(pages.asked, ["/api/user/files?page=1&perpage=100", "/api/user/files?page=2&perpage=100"])
        XCTAssertEqual(counts, [2, 3])
        Self.assertItems(items, try XCTUnwrap(expected["items"] as? [[String: Any]]))
        for item in items {
            XCTAssertEqual(item.download, base + (requests["raw"] ?? "").replacingOccurrences(of: "<id>", with: item.sourceId))
        }

        let short = EdgeImport.ziplineShortLinks(input["urls"])
        let wantShort = try XCTUnwrap(expected["shortLinks"] as? [[String: Any]])
        XCTAssertEqual(short.shortLinks.count, wantShort.count)
        for (link, want) in zip(short.shortLinks, wantShort) {
            XCTAssertEqual(link.path, want["path"] as? String)
            XCTAssertEqual(link.destination, want["destination"] as? String)
            XCTAssertEqual(link.views, want["views"] as? Int)
        }
        let skipped = try XCTUnwrap(expected["skippedShortLinks"] as? [[String: Any]])
        XCTAssertEqual(short.skipped, skipped.compactMap { $0["path"] as? String })
        XCTAssertEqual(skipped.first?["reason"] as? String, "not https")
    }

    func testChibisafeListing() async throws {
        let chibisafe = try section("chibisafe")
        let base = try XCTUnwrap(chibisafe["base"] as? String)
        let input = try XCTUnwrap(chibisafe["input"] as? [String: Any])
        let expected = try XCTUnwrap(chibisafe["expected"] as? [String: Any])
        let requests = try XCTUnwrap(chibisafe["requests"] as? [String: String])
        XCTAssertEqual(EdgeImport.authHeader(.chibisafe), (chibisafe["auth"] as? [String: String])?["header"])

        let pages = Pages(pages: try XCTUnwrap(input["files"] as? [Any]), template: try XCTUnwrap(requests["files"]))
        let items = try await EdgeImport.listItems(.chibisafe, base: base, get: { try pages.get($0) })
        XCTAssertEqual(try XCTUnwrap(requests["v7Files"]), "/api/v1/files?limit=50&offset=<offset>")
        XCTAssertEqual(pages.asked, [EdgeImport.chibisafeV7Path(offset: 0), "/api/files?page=1&limit=50"],
                       "v7 first, its 404 means v6; count reached: no second page")
        Self.assertItems(items, try XCTUnwrap(expected["items"] as? [[String: Any]]))
        XCTAssertEqual((expected["shortLinks"] as? [Any])?.count, 0)
        // The token goes to the service, never to a CDN host in a file's url.
        XCTAssertFalse(EdgeImport.sendsToken(base: base, to: try XCTUnwrap(items.first?.download)))
        XCTAssertTrue(EdgeImport.sendsToken(base: base, to: base + "/api/files?page=1&limit=50"))
        XCTAssertFalse(EdgeImport.sendsToken(base: base, to: "http://safe.example.com/x"))
    }

    /// A v6 url on an internal host (one label, no dot, not localhost) is
    /// read from the service's own address.
    func testChibisafeInternalURLs() {
        let base = "https://safe.example.com"
        XCTAssertEqual(EdgeImport.chibisafeURL("http://chibisafe_server:8000/a b.png", base: base), "https://safe.example.com/a%20b.png")
        XCTAssertEqual(EdgeImport.chibisafeURL("http://backend/x.png?v=1", base: base), "https://safe.example.com/x.png%3Fv=1", "the whole rest is a path, as for every old URL")
        XCTAssertEqual(EdgeImport.chibisafeURL("http://localhost:8000/x.png", base: base), "http://localhost:8000/x.png")
        XCTAssertEqual(EdgeImport.chibisafeURL("https://cdn.safe.example.com/x.png", base: base), "https://cdn.safe.example.com/x.png")
        XCTAssertFalse(EdgeImport.isInternalHost("http://[::1]:8000/x.png"))
        XCTAssertFalse(EdgeImport.isInternalHost("https://192.168.1.4/x.png"))
        XCTAssertTrue(EdgeImport.isInternalHost("http://user@chibisafe_server/x.png"))
    }

    func testChibisafeV7Listing() async throws {
        let chibisafe = try section("chibisafe")
        let base = try XCTUnwrap(chibisafe["base"] as? String)
        let requests = try XCTUnwrap(chibisafe["requests"] as? [String: String])
        let v7 = try XCTUnwrap(chibisafe["v7"] as? [String: Any])
        let input = try XCTUnwrap(v7["input"] as? [String: Any])
        let expected = try XCTUnwrap(v7["expected"] as? [String: Any])
        let template = try XCTUnwrap(requests["v7Files"])
        let pages = try XCTUnwrap(input["files"] as? [Any])
        let asked = Asked([template.replacingOccurrences(of: "<offset>", with: "0"): pages[0]])
        let items = try await EdgeImport.listItems(.chibisafe, base: base, get: { try asked.get($0) })
        XCTAssertEqual(asked.paths, try XCTUnwrap(expected["requests"] as? [String]))
        Self.assertItems(items, try XCTUnwrap(expected["items"] as? [[String: Any]]))
        XCTAssertTrue(EdgeImport.sendsToken(base: base, to: try XCTUnwrap(items.first?.download)), "the file is on the service itself")
        // The real server sends a null mimeType for .txt and .md: no content
        // type here, the upload takes it from the extension.
        let noType = try XCTUnwrap(items.first { $0.sourceId == "9a03" })
        XCTAssertNil(noType.contentType)
        XCTAssertEqual(noType.createdAt, 1_796_803_200, "milliseconds floor to whole seconds")
        XCTAssertEqual(EdgeImport.parseDate("2026-12-09T08:00:00.999Z"), 1_796_803_200)
    }

    /// v7 pages by offset until `count`, by how many each answer had.
    func testChibisafeV7PagesByOffset() async throws {
        func file(_ n: Int) -> [String: Any] { ["uuid": "u\(n)", "filename": "f\(n).png", "fileMetadata": ["originalFilename": NSNull()]] }
        let asked = Asked([
            EdgeImport.chibisafeV7Path(offset: 0): ["count": 3, "results": [file(1), file(2)]],
            EdgeImport.chibisafeV7Path(offset: 2): ["count": 3, "results": [file(3)]],
        ])
        let items = try await EdgeImport.listItems(.chibisafe, base: "https://safe.example.com", get: { try asked.get($0) })
        XCTAssertEqual(asked.paths, [EdgeImport.chibisafeV7Path(offset: 0), EdgeImport.chibisafeV7Path(offset: 2)])
        XCTAssertEqual(items.map(\.fileName), ["f1.png", "f2.png", "f3.png"])
    }

    /// Answers by path; anything else is a 404.
    private final class Asked: @unchecked Sendable {
        private(set) var paths: [String] = []
        private let answers: [String: Any]
        private let lock = NSLock()

        init(_ answers: [String: Any]) {
            self.answers = answers
        }

        func get(_ path: String) throws -> Any? {
            lock.withLock { paths.append(path) }
            guard let answer = answers[path] else { throw EdgeImport.NotFound(message: path) }
            return answer
        }
    }

    /// chibisafe gets its key in x-api-key only (v7 reads an Authorization
    /// header as OAuth), and a 401 says the key was refused.
    func testChibisafeKeyHeaderAndRefusedKey() async throws {
        RESTStub.shared.reset { _ in .status(401) }
        let client = ServiceClient(service: .chibisafe, base: "https://safe.example.com", token: "key", session: RESTStub.session())
        do {
            _ = try await client.json(EdgeImport.chibisafeV7Path(offset: 0))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "chibisafe refused the API token.")
        }
        let request = try XCTUnwrap(RESTStub.shared.requests.first)
        XCTAssertEqual(request.header("x-api-key"), "key")
        XCTAssertNil(request.header("Authorization"))
    }

    /// Import targets leave out S3 destinations without a public address.
    func testImportTargetsNeedAPublicAddressOnS3() {
        var r2 = DestinationConfig(name: "R2", preset: .cloudflareR2, accountID: "acc", endpoint: "https://acc.r2.cloudflarestorage.com", region: "auto",
                                   bucket: "aktar", publicBaseURL: "https://files.example.com", objectPathTemplate: "{short}.{ext}",
                                   forcePathStyle: false, isDefault: true)
        XCTAssertTrue(EdgeImport.isTarget(r2))
        r2.publicBaseURL = ""
        XCTAssertFalse(EdgeImport.isTarget(r2))
        let webdav = DestinationConfig(name: "DAV", preset: .webdav, endpoint: "https://dav.example.com", region: "", bucket: "",
                                       publicBaseURL: "https://dav.example.com", objectPathTemplate: "{filename}", forcePathStyle: false, isDefault: false)
        XCTAssertTrue(EdgeImport.isTarget(webdav))
    }

    /// Imported files always upload and get their own record, whatever
    /// Reuse Links for Duplicate Files says; other uploads follow it.
    func testImportsNeverReuseDuplicateLinks() {
        XCTAssertFalse(EdgeImport.reusesDuplicate(setting: true, imported: true))
        XCTAssertFalse(EdgeImport.reusesDuplicate(setting: false, imported: true))
        XCTAssertTrue(EdgeImport.reusesDuplicate(setting: true, imported: false))
        XCTAssertFalse(EdgeImport.reusesDuplicate(setting: false, imported: false))
    }

    /// After Cancel (or an error) the sheet says the import stopped, not
    /// that it's still importing.
    func testProgressHeading() {
        XCTAssertEqual(EdgeImport.progressHeading(target: "R2", running: true, stopped: false), "Importing to R2\u{2026}")
        XCTAssertEqual(EdgeImport.progressHeading(target: "R2", running: false, stopped: true), "Import to R2 stopped")
        XCTAssertEqual(EdgeImport.progressHeading(target: "R2", running: false, stopped: false), "Import to R2 finished")
    }

    /// Each count of the summary (and the skipped short links) picks its own
    /// singular or plural, read from the app's compiled String Catalog.
    func testImportCountsUseSingularAndPlural() throws {
        let app = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Aktar.app")
        guard let bundle = Bundle(url: app) else { throw XCTSkip("No Aktar.app next to the tests.") }
        func text(_ language: String, _ key: String, _ counts: CVarArg...) throws -> String {
            let lproj = try XCTUnwrap(bundle.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
            return String(format: lproj.localizedString(forKey: key, value: nil, table: nil), locale: Locale(identifier: language), arguments: counts)
        }
        let summary = "Imported %lld files, %lld failed, %lld short links."
        XCTAssertEqual(try text("en", summary, 1, 0, 1), "Imported 1 file, 0 failed, 1 short link.")
        XCTAssertEqual(try text("en", summary, 2, 1, 3), "Imported 2 files, 1 failed, 3 short links.")
        XCTAssertEqual(try text("de", summary, 1, 0, 1), "1 Datei importiert, 0 fehlgeschlagen, 1 Kurzlink.")
        XCTAssertEqual(try text("ru", summary, 5, 0, 2), "Импортировано 5 файлов, 0 с ошибкой, 2 короткие ссылки.")
        XCTAssertEqual(try text("tr", summary, 1, 0, 1), "1 dosya içe aktarıldı, 0 başarısız, 1 kısa bağlantı.")
        let noShort = "Imported %lld files, %lld failed."
        XCTAssertEqual(try text("en", noShort, 1, 0), "Imported 1 file, 0 failed.")
        XCTAssertEqual(try text("en", noShort, 3, 1), "Imported 3 files, 1 failed.")
        XCTAssertEqual(try text("pl", noShort, 5, 2), "Zaimportowano 5 plików, 2 nieudane.")
        let progress = "Imported %lld of %lld files"
        XCTAssertEqual(try text("en", progress, 1, 1), "Imported 1 of 1 file")
        XCTAssertEqual(try text("en", progress, 1, 3), "Imported 1 of 3 files")
        XCTAssertEqual(try text("ru", progress, 2, 5), "Импортировано 2 из 5 файлов")
        let already = "%lld were already imported."
        XCTAssertEqual(try text("en", already, 1), "1 was already imported.")
        XCTAssertEqual(try text("en", already, 4), "4 were already imported.")
        XCTAssertEqual(try text("ru", already, 5), "5 файлов уже были импортированы.")
        XCTAssertEqual(try text("tr", already, 2), "2 dosya zaten içe aktarılmıştı.")
        let skipped = "%lld short links aren\u{2019}t https addresses and were skipped."
        XCTAssertEqual(try text("en", skipped, 1), "1 short link isn\u{2019}t an https address and was skipped.")
        XCTAssertEqual(try text("en", skipped, 4), "4 short links aren\u{2019}t https addresses and were skipped.")
    }

    func testXBackBoneRows() throws {
        let xbackbone = try section("xbackbone")
        let base = try XCTUnwrap(xbackbone["base"] as? String)
        XCTAssertEqual(xbackbone["database"] as? String, EdgeImport.xbackboneDatabase)
        XCTAssertEqual(xbackbone["storage"] as? String, EdgeImport.xbackboneStorage + "/")
        XCTAssertEqual(xbackbone["query"] as? String, EdgeImport.xbackboneQuery)
        let rows = try XCTUnwrap((xbackbone["input"] as? [String: Any])?["rows"] as? [[String: Any]])
        let expected = try XCTUnwrap(xbackbone["expected"] as? [String: Any])
        Self.assertItems(EdgeImport.xbackboneItems(rows, base: base), try XCTUnwrap(expected["items"] as? [[String: Any]]))
    }

    /// The save panel keeps the names as they are: no ".txt" added.
    func testRedirectMapFileNames() {
        XCTAssertEqual(EdgeImport.MapFormat.csv.fileName, "redirects.csv")
        XCTAssertEqual(EdgeImport.MapFormat.redirects.fileName, "_redirects")
        XCTAssertEqual(EdgeImport.MapFormat.nginx.fileName, "redirects.nginx.conf")
        XCTAssertEqual(EdgeImport.MapFormat.csv.savePanelTypes, [.commaSeparatedText])
        XCTAssertEqual(EdgeImport.MapFormat.redirects.savePanelTypes, [])
        XCTAssertEqual(EdgeImport.MapFormat.nginx.savePanelTypes, [])
    }

    func testRedirectMaps() throws {
        let map = try section("redirectMap")
        let entries = try XCTUnwrap(map["input"] as? [[String: String]]).map { EdgeImport.RedirectEntry(old: $0["old"]!, new: $0["new"]!) }
        XCTAssertEqual(EdgeImport.redirectMap(entries, format: .csv), map["csv"] as? String)
        XCTAssertEqual(EdgeImport.redirectMap(entries, format: .redirects), map["redirects"] as? String)
        XCTAssertEqual(EdgeImport.redirectMap(entries, format: .nginx), map["nginx"] as? String)
        XCTAssertEqual(EdgeImport.MapFormat.redirects.fileName, "_redirects")
    }

    func testPathEncodingAndAddresses() throws {
        XCTAssertTrue((try vectors()["pathEncoding"] as? String)?.contains("uppercase hex") == true)
        XCTAssertEqual(EdgeImport.encodePath("/u/report#1.pdf"), "/u/report%231.pdf")
        XCTAssertEqual(EdgeImport.encodePath("/çay?\"<>`{}% x"), "/%C3%A7ay%3F%22%3C%3E%60%7B%7D%25%20x")
        XCTAssertEqual(EdgeImport.encodePath("/a-b_c.~!$&'()*+,;=:@[]|^/"), "/a-b_c.~!$&'()*+,;=:@[]|^/")
        XCTAssertEqual(EdgeImport.encodeOldURL("https://cdn.example.com/x9 y.zip"), "https://cdn.example.com/x9%20y.zip")
        XCTAssertNil(EdgeImport.encodeOldURL("ftp://x/y"))
        XCTAssertEqual(EdgeImport.path(ofOldURL: "https://zip.example.com/go/docs"), "/go/docs")
        XCTAssertEqual(EdgeImport.path(ofOldURL: "https://zip.example.com"), "/")

        XCTAssertEqual(EdgeImport.normalizeBase(" Zip.Example.com/ "), "https://zip.example.com")
        XCTAssertEqual(EdgeImport.normalizeBase("http://LOCAL:3000/zipline/?x=1"), "http://local:3000/zipline")
        XCTAssertNil(EdgeImport.normalizeBase(""))
        XCTAssertNil(EdgeImport.normalizeBase("ftp://x.example.com"))
        XCTAssertTrue(EdgeImport.isCleartext("http://local:3000"))

        XCTAssertEqual(EdgeImport.parseDate("2023-01-02 03:04:05"), 1672628645, "XBackBone's dates are UTC")
        XCTAssertEqual(EdgeImport.parseDate("2025-03-04T10:20:30Z"), 1741083630)
        XCTAssertNil(EdgeImport.parseDate("yesterday"))
        XCTAssertEqual(EdgeImport.safeFileName("../a/b"), ".._a_b")
        XCTAssertEqual(EdgeImport.safeFileName(".."), "file")
    }

    // MARK: - XBackBone's export

    private func makeExport() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xbb-\(UUID().uuidString)", isDirectory: true)
        let databaseFolder = folder.appendingPathComponent("resources/database", isDirectory: true)
        try FileManager.default.createDirectory(at: databaseFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("storage/a1b2c3", isDirectory: true), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: folder.appendingPathComponent("storage/a1b2c3/5f8a2b.png"))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseFolder.appendingPathComponent("xbackbone.db").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT, user_code TEXT);
        CREATE TABLE uploads (id INTEGER PRIMARY KEY, user_id INTEGER, code TEXT, filename TEXT, storage_path TEXT, published INTEGER, created_at TIMESTAMP);
        INSERT INTO users VALUES (1, 'me', 'a1b2c3');
        INSERT INTO uploads VALUES (1, 1, '5f8a2b', 'diagram final.png', 'a1b2c3/5f8a2b.png', 1, '2023-01-02 03:04:05');
        INSERT INTO uploads VALUES (2, 1, '9e7d', 'notes', 'a1b2c3/9e7d', 0, '2023-02-03 00:00:00');
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testXBackBoneExportFolder() throws {
        let xbackbone = try section("xbackbone")
        let base = try XCTUnwrap(xbackbone["base"] as? String)
        let expected = try XCTUnwrap((xbackbone["expected"] as? [String: Any])?["items"] as? [[String: Any]])
        let folder = try makeExport()
        let database = folder.appendingPathComponent(EdgeImport.xbackboneDatabase)
        let before = try Data(contentsOf: database)

        let items = try EdgeImport.xbackboneItems(folder: folder, base: base)
        Self.assertItems(items, expected)
        XCTAssertEqual(try Data(contentsOf: database), before, "read only")

        let file = try XCTUnwrap(EdgeImport.xbackboneFile(items[0], folder: folder))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "png")
        var escaping = items[0]
        escaping.storagePath = "../resources/database/xbackbone.db"
        XCTAssertNil(EdgeImport.xbackboneFile(escaping, folder: folder))

        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("xbb-empty-\(UUID().uuidString)")
        XCTAssertThrowsError(try EdgeImport.xbackboneItems(folder: empty, base: base)) { error in
            XCTAssertEqual(error as? EdgeImport.XBackBoneError, .notExport)
        }
    }

    // MARK: - The import

    private static func item(_ id: String, views: Int? = nil, createdAt: Int64? = 1_700_000_000) -> ImportItem {
        ImportItem(sourceId: id, fileName: "\(id).png", createdAt: createdAt, views: views, download: "https://zip.example.com/api/user/files/\(id)/raw",
                   oldURLs: ["https://zip.example.com/u/\(id).png", "https://zip.example.com/raw/\(id).png"])
    }

    struct Boom: LocalizedError {
        var errorDescription: String? { "boom" }
    }

    func testRunSkipsDoneIdsAndGoesOnAfterAFailure() async throws {
        let items = ["a", "b", "c", "d"].map { Self.item($0, createdAt: 1_741_083_630) }
        var state = ImportState(service: .zipline, base: "https://zip.example.com", targetId: "T")
        state.done["a"] = "https://files.example.com/a.png"
        state.keys["a"] = "a.png"
        var transferred: [String] = []
        var dates: [Int64?] = []
        var saved: [ImportState] = []
        var reports: [EdgeImport.Progress] = []
        let result = await EdgeImport.run(items: items, state: state, transfer: { item in
            transferred.append(item.sourceId)
            dates.append(item.createdAt)
            if item.sourceId == "c" { throw Boom() }
            return EdgeImport.Uploaded(link: "https://files.example.com/\(item.sourceId).png", key: "2026/\(item.sourceId).png")
        }, saveState: { saved.append($0) }, report: { reports.append($0) })

        XCTAssertEqual(transferred, ["b", "c", "d"], "done ids are skipped")
        XCTAssertEqual(dates, [1_741_083_630, 1_741_083_630, 1_741_083_630], "the service's createdAt goes along")
        XCTAssertEqual(result.progress, EdgeImport.Progress(imported: 2, failed: 1, total: 3, alreadyImported: 1), "only this run's files")
        XCTAssertEqual(result.failures, [EdgeImport.Failure(sourceId: "c", fileName: "c.png", message: "boom")])
        XCTAssertFalse(result.cancelled)
        XCTAssertEqual(result.state.done["d"], "https://files.example.com/d.png")
        XCTAssertEqual(result.state.keys["b"], "2026/b.png")
        XCTAssertNil(result.state.done["c"])
        XCTAssertEqual(saved.count, 2, "saved after each file done")
        XCTAssertEqual(reports.first, EdgeImport.Progress(imported: 0, failed: 0, total: 3, alreadyImported: 1))
        XCTAssertEqual(reports.last, result.progress)
    }

    /// Importing the same address again: a done id whose record is still in
    /// the target's history is skipped and counted as already imported; one
    /// whose record was deleted is imported again and its entries replaced.
    func testSecondRunSkipsFilesStillInHistoryAndReimportsDeletedOnes() async throws {
        let items = ["a", "b", "c"].map { Self.item($0) }
        var state = ImportState(service: .chibisafe, base: "https://safe.example.com", targetId: "T")
        for id in ["a", "b", "c"] {
            state.done[id] = "https://files.example.com/old/\(id).png"
            state.keys[id] = "old/\(id).png"
        }
        state.counted = ["a", "b"]
        var asked: [String] = []
        var transferred: [String] = []
        let result = await EdgeImport.run(items: items, state: state, inHistory: { key in
            asked.append(key)
            return key != "old/b.png"
        }, transfer: { item in
            transferred.append(item.sourceId)
            return EdgeImport.Uploaded(link: "https://files.example.com/new/\(item.sourceId).png", key: "new/\(item.sourceId).png")
        }, saveState: { _ in })
        XCTAssertEqual(Set(asked), ["old/a.png", "old/b.png", "old/c.png"])
        XCTAssertEqual(transferred, ["b"], "only the file whose record was deleted")
        XCTAssertEqual(result.state.done["b"], "https://files.example.com/new/b.png")
        XCTAssertEqual(result.state.keys["b"], "new/b.png")
        XCTAssertEqual(result.state.done["a"], "https://files.example.com/old/a.png")
        XCTAssertEqual(result.state.counted, ["a", "b"], "counts stay once per id")
        XCTAssertEqual(result.progress, EdgeImport.Progress(imported: 1, failed: 0, total: 1, alreadyImported: 2))
        let summary = EdgeImport.summaryText(result.progress, shortLinks: nil)
        XCTAssertTrue(summary.hasPrefix("Imported 1 file"), summary)
        XCTAssertTrue(summary.hasSuffix(", 0 failed. 2 were already imported."), summary)

        // A deleted record whose file fails again gets no redirect to the old link.
        let failed = await EdgeImport.run(items: items, state: state, inHistory: { $0 != "old/c.png" }, transfer: { _ in throw Boom() }, saveState: { _ in })
        XCTAssertNil(failed.state.done["c"])
        XCTAssertNil(failed.state.keys["c"])
        XCTAssertEqual(failed.progress, EdgeImport.Progress(imported: 0, failed: 1, total: 1, alreadyImported: 2))
        XCTAssertFalse(EdgeImport.redirectEntries(base: "https://safe.example.com", items: items, done: failed.state.done, shortLinks: [])
            .contains { $0.new.hasSuffix("/c.png") })
    }

    /// A re-run that finds everything already imported: no "0 of 0"
    /// progress, nothing transferred, and the summary says so.
    func testRunWithEverythingAlreadyImportedGoesStraightToTheSummary() async throws {
        let items = ["a", "b"].map { Self.item($0) }
        var state = ImportState(service: .chibisafe, base: "https://safe.example.com", targetId: "T")
        for id in ["a", "b"] {
            state.done[id] = "https://files.example.com/\(id).png"
            state.keys[id] = "\(id).png"
        }
        var reports: [EdgeImport.Progress] = []
        let result = await EdgeImport.run(items: items, state: state, transfer: { _ in
            XCTFail("nothing to transfer")
            throw Boom()
        }, saveState: { _ in }, report: { reports.append($0) })
        XCTAssertTrue(reports.isEmpty, "no progress line")
        XCTAssertEqual(result.progress, EdgeImport.Progress(imported: 0, failed: 0, total: 0, alreadyImported: 2))
        XCTAssertEqual(EdgeImport.summaryText(result.progress, shortLinks: nil), "Imported 0 files, 0 failed. 2 were already imported.")
    }

    func testCancelStopsBeforeTheNextFile() async throws {
        let items = ["a", "b", "c"].map { Self.item($0) }
        var cancelled = false
        var transferred: [String] = []
        let result = await EdgeImport.run(items: items, state: ImportState(service: .chibisafe, base: "https://safe.example.com", targetId: "T"), transfer: { item in
            transferred.append(item.sourceId)
            cancelled = true
            return EdgeImport.Uploaded(link: "https://files.example.com/\(item.sourceId)", key: item.sourceId)
        }, saveState: { _ in }, isCancelled: { cancelled })
        XCTAssertEqual(transferred, ["a"])
        XCTAssertTrue(result.cancelled)
        XCTAssertEqual(result.progress, EdgeImport.Progress(imported: 1, failed: 0, total: 3))

        // A file cut short by Cancel isn't a failure.
        cancelled = false
        let stopped = await EdgeImport.run(items: items, state: ImportState(service: .chibisafe, base: "https://safe.example.com", targetId: "T"), transfer: { _ in
            cancelled = true
            throw CancellationError()
        }, saveState: { _ in }, isCancelled: { cancelled })
        XCTAssertTrue(stopped.cancelled)
        XCTAssertEqual(stopped.progress.failed, 0)
        XCTAssertTrue(stopped.failures.isEmpty)
    }

    func testStateFile() throws {
        // SHA-256 of "https://zip.example.com\nT1".
        XCTAssertEqual(ImportState.fileName(service: .zipline, base: "https://zip.example.com", targetId: "T1"),
                       "import-zipline-fbf529a1c357bbd0.json")
        XCTAssertEqual(ImportState.fileName(service: .zipline, base: "https://ZIP.example.com", targetId: "T1"),
                       ImportState.fileName(service: .zipline, base: "https://zip.example.com", targetId: "T1"))
        XCTAssertNotEqual(ImportState.fileName(service: .zipline, base: "https://zip.example.com", targetId: "T1"),
                          ImportState.fileName(service: .zipline, base: "https://zip.example.com", targetId: "T2"))

        var state = ImportState(service: .zipline, base: "https://zip.example.com", targetId: "T1")
        state.done = ["a": "https://files.example.com/a.png"]
        state.keys = ["a": "a.png"]
        state.counted = ["a"]
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: state.encoded()) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["service", "base", "targetId", "done", "keys", "counted"])
        XCTAssertEqual(ImportState.decode(state.encoded()), state)
        // Kept after an import finishes: marked so the sheet doesn't call it stopped.
        var finished = state
        finished.finished = true
        XCTAssertEqual(try XCTUnwrap(JSONSerialization.jsonObject(with: finished.encoded()) as? [String: Any])["finished"] as? Bool, true)
        XCTAssertEqual(ImportState.decode(finished.encoded()), finished)
        XCTAssertNil(ImportState.decode(Data(#"{"service":"other","base":"x","targetId":"t"}"#.utf8)))
        let older = try XCTUnwrap(ImportState.decode(Data(#"{"service":"chibisafe","base":"https://s.example.com","targetId":"T","done":{"x":"https://n/x","y":3}}"#.utf8)))
        XCTAssertEqual(older.done, ["x": "https://n/x"])
        XCTAssertEqual(older.counted, [])

        XCTAssertEqual(ImportState.resume(state, service: .zipline, base: "https://zip.example.com", targetId: "T1"), state)
        XCTAssertTrue(ImportState.resume(state, service: .zipline, base: "https://zip.example.com", targetId: "T2").done.isEmpty, "another target starts over")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ImportStateStore(folder: folder)
        store.save(state)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(ImportState.fileName(service: .zipline, base: state.base, targetId: "T1")).path))
        XCTAssertEqual(store.load(service: .zipline, base: state.base, targetId: "T1"), state)
        XCTAssertNil(store.load(service: .zipline, base: state.base, targetId: "T2"))
        store.clear(service: .zipline, base: state.base, targetId: "T1")
        XCTAssertNil(store.load(service: .zipline, base: state.base, targetId: "T1"))
    }

    /// Importing the same address into A, then B, then A again: each
    /// target keeps its own state, so the second run into A skips what A
    /// already has and B's run doesn't wipe it.
    func testOneStatePerAddressAndTarget() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ImportStateStore(folder: folder)
        let base = "https://safe.example.com"
        let items = [Self.item("one"), Self.item("two")]
        func importInto(_ target: String) async -> (uploaded: [String], state: ImportState) {
            var uploaded: [String] = []
            let state = ImportState.resume(store.load(service: .chibisafe, base: base, targetId: target), service: .chibisafe, base: base, targetId: target)
            let result = await EdgeImport.run(items: items, state: state, inHistory: { _ in true }, transfer: { item in
                uploaded.append(item.sourceId)
                return EdgeImport.Uploaded(link: "https://\(target).example.com/\(item.sourceId)", key: "\(target)/\(item.sourceId)")
            }, saveState: { store.save($0) }, isCancelled: { false })
            var finished = result.state
            finished.finished = true
            store.save(finished)
            return (uploaded, finished)
        }

        let firstA = await importInto("A")
        XCTAssertEqual(firstA.uploaded, ["one", "two"])
        let intoB = await importInto("B")
        XCTAssertEqual(intoB.uploaded, ["one", "two"], "another target starts from nothing")
        let againA = await importInto("A")
        XCTAssertEqual(againA.uploaded, [], "A's state survived the import into B")
        XCTAssertEqual(againA.state.done, firstA.state.done)
        XCTAssertEqual(store.load(service: .chibisafe, base: base, targetId: "B")?.done["one"], "https://B.example.com/one")
    }

    /// The "stopped before it was done" note looks at the chosen target's state.
    func testUnfinishedIsPerTarget() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ImportStateStore(folder: folder)
        let base = "https://safe.example.com"
        let a = UUID(), b = UUID()
        var stopped = ImportState(service: .chibisafe, base: base, targetId: a.uuidString)
        stopped.done = ["one": "https://a.example.com/one"]
        store.save(stopped)
        var finished = ImportState(service: .chibisafe, base: base, targetId: b.uuidString)
        finished.done = ["one": "https://b.example.com/one"]
        finished.finished = true
        store.save(finished)

        XCTAssertTrue(store.hasUnfinished(service: .chibisafe, base: base, targetId: a.uuidString))
        XCTAssertFalse(store.hasUnfinished(service: .chibisafe, base: base, targetId: b.uuidString), "B's import finished")
        XCTAssertFalse(store.hasUnfinished(service: .chibisafe, base: base, targetId: UUID().uuidString))
    }

    // MARK: - Old links and counts

    /// A short link to an imported file's old URL is matched before the
    /// https check, also when it's written with http://; the ones still not
    /// https after that are skipped and counted.
    func testShortLinksMatchedBeforeTheHTTPSCheck() {
        let base = "https://zip.example.com"
        let items = [Self.item("Kq3x9")]
        let done = ["Kq3x9": "https://files.example.com/2026/Kq3x9.png"]
        let json: [[String: Any]] = [
            ["code": "abc", "destination": "http://zip.example.com/u/Kq3x9.png", "views": 3],
            ["vanity": "plain", "destination": "http://example.com/page"],
            ["code": "ok", "destination": "https://example.com/docs"],
        ]
        let all = EdgeImport.ziplineAllShortLinks(json)
        XCTAssertEqual(all.map(\.path), ["/go/abc", "/go/plain", "/go/ok"])
        let result = EdgeImport.redirects(base: base, items: items, done: done, shortLinks: all)
        XCTAssertEqual(result.shortLinks, 2)
        XCTAssertEqual(result.skippedShortLinks, 1)
        XCTAssertTrue(result.entries.contains(.init(old: "https://zip.example.com/go/abc", new: "https://files.example.com/2026/Kq3x9.png")))
        XCTAssertTrue(result.entries.contains(.init(old: "https://zip.example.com/go/ok", new: "https://example.com/docs")))
        XCTAssertFalse(result.entries.contains { $0.old.hasSuffix("/go/plain") })
    }

    func testRedirectEntriesAndShortLinks() throws {
        let base = "https://zip.example.com"
        let items = [Self.item("Kq3x9"), Self.item("gone")]
        let done = ["Kq3x9": "https://files.example.com/2026/Kq3x9.png"]
        let short = [ImportShortLink(path: "/go/abc", destination: "https://zip.example.com/u/Kq3x9.png", views: 7),
                     ImportShortLink(path: "/go/docs", destination: "https://example.com/docs?a=1,2", views: 2)]
        let entries = EdgeImport.redirectEntries(base: base, items: items, done: done, shortLinks: short)
        XCTAssertEqual(entries, [
            .init(old: "https://zip.example.com/u/Kq3x9.png", new: "https://files.example.com/2026/Kq3x9.png"),
            .init(old: "https://zip.example.com/raw/Kq3x9.png", new: "https://files.example.com/2026/Kq3x9.png"),
            .init(old: "https://zip.example.com/go/abc", new: "https://files.example.com/2026/Kq3x9.png"),
            .init(old: "https://zip.example.com/go/docs", new: "https://example.com/docs?a=1,2"),
        ])
        XCTAssertEqual(EdgeImport.oldHosts(entries + [.init(old: "https://CDN.example.com/x", new: "https://n/x")]), ["zip.example.com", "cdn.example.com"])

        let redirects = EdgeImport.edgeRedirects(entries + [.init(old: "https://zip.example.com/u/x", new: "http://insecure/x")], source: .zipline)
        XCTAssertEqual(redirects.count, 4, "the Worker takes https targets only")
        XCTAssertEqual(redirects[0], .init(host: "zip.example.com", path: "/u/Kq3x9.png", target: "https://files.example.com/2026/Kq3x9.png", source: "zipline"))
    }

    func testUnpublishedXBackBoneFilesGetNoRedirects() throws {
        let xbackbone = try section("xbackbone")
        let base = try XCTUnwrap(xbackbone["base"] as? String)
        let rows = try XCTUnwrap((xbackbone["input"] as? [String: Any])?["rows"] as? [[String: Any]])
        let items = EdgeImport.xbackboneItems(rows, base: base)
        XCTAssertEqual(items.map(\.published), [true, false])
        let done = ["5f8a2b": "https://files.example.com/diagram%20final.png", "9e7d": "https://files.example.com/notes"]
        let entries = EdgeImport.redirectEntries(base: base, items: items, done: done, shortLinks: [])
        XCTAssertEqual(entries.map(\.old), items[0].oldURLs, "only the published file")
        XCTAssertFalse(EdgeImport.redirectMap(entries, format: .csv).contains("9e7d"), "left out of the map too")
        XCTAssertTrue(EdgeImport.edgeRedirects(entries, source: .xbackbone).allSatisfy { !$0.path.contains("9e7d") })
    }

    func testSendToEdgeBatchesAndCountsOnce() async throws {
        let items = (0..<6001).map { Self.item("f\($0)", views: $0 == 0 ? 0 : 1) }
        var state = ImportState(service: .zipline, base: "https://zip.example.com", targetId: "T")
        for item in items {
            state.done[item.sourceId] = "https://files.example.com/\(item.sourceId)"
            state.keys[item.sourceId] = "k/\(item.sourceId)"
        }
        let entries = (0..<2500).map { EdgeImport.RedirectEntry(old: "https://zip.example.com/u/\($0)", new: "https://files.example.com/\($0)") }
        var redirectBatches: [Int] = []
        var statBatches: [[EdgeImport.StatItem]] = []
        var saves = 0
        let sent = try await EdgeImport.sendToEdge(entries: entries, items: items, state: state,
                                                   putRedirects: { redirectBatches.append($0.count) },
                                                   importStats: { statBatches.append($0) }, saveState: { _ in saves += 1 })
        XCTAssertEqual(redirectBatches, [1000, 1000, 500])
        XCTAssertEqual(statBatches.map(\.count), [5000, 1000], "views above 0 only")
        XCTAssertEqual(statBatches[0][0].json as NSDictionary, ["key": "k/f1", "views": 1, "downloads": 0] as NSDictionary)
        XCTAssertEqual(saves, 2)
        XCTAssertEqual(sent.redirects, 2500)
        XCTAssertEqual(sent.counted, 6000)
        XCTAssertEqual(sent.state.counted.count, 6000)

        // A second run sends the redirects again and no counts.
        redirectBatches = []
        statBatches = []
        let again = try await EdgeImport.sendToEdge(entries: entries, items: items, state: sent.state,
                                                    putRedirects: { redirectBatches.append($0.count) },
                                                    importStats: { statBatches.append($0) }, saveState: { _ in })
        XCTAssertEqual(redirectBatches, [1000, 1000, 500])
        XCTAssertTrue(statBatches.isEmpty)
        XCTAssertEqual(again.counted, 0)

        // A failing batch stops it; what was counted before stays counted.
        var calls = 0
        do {
            _ = try await EdgeImport.sendToEdge(entries: entries, items: items, state: state, putRedirects: { _ in },
                                                importStats: { _ in calls += 1; if calls == 2 { throw Boom() } }, saveState: { _ in })
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "boom")
        }
    }

    func testSummaryWithAndWithoutEdge() {
        XCTAssertEqual(EdgeImport.summaryText(imported: 120, failed: 3, shortLinks: 14), "Imported 120 files, 3 failed, 14 short links.")
        XCTAssertEqual(EdgeImport.summaryText(imported: 120, failed: 3, shortLinks: nil), "Imported 120 files, 3 failed.")
        XCTAssertEqual(EdgeImport.summaryText(imported: 0, failed: 0, shortLinks: nil, alreadyImported: 5), "Imported 0 files, 0 failed. 5 were already imported.")
        XCTAssertEqual(EdgeImport.summaryText(imported: 2, failed: 0, shortLinks: 3, alreadyImported: 0), "Imported 2 files, 0 failed, 3 short links.")
        XCTAssertEqual(EdgeImport.summaryText(.init(imported: 3, failed: 1, total: 4, alreadyImported: 4), shortLinks: nil), "Imported 3 files, 1 failed. 4 were already imported.")
        XCTAssertTrue(EdgeImport.hasShortLinks(.zipline))
        XCTAssertFalse(EdgeImport.hasShortLinks(.chibisafe))
        XCTAssertFalse(EdgeImport.hasShortLinks(.xbackbone))
        XCTAssertEqual(EdgeImport.pointHostNote("zip.example.com"), "Point zip.example.com at Cloudflare and add it to Edge to keep the old links working.")
        XCTAssertEqual(EdgeImport.progressText(.init(imported: 12, failed: 0, total: 330)), "Imported 12 of 330 files")
        XCTAssertEqual(EdgeImport.progressText(.init(imported: 12, failed: 3, total: 330)), "Imported 12 of 330 files, 3 failed")
    }

    // MARK: - Requests

    func testServiceRequestsAndEdgeCalls() async throws {
        RESTStub.shared.reset { request in
            switch (request.url.host ?? "", request.path) {
            case ("zip.example.com", "/api/user/files"): return .json(["page": [], "pages": 1])
            case ("zip.example.com", "/api/user/files/cm1a/raw"): return .status(200, "file bytes")
            case ("cdn.example.com", _): return .status(200, "cdn bytes")
            case ("zip.example.com", "/api/user/urls"): return .status(401)
            case ("files.example.com", "/_aktar/v1/admin/redirects"): return .json(["saved": 1])
            case ("files.example.com", "/_aktar/v1/admin/stats/import"): return .json(["imported": 1])
            default: return .status(500)
            }
        }
        let client = ServiceClient(service: .zipline, base: "https://zip.example.com", token: " tok ", session: RESTStub.session())
        let page = try await client.json("/api/user/files?page=1&perpage=100") as? [String: Any]
        XCTAssertEqual(page?["pages"] as? Int, 1)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("import-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await client.download("https://zip.example.com/api/user/files/cm1a/raw", to: folder.appendingPathComponent("a"))
        try await client.download("https://cdn.example.com/x y.png", to: folder.appendingPathComponent("b"))
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a"), encoding: .utf8), "file bytes")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("b"), encoding: .utf8), "cdn bytes")
        do {
            _ = try await client.json(EdgeImport.ziplineURLsPath)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Zipline refused the API token.")
        }
        let requests = RESTStub.shared.requests
        XCTAssertEqual(requests.filter { $0.url.host == "zip.example.com" }.map { $0.header("Authorization") }, ["tok", "tok", "tok"])
        XCTAssertNil(requests.first { $0.url.host == "cdn.example.com" }?.header("Authorization"), "never to another host")

        let edge = EdgeClient(base: "https://files.example.com", edgeKey: "edge_key-0000000000000000000000", session: RESTStub.session())
        try await edge.putRedirects([.init(host: "zip.example.com", path: "/u/a.png", target: "https://files.example.com/a.png", source: "zipline")])
        try await edge.importStats([.init(sourceId: "a", key: "a.png", views: 12)])
        let put = try XCTUnwrap(RESTStub.shared.requests.first { $0.path == "/_aktar/v1/admin/redirects" })
        XCTAssertEqual(put.method, "PUT")
        XCTAssertEqual((put.json?["items"] as? [[String: Any]])?.first as NSDictionary?,
                       ["host": "zip.example.com", "path": "/u/a.png", "target": "https://files.example.com/a.png", "source": "zipline"] as NSDictionary)
        let stats = try XCTUnwrap(RESTStub.shared.requests.first { $0.path == "/_aktar/v1/admin/stats/import" })
        XCTAssertEqual(stats.method, "POST")
        XCTAssertEqual((stats.json?["items"] as? [[String: Any]])?.first as NSDictionary?, ["key": "a.png", "views": 12, "downloads": 0] as NSDictionary)
    }

    // MARK: - Add <old host> to Edge and edge.hosts

    private static func ok(_ result: Any) -> RESTStub.Answer {
        .json(["success": true, "errors": [], "result": result])
    }

    private static let edge = EdgeSettings(url: "https://files.example.com", mode: .route, accountId: "acc", worker: "aktar-edge-aktar",
                                           databaseId: "db-1", zoneId: "z", routeId: "r")

    func testAddHostMakesARouteOnTheHostsZone() async throws {
        RESTStub.shared.reset { request in
            switch (request.method, request.path) {
            case ("GET", "/client/v4/zones"): return Self.ok([["id": "zone-old", "name": "example.com"]])
            case ("GET", "/client/v4/zones/zone-old/workers/routes"): return Self.ok([])
            case ("POST", "/client/v4/zones/zone-old/workers/routes"): return Self.ok(["id": "route-old"])
            default: return .json(["success": false, "errors": [["message": "unexpected"]]], status: 400)
            }
        }
        let installer = EdgeInstaller(api: CloudflareAPI(token: "cf", session: RESTStub.session()), session: RESTStub.session())
        let added = try await installer.addHost("ZIP.example.com", edge: Self.edge)
        XCTAssertEqual(added, EdgeHost(host: "zip.example.com", zoneId: "zone-old", routeId: "route-old"))
        let route = try XCTUnwrap(RESTStub.shared.requests.first { $0.method == "POST" })
        XCTAssertEqual(route.json?["pattern"] as? String, "zip.example.com/*")
        XCTAssertEqual(route.json?["script"] as? String, "aktar-edge-aktar")

        RESTStub.shared.reset { _ in Self.ok([["id": "zone-2", "name": "other.org"]]) }
        do {
            _ = try await installer.addHost("zip.example.com", edge: Self.edge)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Point zip.example.com at Cloudflare and add it to Edge to keep the old links working.")
        }
    }

    func testRemoveDeletesTheExtraHostsRoutes() async throws {
        RESTStub.shared.reset { _ in Self.ok([:]) }
        var edge = Self.edge
        edge.hosts = [EdgeHost(host: "zip.example.com", zoneId: "zone-old", routeId: "route-old")]
        try await EdgeInstaller(api: CloudflareAPI(token: "cf", session: RESTStub.session())).remove(edge: edge, deleteData: false)
        XCTAssertEqual(RESTStub.shared.requests.map(\.path), [
            "/client/v4/zones/z/workers/routes/r",
            "/client/v4/zones/zone-old/workers/routes/route-old",
            "/client/v4/accounts/acc/workers/scripts/aktar-edge-aktar",
        ])
    }

    func testEdgeHostsInDestinationsAndTransfers() throws {
        var edge = Self.edge
        edge.hosts = edge.withHost(EdgeHost(host: "Zip.example.com", zoneId: "zone-old", routeId: "route-1"))
        edge.hosts = edge.withHost(EdgeHost(host: "zip.example.com", zoneId: "zone-old", routeId: "route-2"))
        XCTAssertEqual(edge.hosts, [EdgeHost(host: "zip.example.com", zoneId: "zone-old", routeId: "route-2")], "one route per host")

        let encoded = try JSONEncoder().encode(edge)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(object["hosts"] as? [[String: String]], [["host": "zip.example.com", "zoneId": "zone-old", "routeId": "route-2"]])
        XCTAssertEqual(try JSONDecoder().decode(EdgeSettings.self, from: encoded), edge)

        // Without hosts nothing is written; broken entries are left out.
        XCTAssertNil((try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.edge)) as? [String: Any])?["hosts"])
        let partial = #"{"url":"https://files.example.com","mode":"route","accountId":"a","worker":"w","databaseId":"d","hosts":[{"host":"A.example.com","zoneId":"z","routeId":"r"},{"host":"b.example.com"},"x",3]}"#
        XCTAssertEqual(try JSONDecoder().decode(EdgeSettings.self, from: Data(partial.utf8)).hosts, [EdgeHost(host: "a.example.com", zoneId: "z", routeId: "r")])
        let none = #"{"url":"https://files.example.com","mode":"route","accountId":"a","worker":"w","databaseId":"d","hosts":"nope"}"#
        XCTAssertNil(try JSONDecoder().decode(EdgeSettings.self, from: Data(none.utf8)).hosts)

        // Carried in a transfer with the edge key.
        let destination = DestinationConfig(
            name: "R2", preset: .cloudflareR2, accountID: "acc", endpoint: "https://acc.r2.cloudflarestorage.com", region: "auto",
            bucket: "aktar", publicBaseURL: "https://files.example.com", objectPathTemplate: "{short}.{ext}", forcePathStyle: false,
            isDefault: false, edge: edge
        )
        let payload = DestinationTransfer.Payload(destination: destination, credentials: StorageCredentials(accessKeyId: "id", secretAccessKey: "s", sessionToken: nil),
                                                  customTemplate: nil, edgeKey: EdgeKeys.generate())
        let decoded = try DestinationTransfer.decodePayload(try DestinationTransfer.encodePayload(payload))
        XCTAssertEqual(decoded.destination.edge?.hosts, edge.hosts)
    }
}
