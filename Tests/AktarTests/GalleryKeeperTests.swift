import SwiftData
import XCTest

/// Deleted files leave their galleries and restored ones come back
/// (docs/share-pages.md, "When a file of a gallery is deleted"): the page's
/// data, the order, and the engine against a folder as the bucket.
@MainActor
final class GalleryKeeperTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_793_088_000) // 2026-10-27T08:00:00Z
    private var template = ""
    private var root: URL!
    private var container: ModelContainer!
    private var library: LibraryStore!
    private var keeper: GalleryKeeper!
    private var bucket: CountingFolder!
    private var purged: [String] = []
    private var destination = GalleryKeeperTests.config("https://cdn.example.com")

    override func setUp() async throws {
        template = try XCTUnwrap(SharePages.bundledTemplate())
        root = FileManager.default.temporaryDirectory.appendingPathComponent("GalleryKeeperTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let schema = LibraryStoreTests.schema
        container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        library = LibraryStore(modelContext: container.mainContext, isSyncEnabled: { false })
        purged = []
        use(destination)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private static func config(_ publicBaseURL: String, temporary: Bool = false) -> DestinationConfig {
        var config = DestinationConfig(
            name: "R2", preset: .cloudflareR2, endpoint: "https://acc.r2.cloudflarestorage.com", region: "auto", bucket: "b",
            publicBaseURL: publicBaseURL, objectPathTemplate: "{short}.{ext}", forcePathStyle: true, isDefault: true
        )
        if temporary { config.temporaryLink = .day }
        return config
    }

    private func use(_ destination: DestinationConfig) {
        self.destination = destination
        bucket = CountingFolder(LocalFolderBackend(config: destination, root: root))
        keeper = GalleryKeeper(context: container.mainContext, library: library, around: .init(
            destination: { [unowned self] id in id == self.destination.id ? self.destination : nil },
            provider: { [unowned self] _ in bucket },
            link: { [unowned self] key, _ in try link(key) },
            purge: { [unowned self] key, _, _ in purged.append(key) },
            template: template, language: "en"
        ))
    }

    private func link(_ key: String) throws -> URL {
        if destination.temporaryLink != nil {
            return try XCTUnwrap(URL(string: S3Provider.endpointURL(config: destination, objectKey: key).absoluteString + "?X-Amz-Signature=new"))
        }
        return try XCTUnwrap(PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: key))
    }

    // MARK: - A gallery in the bucket

    private func put(_ key: String, _ text: String = "file") async throws {
        try await bucket.putObject(data: Data(text.utf8), objectKey: key, contentType: "text/plain", cacheControl: nil)
    }

    private func file(_ key: String) throws -> SharePage.File {
        let url = try link(key).absoluteString
        return SharePage.File(name: (key as NSString).lastPathComponent, url: url, size: 100, type: "image/png", thumb: url + ".thumb", ogImage: url)
    }

    @discardableResult
    private func record(_ key: String, page: String? = nil) async throws -> UploadRecord {
        try await put(key)
        let record = UploadRecord(localFilename: (key as NSString).lastPathComponent, objectKey: key,
                                  publicURLString: "https://cdn.example.com/" + SharePages.encodePath(key), destinationID: destination.id,
                                  destinationName: "R2", mimeType: "image/png", byteSize: 100)
        record.sharePageKey = page
        container.mainContext.insert(record)
        return record
    }

    private func write(_ page: SharePage, _ key: String) async throws {
        try await SharePagePublisher.write(page, key: key, provider: bucket, template: template)
    }

    /// An upload group's gallery: its page, and its files with their records.
    private func gallery(_ keys: [String], page pageKey: String = "a.png.gallery.html") async throws -> [UploadRecord] {
        var records: [UploadRecord] = []
        for key in keys { records.append(try await record(key, page: pageKey)) }
        try await write(SharePage(kind: .gallery, lang: "tr", created: created, files: try keys.map { try file($0) }), pageKey)
        bucket.reset()
        return records
    }

    private func shareAsGallery(_ records: [UploadRecord], expires: Date? = nil) async throws -> LibraryGallery {
        let pageKey = "galleries/code.gallery.html"
        try await write(SharePage(kind: .gallery, lang: "tr", created: created, expires: expires, files: try records.map { try file($0.objectKey) }), pageKey)
        let gallery = LibraryGallery(destinationID: destination.id, pageKey: pageKey, memberIDs: records.map(\.id),
                                     title: SharePages.galleryTitle(records.map(\.localFilename)), expiresAt: expires, pageURL: nil)
        library.insertGallery(gallery)
        bucket.reset()
        return gallery
    }

    /// Deletes the file the way the upload manager does.
    private func delete(_ record: UploadRecord) async throws {
        let lost = keeper.lost(record, destination: destination)
        try await bucket.delete(objectKey: record.objectKey)
        container.mainContext.delete(record)
        await keeper.update(lost: lost)
    }

    private func trash(_ record: UploadRecord, at date: Date = .now) async throws {
        var lost = keeper.lost(record, destination: destination)
        lost.trashedAt = date
        let trashKey = Trash.key(for: record.objectKey, deletedAt: date)
        try await bucket.move(from: record.objectKey, to: trashKey)
        record.trashedAt = date
        record.trashKey = trashKey
        await keeper.update(lost: lost)
    }

    private func restore(_ record: UploadRecord, to key: String? = nil) async throws {
        let trashKey = try XCTUnwrap(record.trashKey)
        try await bucket.move(from: trashKey, to: key ?? record.objectKey)
        record.trashedAt = nil
        record.trashKey = nil
        if let key {
            record.objectKey = key
            record.publicURLString = "https://cdn.example.com/" + SharePages.encodePath(key)
        }
        await keeper.update(restored: [.init(recordID: record.id, trashKey: trashKey)])
    }

    private func html(_ key: String = "a.png.gallery.html") async throws -> String? {
        try await bucket.getObject(key: key, maxBytes: 1 << 20).map { String(decoding: $0.data, as: UTF8.self) }
    }

    /// The names a page lists, nil when there's no page.
    private func names(_ key: String = "a.png.gallery.html") async throws -> [String]? {
        guard let html = try await html(key) else { return nil }
        return try XCTUnwrap(GalleryPage(html: html), "a gallery").entries.map { $0.string("name") ?? "" }
    }

    // MARK: - The page

    func testAPageKeepsWhatItsFilesDontChange() throws {
        // As a later version may write it: fields this one doesn't know.
        let entry = #"{"name":"%@","url":"https://cdn.example.com/%@","size":%d,"type":"%@","thumb":null,"captions":[{"url":"https://cdn.example.com/v.vtt","lang":"en","label":null}],"chapters":[{"start":3,"title":"Two"}],"note":"line\n<b>"}"#
        let files = [("a.png", 1_000, "image/png"), ("b.mp4", 2_000_000, "video/mp4"), ("c.png", 3_000, "image/png")]
            .map { String(format: entry, $0.0, $0.0, $0.1, $0.2) }
        let data = { (files: [String]) in
            #"{"v":1,"kind":"gallery","lang":"tr","created":"2026-10-27T08:00:00Z","expires":null,"files":["# + files.joined(separator: ",")
                + #"],"brand":false,"theme":{"preset":"dark"},"future":{"x":[true,null]},"title":"Steps","steps":true}"#
        }
        let page = SharePage(kind: .gallery, lang: "tr", created: created)
        var gallery = try XCTUnwrap(GalleryPage(html: SharePages.build(page, dataJSON: data(files), template: template)))
        gallery.entries.remove(at: 0)
        let html = gallery.html(template: template)
        XCTAssertTrue(html.contains(">" + SharePages.escapeJSON(data(Array(files.dropFirst()))) + "</script>"))
        XCTAssertTrue(html.contains("<title>Steps</title>"))
        XCTAssertTrue(html.contains(#"<html lang="tr""#))
        XCTAssertTrue(html.contains(#"content="2 files · 2.0 MB""#))
        XCTAssertTrue(html.contains(#"<meta property="og:image" content="https://cdn.example.com/c.png">"#), "the first file with a picture")
    }

    /// Edit Gallery: the uploads say what's on the page, but a step guide's
    /// title, numbers and captions are only on the page before.
    func testAPageMadeAgainKeepsWhatOnlyItKnew() async throws {
        let entry = { (name: String, url: String, rest: String) in
            #"{"name":"\#(name)","url":"\#(url)","size":100,"type":"image/png","thumb":null\#(rest)}"#
        }
        let subtitles = { (name: String) in #","captions":[{"url":"https://cdn.example.com/\#(name).vtt","lang":"en","label":null}]"# }
        let data = { (lang: String, files: [String], rest: String) in
            #"{"v":1,"kind":"gallery","lang":"\#(lang)","created":"2026-10-27T08:00:00Z","expires":null,"files":["#
                + files.joined(separator: ",") + "]" + rest + "}"
        }
        let signed = "https://acc.r2.cloudflarestorage.com/b/two.mp4?X-Amz-Signature=old"
        let guide = #","title":"Set up","steps":true,"later":{"x":[true,null]}"#
        let old = try XCTUnwrap(GalleryPage(html: SharePages.build(SharePage(kind: .gallery, lang: "tr", created: created), dataJSON: data("tr", [
            entry("one.png", "https://cdn.example.com/one.png", #","note":"Open <b>Settings</b>\nthen General""#),
            entry("two.mp4", signed, subtitles("old") + #","chapters":"https://cdn.example.com/c.vtt","note":"Watch","later":1"#),
            entry("three.mp4", "https://cdn.example.com/three.mp4", subtitles("three")),
            entry("sub/one.png", "https://cdn.example.com/sub/one.png", #","note":"Another one.png""#),
        ], #","brand":false,"theme":{"preset":"dark"}"# + guide), template: template)))

        // In another order, one gone, one added; the links are new, and one has subtitles of its own.
        var records: [UploadRecord] = []
        for key in ["three.mp4", "two.mp4", "added.png", "one.png"] { records.append(try await record(key)) }
        let files = records.map { record in
            SharePage.File(name: record.localFilename, url: "https://cdn.example.com/\(record.objectKey)", size: 100, type: "image/png",
                           captions: record.objectKey == "two.mp4" ? [.init(url: "https://cdn.example.com/new.vtt", lang: "en")] : nil)
        }
        var page = try XCTUnwrap(GalleryPage(SharePage(kind: .gallery, lang: "en", created: created, files: files)))
        page.keepRest(of: old, addresses: records.map(keeper.addresses(of:)))

        let expected = data("en", [
            entry("three.mp4", "https://cdn.example.com/three.mp4", subtitles("three")),
            entry("two.mp4", "https://cdn.example.com/two.mp4", subtitles("new") + #","chapters":"https://cdn.example.com/c.vtt","note":"Watch","later":1"#),
            entry("added.png", "https://cdn.example.com/added.png", ""),
            entry("one.png", "https://cdn.example.com/one.png", #","note":"Open <b>Settings</b>\nthen General""#),
        ], guide)
        let html = page.html(template: template)
        XCTAssertTrue(html.contains(">" + SharePages.escapeJSON(expected) + "</script>"), html.components(separatedBy: "aktar-data").last ?? "")
        XCTAssertTrue(html.contains("<title>Set up</title>"))
    }

    func testOtherPagesAreLeftAlone() {
        let data = { (v: Int, kind: String) in
            GalleryPage(html: #"<script id="aktar-data" type="application/json">{"v":\#(v),"kind":"\#(kind)","files":[]}</script>"#)
        }
        XCTAssertNotNil(data(1, "gallery"))
        XCTAssertNil(data(1, "file"))
        XCTAssertNil(data(1, "closed"))
        XCTAssertNil(data(2, "gallery"), "a later version's data")
        XCTAssertNil(GalleryPage(html: "<html></html>"))
    }

    /// Edit Gallery writes a page again from the one that's there: one that
    /// was closed on another device, or that it can't read, isn't none.
    func testFindsAPageWhereverItIsNow() async throws {
        let pageKey = "a.png.gallery.html", asideKey = SharePages.closedKey(of: pageKey)
        func current(isClosed: Bool) async throws -> String {
            let now = try await GalleryPage.current(pageKey, isClosed: isClosed, provider: bucket, visit: { _ in throw URLError(.badURL) })
            return "\(now.page?.filesTitle ?? "none"), \(now.isClosed ? "closed" : "open")"
        }
        func check(open: String, closed: String, line: UInt = #line) async throws {
            let ifOpen = try await current(isClosed: false), ifClosed = try await current(isClosed: true)
            XCTAssertEqual([ifOpen, ifClosed], [open, closed], "as this device knows it: open, closed", line: line)
        }
        try await check(open: "none, open", closed: "none, closed")
        _ = try await gallery(["a.png", "b.png"])
        try await check(open: "a.png +1, open", closed: "a.png +1, open")
        try await bucket.move(from: pageKey, to: asideKey)
        try await write(SharePage(kind: .closed, lang: "en", created: created), pageKey)
        try await check(open: "a.png +1, closed", closed: "a.png +1, closed")
        try await bucket.delete(objectKey: asideKey)
        try await check(open: "none, closed", closed: "none, closed")

        for other in [#"<script id="aktar-data" type="application/json">{"v":2,"kind":"gallery","files":[]}</script>"#, "<html></html>"] {
            try await put(pageKey, other)
            for isClosed in [false, true] {
                do {
                    let page = try await current(isClosed: isClosed)
                    XCTFail("\(page) for \(other)")
                } catch GalleryPage.ReadError.unknown {}
            }
        }
    }

    func testAPageItsKeyCannotReadIsReadByItsLink() async throws {
        let pageKey = "sub/a.png.gallery.html"
        _ = try await gallery(["sub/a.png", "sub/b.png"], page: pageKey)
        let html = try await html(pageKey), page = try XCTUnwrap(html)
        func current(_ answer: String?, status: Int = 200) async throws -> String? {
            try await GalleryPage.current(pageKey, isClosed: false, provider: bucket, visit: { link in
                XCTAssertEqual(link.absoluteString, "https://cdn.example.com/sub/a.png.gallery.html")
                guard let answer, let response = HTTPURLResponse(url: link, statusCode: status, httpVersion: nil, headerFields: nil) else { throw URLError(.notConnectedToInternet) }
                return (Data(answer.utf8), response)
            }).page?.filesTitle
        }
        for refusal in [CountingFolder.Refusal.error(.accessDenied), .error(.writeNotAllowed), .asMissing] {
            bucket.refusesReads = refusal
            let title = try await current(page)
            XCTAssertEqual(title, "a.png +1")
            for status in [404, 410] {
                let gone = try await current("Not found", status: status)
                XCTAssertNil(gone)
            }
            for (answer, status) in [("Sign in", 200), ("Forbidden", 403), (nil, 0)] {
                do {
                    let title = try await current(answer, status: status)
                    XCTFail("\(title ?? "none") for \(answer ?? "no answer")")
                } catch GalleryPage.ReadError.refused(let name) {
                    XCTAssertEqual(name, "a.png.gallery.html")
                }
            }
        }
        // An error of another kind says nothing about the page.
        bucket.refusesReads = .error(.network("offline"))
        do {
            _ = try await current(page)
            XCTFail("read")
        } catch StorageError.network {}
    }

    func testAddresses() {
        let address = "cdn.example.com/a b/ç.png"
        XCTAssertEqual(GalleryPage.address("https://CDN.example.com/a%20b/%C3%A7.png?X-Amz-Signature=1#x"), address)
        XCTAssertEqual(GalleryPage.address("http://cdn.example.com:80/a%20b/%C3%A7.png"), address)
        XCTAssertEqual(GalleryPage.address("http://localhost:9000/b/a.png"), "localhost:9000/b/a.png")
        XCTAssertEqual(GalleryPage.address("https://up.example.com/f.php?id=1"), "up.example.com/f.php?id=1", "a custom uploader's files")
        XCTAssertNil(GalleryPage.address("a.png"))
    }

    func testFilesInTheTrashKeepTheirPlaces() throws {
        let entries = try ["a", "b", "c", "d"].map { try XCTUnwrap(GalleryPage.Entry(json: #"{"name":"\#($0)","url":"https://x.example/\#($0)"}"#)) }
        let b = UUID(), c = UUID()
        func names(_ files: GalleryFiles) -> String { files.shown.compactMap { $0.string("name") }.joined() }
        for order in [[b, c], [c, b]] {
            var files = GalleryFiles(shown: [entries[0], entries[3]],
                                     away: [.init(entry: entries[2], record: c, place: 2), .init(entry: entries[1], record: b, place: 1)])
            XCTAssertEqual(names(files), "ad")
            files.putBack(order[0], as: order[0] == b ? entries[1] : entries[2])
            XCTAssertEqual(names(files), order[0] == b ? "abd" : "acd")
            files.putBack(order[1], as: order[1] == b ? entries[1] : entries[2])
            XCTAssertEqual(names(files), "abcd")
        }
        // One deleted for good leaves no gap.
        var files = GalleryFiles(shown: [entries[0], entries[1], entries[3]], away: [.init(entry: entries[2], record: c, place: 2)])
        files.take(["x.example/a"], into: nil)
        XCTAssertEqual(files.items.map(\.isAway), [false, true, false])
    }

    // MARK: - Deleting

    func testADeletedFileLeavesItsGallery() async throws {
        let records = try await gallery(["a.png", "sub/b.png", "b.png"])
        try await delete(records[1])
        let left = try await names()
        XCTAssertEqual(left, ["a.png", "b.png"], "not the file of the same name in another folder")
        let page = try await html()
        XCTAssertTrue(page?.contains("<title>a.png +1</title>") == true)
        XCTAssertTrue(page?.contains(#""created":"2026-10-27T08:00:00Z""#) == true)
        XCTAssertEqual(purged, ["a.png.gallery.html"])

        try await delete(records[2])
        let one = try await html()
        XCTAssertTrue(one?.contains("<title>a.png</title>") == true)
        XCTAssertTrue(one?.contains(#"content="1 file · 100 B""#) == true)

        try await delete(records[0])
        let gone = try await names()
        XCTAssertNil(gone, "the page goes with its last file")
    }

    func testTemporaryLinksAreTheSameFile() async throws {
        use(Self.config("", temporary: true))
        let records = try await gallery(["a.png", "b.png", "c.png"])
        try await delete(records[1])
        var left = try await names()
        XCTAssertEqual(left, ["a.png", "c.png"])

        // Written by a device that has the bucket in the host.
        let written = try await html()
        let other = try XCTUnwrap(written).replacingOccurrences(of: "acc.r2.cloudflarestorage.com/b/", with: "b.acc.r2.cloudflarestorage.com/")
        try await bucket.putObject(data: Data(other.utf8), objectKey: "a.png.gallery.html", contentType: SharePages.contentType, cacheControl: nil)
        try await delete(records[2])
        left = try await names()
        XCTAssertEqual(left, ["a.png"])
    }

    func testSeveralDeletesWriteThePageOnce() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png", "d.png"])
        await keeper.together {
            for record in records.dropLast() { try? await self.delete(record) }
        }
        let left = try await names()
        XCTAssertEqual(left, ["d.png"])
        XCTAssertEqual(bucket.puts, ["a.png.gallery.html"])

        // Undo takes the whole group back: nothing is rewritten on the way.
        let others = try await gallery(["e.png", "f.png"], page: "e.png.gallery.html")
        await keeper.together {
            for record in others { try? await self.delete(record) }
        }
        let gone = try await names("e.png.gallery.html")
        XCTAssertNil(gone)
        XCTAssertEqual(bucket.puts, [])
    }

    func testDeletesAtTheSameTimeAllCount() async throws {
        let records = try await gallery((1...6).map { "\($0).png" })
        let deletes = records.dropLast(2).map { record in Task { try await delete(record) } }
        for delete in deletes { try await delete.value }
        let left = try await names()
        XCTAssertEqual(left, ["5.png", "6.png"])
    }

    func testFilesDeletedWhileTheRestWasUploadingAreNotOnTheirPage() async throws {
        var records: [UploadRecord] = []
        for key in ["kept.png", "trashed.png", "deleted.png", "forgotten.png"] { records.append(try await record(key)) }
        let entries = records.map {
            GalleryEntry(recordID: $0.id, objectKey: $0.objectKey, name: $0.localFilename, size: 100, type: "image/png",
                         thumbnailKey: nil, expiresAt: nil, isNew: true)
        }
        func left() async -> [String] { await keeper.notDeleted(entries, provider: bucket).map(\.objectKey) }
        try await trash(records[1])
        try await delete(records[2])
        // Only removed from history: its file is still there.
        container.mainContext.delete(records[3])
        let onThePage = await left()
        XCTAssertEqual(onThePage, ["kept.png", "forgotten.png"])

        // The bucket can't be asked.
        bucket.whenAsked = { throw URLError(.notConnectedToInternet) }
        let offline = await left()
        XCTAssertEqual(offline, ["kept.png", "deleted.png", "forgotten.png"])

        // One goes while the bucket is asked about another.
        let kept = records[0]
        bucket.whenAsked = { [unowned self] in
            bucket.whenAsked = nil
            try await delete(kept)
        }
        let afterIt = await left()
        XCTAssertEqual(afterIt, ["forgotten.png"])
    }

    func testAFileDeletedWhileItsPageIsMadeComesOffIt() async throws {
        let pageKey = "a.png.gallery.html"
        var records: [UploadRecord] = []
        for key in ["a.png", "b.png", "c.png", "d.png"] { records.append(try await record(key)) }
        let page = GalleryID(destinationID: destination.id, pageKey: pageKey)
        // They begin before the uploads say which gallery they're in.
        let deletes = records.map { keeper.lost($0, destination: destination) }
        func finish(_ index: Int) async throws {
            try await bucket.delete(objectKey: records[index].objectKey)
            container.mainContext.delete(records[index])
            await keeper.update(lost: deletes[index])
        }
        var during: Task<Void, any Error>?
        try await keeper.make(page, of: records.map(\.id)) {
            during = Task { try await finish(1) }
            // Long enough for all of it, if it didn't wait for the page.
            try await Task.sleep(for: .milliseconds(50))
            try await write(SharePage(kind: .gallery, lang: "en", created: created, files: try records.map { try file($0.objectKey) }), pageKey)
            for id in records.map(\.id) { container.mainContext.upload(id: id)?.sharePageKey = pageKey }
        }
        try await during?.value
        let left = try await names()
        XCTAssertEqual(left, ["a.png", "c.png", "d.png"])

        try await finish(2)
        let afterIt = try await names()
        XCTAssertEqual(afterIt, ["a.png", "d.png"], "one over only after the page was written")
        try await finish(0)
        try await finish(3)
        let gone = try await html()
        XCTAssertNil(gone, "and the page goes with the last one, as when Undo comes meanwhile")
    }

    func testAnUploadTakenOffItsGalleryLeavesThePageAlone() async throws {
        let taken = try await record("a.png"), other = try await record("b.png")
        try await keeper.make(GalleryID(destinationID: destination.id, pageKey: "a.png.gallery.html"), of: [taken.id, other.id]) {
            try await write(SharePage(kind: .closed, lang: "en", created: created), "a.png.gallery.html")
        }
        // Emptied with Edit Gallery: the closed page isn't theirs any more.
        try await delete(taken)
        let closed = try await html()
        XCTAssertNotNil(closed)
    }

    func testAClosedLinkStaysClosed() async throws {
        let records = try await gallery(["a.png", "b.png"])
        let pageKey = "a.png.gallery.html"
        try await bucket.copy(from: pageKey, to: SharePages.closedKey(of: pageKey))
        try await write(SharePage(kind: .closed, lang: "en", created: created), pageKey)
        for record in records { record.sharePageClosed = true }
        let live = try await html()

        try await delete(records[0])
        let aside = try await names(pageKey + ".closed")
        XCTAssertEqual(aside, ["b.png"])
        let untouched = try await html()
        XCTAssertEqual(untouched, live)
        XCTAssertEqual(purged, [], "nothing the visitor sees changed")

        try await delete(records[1])
        let both = [try await html(), try await html(pageKey + ".closed")]
        XCTAssertEqual(both, [nil, nil])
    }

    func testAPageThatIsGoneExpiredOrUnknownStaysAsItIs() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png"])
        try await bucket.delete(objectKey: "a.png.gallery.html")
        try await delete(records[0])
        let gone = try await names()
        XCTAssertNil(gone, "never written anew")

        try await write(SharePage(kind: .gallery, lang: "en", created: created, expires: created, files: [try file("b.png"), try file("c.png")]), "a.png.gallery.html")
        try await delete(records[1])
        let expired = try await names()
        XCTAssertEqual(expired, ["b.png", "c.png"])

        try await put("a.png.gallery.html", "not a page")
        bucket.reset()
        try await delete(records[2])
        XCTAssertEqual(bucket.puts, [])
    }

    func testOnlyTheObjectGoesFromTheBucketBrowser() async throws {
        let records = try await gallery(["a.png", "b.png"])
        for record in records {
            var lost = keeper.lost(key: record.objectKey, destination: destination)
            lost.takesPage = false
            try await bucket.delete(objectKey: record.objectKey)
            container.mainContext.delete(record)
            await keeper.update(lost: lost)
        }
        let left = try await names()
        XCTAssertEqual(left, ["b.png"], "the page itself is another object there")
    }

    // MARK: - Trash

    func testARestoredFileIsBackInItsPlace() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png", "d.png"])
        let before = try await html()
        try await trash(records[1])
        try await trash(records[2])
        let left = try await names()
        XCTAssertEqual(left, ["a.png", "d.png"])

        try await restore(records[2])
        let one = try await names()
        XCTAssertEqual(one, ["a.png", "c.png", "d.png"])
        try await restore(records[1])
        let all = try await names()
        XCTAssertEqual(all, ["a.png", "b.png", "c.png", "d.png"])
        XCTAssertTrue(records.allSatisfy { $0.galleryPlacesJSON == nil })
        let after = try await html()
        let expected = ["b", "c"].reduce(before) { $0?.replacingOccurrences(of: #""thumb":"https://cdn.example.com/\#($1).png.thumb""#, with: #""thumb":null"#) }
        XCTAssertTrue(after == expected, "their bucket thumbnails went with the delete, nothing else")
    }

    func testOneDeletedForGoodFromTheTrashLeavesNoGap() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png", "d.png", "e.png"])
        for record in records[1...3] { try await trash(record) }
        for record in [records[1], records[3]] {
            keeper.closeGaps(leaving: [record])
            try await bucket.delete(objectKey: XCTUnwrap(record.trashKey))
            container.mainContext.delete(record)
        }
        try await restore(records[2])
        let left = try await names()
        XCTAssertEqual(left, ["a.png", "c.png", "e.png"])
    }

    func testThePageGoesToTheTrashWithItsLastFileAndComesBack() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png"])
        let monday = Date(timeIntervalSince1970: 1_797_811_200), thursday = monday.addingTimeInterval(3 * 86_400)
        try await trash(records[0], at: monday)
        // The other two together: the page goes as it is then.
        await keeper.together {
            try? await self.trash(records[1], at: thursday)
            try? await self.trash(records[2], at: thursday)
        }
        let live = try await names()
        XCTAssertNil(live)
        let trashed = try await names(Trash.key(for: "a.png.gallery.html", deletedAt: thursday))
        XCTAssertEqual(trashed, ["b.png", "c.png"])

        // Restored from another day's folder, the page is found, without
        // the files still in the trash.
        try await restore(records[0])
        let first = try await names()
        XCTAssertEqual(first, ["a.png"])
        try await restore(records[2])
        try await restore(records[1])
        let all = try await names()
        XCTAssertEqual(all, ["a.png", "b.png", "c.png"])
    }

    /// Delete for Good, the way the upload manager does it.
    private func deleteForGood(_ records: [UploadRecord]) async throws {
        let pages = try await keeper.pagesLeaving(with: records, provider: bucket)
        for key in try records.map({ try XCTUnwrap($0.trashKey) }) + pages { try await bucket.delete(objectKey: key) }
        keeper.closeGaps(leaving: records)
        for record in records { container.mainContext.delete(record) }
    }

    func testAPageInTheTrashStaysUntilItsLastFileIsDeletedForGood() async throws {
        let monday = Date(timeIntervalSince1970: 1_797_811_200), thursday = monday.addingTimeInterval(3 * 86_400)
        // The page is named after the first file, and goes to the trash with
        // the last one deleted: here both are the one that leaves first.
        for days in [[monday, monday, monday], [thursday, monday, monday]] {
            let page = "a.png.gallery.html"
            let records = try await gallery(["a.png", "b.png", "c.png"])
            for index in [1, 2, 0] { try await trash(records[index], at: days[index]) }
            let first = GalleryID(destinationID: destination.id, pageKey: page)
            XCTAssertTrue(keeper.isOpened(first, besides: [records[0].id]))
            try await deleteForGood([records[0]])
            let kept = try await names(Trash.key(for: page, deletedAt: monday))
            XCTAssertEqual(kept, [], "it went there with a.png alone")
            try await restore(records[2])
            let one = try await names()
            XCTAssertEqual(one, ["c.png"])
            try await restore(records[1])
            let both = try await names()
            XCTAssertEqual(both, ["b.png", "c.png"])

            for record in records[1...] { try await trash(record, at: monday) }
            try await deleteForGood([records[1], records[2]])
            for day in [monday, thursday] {
                let isLeft = try await bucket.objectExists(key: Trash.key(for: page, deletedAt: day))
                XCTAssertFalse(isLeft, "gone with the last of them")
            }
        }
    }

    /// History sync: an upload of another device has that device's id for
    /// the same storage.
    func testSyncedUploadsAreFoundOnTheirStorage() async throws {
        let mine = try await record("a.png"), synced = try await record("a.png"), other = try await record("a.png")
        let elsewhere = UUID()
        synced.destinationID = elsewhere
        other.destinationID = UUID()
        let isThere = { [id = destination.id] in $0 == id || $0 == elsewhere }
        let context = container.mainContext
        XCTAssertEqual(Set(context.uploads(key: "a.png", where: isThere).map(\.id)), [mine.id, synced.id])
        synced.trashedAt = .now
        XCTAssertEqual(context.uploads(key: "a.png", where: isThere).map(\.id), [mine.id])
        XCTAssertEqual(context.trashedUploads(where: isThere).map(\.id), [synced.id])
    }

    func testARestoreUnderAnotherNameGetsItsNewLink() async throws {
        let records = try await gallery(["a.png", "b.png"])
        try await trash(records[1])
        try await put("b.png", "another file")
        try await restore(records[1], to: "b-2.png")
        let page = try await html()
        let entries = try XCTUnwrap(page.flatMap(GalleryPage.init(html:))).entries
        XCTAssertEqual(entries.map { $0.string("url") }, ["https://cdn.example.com/a.png", "https://cdn.example.com/b-2.png"])
        XCTAssertEqual(entries[1].string("name"), "b.png")
    }

    func testAFileTrashedOnAnotherDeviceComesBackLast() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png"])
        try await trash(records[0])
        records[0].galleryPlacesJSON = nil
        try await restore(records[0])
        let all = try await names()
        XCTAssertEqual(all, ["b.png", "c.png", "a.png"])
    }

    // MARK: - Share as Gallery, and files with a page of their own

    func testAGalleryOfExistingUploadsLosesTheFileAndItsMember() async throws {
        let records = [try await record("x.png"), try await record("y.png", page: "y.png.html"), try await record("z.png")]
        let gallery = try await shareAsGallery(records)
        try await delete(records[0])
        let left = try await names(gallery.pageKey)
        XCTAssertEqual(left, ["y.png", "z.png"])
        XCTAssertEqual(gallery.members, [records[1].id, records[2].id])
        XCTAssertEqual(gallery.title, "y.png +1")
        try await trash(records[1])
        XCTAssertEqual(gallery.title, "z.png")
        try await restore(records[1])
        XCTAssertEqual(gallery.members, [records[1].id, records[2].id])
        XCTAssertEqual(gallery.title, "y.png +1")

        // Named through the local API: it keeps the name.
        library.updateGallery(gallery, memberIDs: gallery.members, title: "Screens")
        try await delete(records[1])
        XCTAssertEqual(gallery.members, [records[2].id])
        XCTAssertEqual(gallery.title, "Screens")
    }

    func testAFileDeletedWhileGalleriesAreMadeOfItComesOffThem() async throws {
        let known = [try await record("x.png"), try await record("y.png")]
        try await put("z.png")
        let members = known.map(\.id) + [UUID()]
        let page = SharePage(kind: .gallery, lang: "en", created: created, files: [try file("x.png"), try file("y.png"), try file("z.png")])
        var galleries: [LibraryGallery] = []
        func make(_ code: String, meanwhile: @MainActor () async throws -> Void) async throws {
            let pageKey = "galleries/\(code).gallery.html"
            try await keeper.make(GalleryID(destinationID: destination.id, pageKey: pageKey), of: members) {
                try await meanwhile()
                try await write(page, pageKey)
                let gallery = LibraryGallery(destinationID: destination.id, pageKey: pageKey, memberIDs: members, title: "x.png +2", expiresAt: nil, pageURL: nil)
                library.insertGallery(gallery)
                galleries.append(gallery)
            }
        }
        var deletes: [Task<Void, any Error>] = []
        try await make("one") {
            try await make("two") {
                deletes = [Task { try await delete(known[0]) }, Task {
                    let lost = keeper.lost(key: "z.png", destination: destination)
                    try await bucket.delete(objectKey: "z.png")
                    await keeper.update(lost: lost)
                }]
                // Long enough for both, if they didn't wait for the pages.
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        for delete in deletes { try await delete.value }
        XCTAssertEqual(galleries.count, 2)
        for gallery in galleries {
            let left = try await names(gallery.pageKey)
            XCTAssertEqual(left, ["y.png"])
            XCTAssertEqual(gallery.members, [known[1].id])
            XCTAssertEqual(gallery.title, "y.png")
        }
    }

    func testAnEmptyGalleryClosesUntilAFileIsBack() async throws {
        let records = [try await record("x.png"), try await record("y.png")]
        let gallery = try await shareAsGallery(records)
        await keeper.together {
            for record in records { try? await self.trash(record) }
        }
        var page = try await html(gallery.pageKey)
        XCTAssertTrue(page?.contains(#""kind":"closed""#) == true)
        XCTAssertEqual(gallery.closed, true)
        XCTAssertEqual(gallery.members, [])
        XCTAssertEqual(gallery.title, "x.png +1", "still told apart in the list")

        try await restore(records[1])
        let one = try await names(gallery.pageKey)
        XCTAssertEqual(one, ["y.png"])
        XCTAssertNil(gallery.closed)
        try await restore(records[0])
        let both = try await names(gallery.pageKey)
        XCTAssertEqual(both, ["x.png", "y.png"])
        XCTAssertEqual(gallery.members, records.map(\.id))

        // Closed by hand first: it doesn't open by itself.
        page = try await html(gallery.pageKey)
        try await bucket.copy(from: gallery.pageKey, to: gallery.pageKey + ".closed")
        try await write(SharePage(kind: .closed, lang: "en", created: created), gallery.pageKey)
        library.setGalleryClosed(gallery, closed: true)
        await keeper.together {
            for record in records { try? await self.trash(record) }
        }
        try await restore(records[0])
        XCTAssertEqual(gallery.closed, true)
        let aside = try await names(gallery.pageKey + ".closed")
        XCTAssertEqual(aside, ["x.png"])
    }

    func testGalleriesFollowTheirFilesToAnotherDestination() async throws {
        let records = try await gallery(["a.png", "b.png"])
        let shared = try await shareAsGallery(records)
        try await trash(records[1])
        // Move and Keep Links: the same bucket under another destination.
        let source = destination.id
        use(Self.config(destination.publicBaseURL))
        for record in records { record.destinationID = destination.id }
        container.mainContext.repointGalleryPlaces(from: source, to: destination.id)
        library.repointGalleries(from: source, to: destination.id)

        try await restore(records[1])
        for key in ["a.png.gallery.html", shared.pageKey] {
            let back = try await names(key)
            XCTAssertEqual(back, ["a.png", "b.png"])
        }
        XCTAssertEqual(shared.members, records.map(\.id))
    }

    func testAnObjectWithoutHistoryIsFoundOnThePage() async throws {
        let known = try await record("x.png")
        try await put("y.png")
        let pageKey = "galleries/code.gallery.html"
        try await write(SharePage(kind: .gallery, lang: "en", created: created, files: [try file("x.png"), try file("y.png"), try file("z.png")]), pageKey)
        let z = UUID()
        let gallery = LibraryGallery(destinationID: destination.id, pageKey: pageKey, memberIDs: [known.id, UUID(), z], title: "x.png +2", expiresAt: nil, pageURL: nil)
        library.insertGallery(gallery)
        let lost = keeper.lost(key: "y.png", destination: destination)
        try await bucket.delete(objectKey: "y.png")
        await keeper.update(lost: lost)
        let left = try await names(pageKey)
        XCTAssertEqual(left, ["x.png", "z.png"])
        XCTAssertEqual(gallery.members, [known.id, z])
    }

    func testAnEntryThatStaysInHistoryKeepsThePlace() async throws {
        // A watched folder's file, uploaded again since: of its entries only
        // the newest goes to the trash.
        let records = [try await record("a.png"), try await record("b.png"), try await record("c.png")]
        let gallery = try await shareAsGallery(records)
        let newest = try await record("b.png")
        try await keeper.together {
            try await trash(newest)
            container.mainContext.delete(records[1])
        }
        var shown = try await names(gallery.pageKey)
        XCTAssertEqual(shown, ["a.png", "c.png"])

        try await restore(newest)
        shown = try await names(gallery.pageKey)
        XCTAssertEqual(shown, ["a.png", "b.png", "c.png"])
        XCTAssertEqual(gallery.members, [records[0].id, newest.id, records[2].id])
    }

    func testAnUploadThatIsInAGalleryBesidesItsOwnPage() async throws {
        var records = try await gallery(["a.png", "b.png"])
        // Reused by the group: its link stays its own page.
        let reused = try await record("old.png", page: "old.png.html")
        let id = GalleryID(destinationID: destination.id, pageKey: "a.png.gallery.html")
        reused.markShown(in: id, isMember: false)
        try await write(SharePage(kind: .gallery, lang: "en", created: created, files: [try file("a.png"), try file("old.png"), try file("b.png")]), id.pageKey)
        records.append(reused)

        try await trash(reused)
        var left = try await names()
        XCTAssertEqual(left, ["a.png", "b.png"])
        try await restore(reused)
        left = try await names()
        XCTAssertEqual(left, ["a.png", "old.png", "b.png"])
        XCTAssertEqual(reused.galleryPlaces, [GalleryPlace(gallery: id)], "still known to be there")
        try await delete(reused)
        left = try await names()
        XCTAssertEqual(left, ["a.png", "b.png"])
    }

    func testAFileDeletedAndRestoredWhileOthersGoStays() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png"])
        let shared = try await shareAsGallery(records)
        let pages = ["a.png.gallery.html", shared.pageKey]
        await keeper.together {
            for record in [records[2], records[0]] { try? await self.trash(record) }
            try? await self.restore(records[0])
        }
        for key in pages {
            let left = try await names(key)
            XCTAssertEqual(left, ["a.png", "b.png"])
        }
        XCTAssertEqual(shared.members, records.prefix(2).map(\.id))

        // And the other way round: still in the trash, with its place.
        await keeper.together {
            try? await self.restore(records[2])
            try? await self.trash(records[2])
        }
        for key in pages {
            let left = try await names(key)
            XCTAssertEqual(left, ["a.png", "b.png"])
        }
        try await restore(records[2])
        for key in pages {
            let all = try await names(key)
            XCTAssertEqual(all, ["a.png", "b.png", "c.png"])
        }
    }

    func testANewUploadWithTheKeyOfOneInTheTrashStays() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png"])
        try await trash(records[0])
        // Uploaded again to the same key, and added in Edit Gallery.
        try await record("a.png", page: "a.png.gallery.html")
        try await write(SharePage(kind: .gallery, lang: "en", created: created, files: [try file("b.png"), try file("c.png"), try file("a.png")]), "a.png.gallery.html")
        try await delete(records[2])
        let left = try await names()
        XCTAssertEqual(left, ["b.png", "a.png"])
    }

    func testAPageInTheTrashComesBackWithAnUploadWhoseLinkOpensIt() async throws {
        let records = try await gallery(["a.png", "b.png"])
        // Added in Edit Gallery: its link stays its own page.
        let added = try await record("c.png", page: "c.png.html")
        let id = GalleryID(destinationID: destination.id, pageKey: "a.png.gallery.html")
        added.markShown(in: id, isMember: false)
        try await write(SharePage(kind: .gallery, lang: "en", created: created, files: [try file("a.png"), try file("b.png"), try file("c.png")]), id.pageKey)

        try await trash(added)
        for record in records { try await trash(record) }
        try await restore(added)
        var left = try await names()
        XCTAssertNil(left, "nobody's link opens it yet")
        try await restore(records[1])
        left = try await names()
        XCTAssertEqual(left, ["b.png", "c.png"])
        try await restore(records[0])
        left = try await names()
        XCTAssertEqual(left, ["a.png", "b.png", "c.png"])
        XCTAssertEqual(added.galleryPlaces, [GalleryPlace(gallery: id)])
    }

    func testARestoreThatCouldNotBeWrittenComesWithTheNextChange() async throws {
        let records = try await gallery(["a.png", "b.png", "c.png"])
        try await trash(records[0])
        bucket.refusesWrites = true
        try await restore(records[0])
        bucket.refusesWrites = false
        var left = try await names()
        XCTAssertEqual(left, ["b.png", "c.png"])
        try await delete(records[2])
        left = try await names()
        XCTAssertEqual(left, ["a.png", "b.png"])
        XCTAssertEqual(records[0].galleryPlaces, [])
    }
}

/// A folder as the bucket, that counts the pages written to it.
private final class CountingFolder: StorageBackend, @unchecked Sendable {
    private let folder: LocalFolderBackend
    @MainActor private(set) var puts: [String] = []
    /// As without a connection.
    @MainActor var refusesWrites = false
    enum Refusal {
        case error(StorageError)
        /// As FTP answers.
        case asMissing
    }
    @MainActor var refusesReads: Refusal?
    /// What happens while it's asked whether a file is there.
    @MainActor var whenAsked: (@MainActor () async throws -> Void)?

    init(_ folder: LocalFolderBackend) { self.folder = folder }

    @MainActor func reset() { puts = [] }

    var config: DestinationConfig { folder.config }
    func testConnection() async throws -> ConnectionResult { try await folder.testConnection() }
    func upload(fileURL: URL, objectKey: String, contentType: String, onlyIfNew: Bool, progress: (@MainActor (Double) -> Void)?) async throws -> UploadResult {
        try await folder.upload(fileURL: fileURL, objectKey: objectKey, contentType: contentType, onlyIfNew: onlyIfNew, progress: progress)
    }
    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws {
        try await MainActor.run {
            if refusesWrites { throw URLError(.notConnectedToInternet) }
            puts.append(objectKey)
        }
        // Long enough for another change to come in between, as a request is.
        for _ in 0..<5 { await Task.yield() }
        try await folder.putObject(data: data, objectKey: objectKey, contentType: contentType, cacheControl: cacheControl)
    }
    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        switch await refusesReads {
        case .error(let error): throw error
        case .asMissing: return nil
        case nil: return try await folder.getObject(key: key, maxBytes: maxBytes)
        }
    }
    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool { try await folder.download(key: key, to: destination, maxBytes: maxBytes) }
    func delete(objectKey: String) async throws { try await folder.delete(objectKey: objectKey) }
    func delete(objectKeys: [String]) async throws { try await folder.delete(objectKeys: objectKeys) }
    func objectExists(key: String) async throws -> Bool {
        try await whenAsked?()
        return try await folder.objectExists(key: key)
    }
    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? { try await folder.objectInfo(key: key) }
    func list(prefix: String, continuationToken: String?) async throws -> BucketListing { try await folder.list(prefix: prefix, continuationToken: continuationToken) }
    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing { try await folder.listRecursively(prefix: prefix, continuationToken: continuationToken) }
    func copy(from sourceKey: String, to destinationKey: String) async throws { try await folder.copy(from: sourceKey, to: destinationKey) }
    func move(from sourceKey: String, to destinationKey: String) async throws { try await folder.move(from: sourceKey, to: destinationKey) }
    func createFolder(prefix: String) async throws { try await folder.createFolder(prefix: prefix) }
    func publicURL(for objectKey: String) -> URL? { folder.publicURL(for: objectKey) }
}
