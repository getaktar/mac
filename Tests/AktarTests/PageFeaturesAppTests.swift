import XCTest

/// The app side of the December 2026 page features (docs/share-pages.md,
/// part 7): the page look per destination, Share Once pages, editing a
/// gallery, and checking files received through a request.
final class PageFeaturesAppTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_793_088_000) // 2026-10-27T08:00:00Z

    // MARK: - Page look

    func testThemeDataKeepsTheTemplateOrderAndLeavesEmptyFieldsOut() {
        let theme = PageTheme(preset: .ocean, accent: "#3366FF", name: "  Mivo  ", logo: "https://cdn.example.com/logo.png",
                              footer: "", favicon: nil, hideBrand: true)
        let page = SharePage(kind: .closed, lang: "en", created: created).styled(with: theme)
        XCTAssertEqual(
            SharePages.dataJSON(page),
            ##"{"v":1,"kind":"closed","lang":"en","created":"2026-10-27T08:00:00Z","expires":null,"brand":false,"theme":{"preset":"ocean","accent":"#3366ff","name":"Mivo","logo":"https://cdn.example.com/logo.png"}}"##
        )
    }

    func testNoLookLeavesThePageAsItWas() {
        let plain = SharePage(kind: .closed, lang: "en", created: created)
        XCTAssertEqual(SharePages.dataJSON(plain.styled(with: nil)), SharePages.dataJSON(plain))
        XCTAssertEqual(SharePages.dataJSON(plain.styled(with: PageTheme(name: "  "))), SharePages.dataJSON(plain))
        // Only hiding the brand: no theme object, just brand false.
        XCTAssertEqual(
            SharePages.dataJSON(plain.styled(with: PageTheme(hideBrand: true))),
            #"{"v":1,"kind":"closed","lang":"en","created":"2026-10-27T08:00:00Z","expires":null,"brand":false}"#
        )
    }

    func testThemeValuesThePageWouldRefuseAreDropped() {
        let theme = PageTheme(accent: "red", name: String(repeating: "n", count: 100), logo: "javascript:alert(1)",
                              footer: String(repeating: "f", count: 300), favicon: "ftp://x/icon.png")
        let normalized = theme.normalized
        XCTAssertNil(normalized?.accent)
        XCTAssertNil(normalized?.logo)
        XCTAssertNil(normalized?.favicon)
        XCTAssertEqual(normalized?.name?.count, 80)
        XCTAssertEqual(normalized?.footer?.count, 200)
        XCTAssertTrue(PageTheme.isValidAccent("#a1B2c3"))
        XCTAssertFalse(PageTheme.isValidAccent("#a1B2c"))
        XCTAssertFalse(PageTheme.isValidAccent("a1B2c3f"))
        XCTAssertTrue(PageTheme.isValidImageURL("http://example.com/a.png"))
        XCTAssertFalse(PageTheme.isValidImageURL("https://"))
        XCTAssertFalse(PageTheme.isValidImageURL("example.com/a.png"))
    }

    func testThemeIsReadLenientlyFromDestinations() throws {
        let json = ##"{"preset":"neon","accent":"#112233","name":7,"hideBrand":true}"##
        let theme = try JSONDecoder().decode(PageTheme.self, from: Data(json.utf8))
        XCTAssertNil(theme.preset, "an unknown preset is left out")
        XCTAssertNil(theme.name)
        XCTAssertEqual(theme.accent, "#112233")
        XCTAssertEqual(theme.hideBrand, true)
    }

    func testThemeTravelsInTheTransferPayload() throws {
        let config = DestinationConfig(
            name: "R2", preset: .cloudflareR2, endpoint: "https://acc.r2.cloudflarestorage.com", region: "auto", bucket: "b",
            publicBaseURL: "https://cdn.example.com", objectPathTemplate: "{short}.{ext}", forcePathStyle: false, isDefault: true,
            pageTheme: PageTheme(preset: .dark, accent: "#ABCDEF", footer: "Mivo Studio", hideBrand: true)
        )
        let credentials = StorageCredentials(accessKeyId: "a", secretAccessKey: "s", sessionToken: nil)
        let data = try DestinationTransfer.encodePayload(.init(destination: config, credentials: credentials, customTemplate: nil))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sent = try XCTUnwrap((root["destination"] as? [String: Any])?["pageTheme"] as? [String: Any])
        XCTAssertEqual(sent["preset"] as? String, "dark")
        XCTAssertEqual(sent["hideBrand"] as? Bool, true)
        let payload = try DestinationTransfer.decodePayload(data)
        XCTAssertEqual(payload.destination.pageTheme, PageTheme(preset: .dark, accent: "#abcdef", footer: "Mivo Studio", hideBrand: true))

        // A theme with only values this app refuses is dropped on import.
        var object = root
        var destination = try XCTUnwrap(object["destination"] as? [String: Any])
        destination["pageTheme"] = ["preset": "neon", "logo": "data:image/png;base64,AA"]
        object["destination"] = destination
        let odd = try DestinationTransfer.decodePayload(JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(odd.destination.pageTheme)
    }

    func testDestinationsFileKeepsTheLook() throws {
        var config = DestinationConfig(
            name: "S3", preset: .amazonS3, endpoint: "https://s3.amazonaws.com", region: "us-east-1", bucket: "b",
            publicBaseURL: "https://b.example.com", objectPathTemplate: "{short}.{ext}", forcePathStyle: false, isDefault: false
        )
        config.pageTheme = PageTheme(preset: .paper, name: "Files")
        let decoded = try JSONDecoder().decode(DestinationConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.pageTheme, config.pageTheme)
    }

    // MARK: - Share Once

    func testShareOncePageData() {
        let page = ShareOnce.page(
            lang: "en", created: created, expires: created.addingTimeInterval(3600),
            fileURL: "https://cdn.example.com/tmp/1d/e/abc", encryptedSize: 120,
            deleteURLs: ["https://acc.r2.cloudflarestorage.com/b/tmp/1d/e/abc?X-Amz-Signature=1", "https://acc.r2.cloudflarestorage.com/b/tmp/1d/e/abc.html?X-Amz-Signature=2"]
        ).styled(with: PageTheme(preset: .night))
        XCTAssertEqual(
            SharePages.dataJSON(page),
            #"{"v":1,"kind":"encrypted","lang":"en","created":"2026-10-27T08:00:00Z","expires":"2026-10-27T09:00:00Z","encrypted":{"url":"https://cdn.example.com/tmp/1d/e/abc","size":120,"password":false},"theme":{"preset":"night"},"burn":{"delete":["https://acc.r2.cloudflarestorage.com/b/tmp/1d/e/abc?X-Amz-Signature=1","https://acc.r2.cloudflarestorage.com/b/tmp/1d/e/abc.html?X-Amz-Signature=2"]}}"#
        )
        XCTAssertEqual(SharePages.head(for: page).title, "Encrypted file", "nothing about the text in the head")
    }

    func testBurnHoldsAtMostFourURLs() {
        var page = SharePage(kind: .text, lang: "en", created: created, text: "x")
        page.burn = (1...6).map { "https://x.example/\($0)" }
        XCTAssertTrue(SharePages.dataJSON(page).hasSuffix(#""burn":{"delete":["https://x.example/1","https://x.example/2","https://x.example/3","https://x.example/4"]}}"#))
    }

    func testShareOnceRulesAndMetadata() {
        XCTAssertEqual(ShareOnce.lifecycleDays(forSeconds: 3600), 1)
        XCTAssertEqual(ShareOnce.lifecycleDays(forSeconds: 86_400), 1)
        XCTAssertEqual(ShareOnce.lifecycleDays(forSeconds: 7 * 86_400), 7)
        XCTAssertEqual(ShareOnce.lifecycleDays(forSeconds: 86_401), 2)
        XCTAssertEqual(String(decoding: ShareOnce.metadata(textBytes: 5).json, as: UTF8.self),
                       #"{"name":"message.txt","type":"text/plain; charset=utf-8","size":5}"#)
        XCTAssertTrue(ShareOnce.needsCORS(pageOrigin: "https://cdn.example.com", deleteOrigin: "https://b.s3.amazonaws.com"))
        XCTAssertFalse(ShareOnce.needsCORS(pageOrigin: "https://b.s3.amazonaws.com", deleteOrigin: "https://b.s3.amazonaws.com"))
        XCTAssertFalse(ShareOnce.needsCORS(pageOrigin: nil, deleteOrigin: "https://b.s3.amazonaws.com"))
    }

    func testShareOnceRecordsSayShareOnce() {
        let record = UploadRecord(localFilename: "message.txt", objectKey: "e/abc", publicURLString: "https://x/e/abc",
                                  destinationID: UUID(), destinationName: "R2", mimeType: "text/plain", byteSize: 1)
        record.importSource = ShareOnce.source
        XCTAssertEqual(record.sourceLabel, "Share Once")
    }

    func testPreflightForDeletes() {
        let origin = "https://cdn.example.com"
        XCTAssertTrue(CORSPreflight.allows(status: 200, headers: ["Access-Control-Allow-Origin": origin, "Access-Control-Allow-Methods": "PUT, DELETE"],
                                           origin: origin, method: "DELETE", requestHeaders: []))
        XCTAssertFalse(CORSPreflight.allows(status: 200, headers: ["Access-Control-Allow-Origin": origin, "Access-Control-Allow-Methods": "PUT"],
                                            origin: origin, method: "DELETE", requestHeaders: []))
        XCTAssertFalse(CORSPreflight.allows(status: 403, headers: ["Access-Control-Allow-Origin": "*", "Access-Control-Allow-Methods": "*"],
                                            origin: origin, method: "DELETE", requestHeaders: []))
    }

    // MARK: - Edit a gallery

    private let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    func testMovingAndCover() {
        XCTAssertEqual(GalleryEdit.moved([a, b, c], c, by: -1), [a, c, b])
        XCTAssertEqual(GalleryEdit.moved([a, b, c], a, by: -1), [a, b, c], "the first stays first")
        XCTAssertEqual(GalleryEdit.moved([a, b, c], c, by: 1), [a, b, c], "the last stays last")
        XCTAssertEqual(GalleryEdit.moved([a, b, c], d, by: 1), [a, b, c])
        XCTAssertEqual(GalleryEdit.settingCover([a, b, c], c), [c, a, b])
        XCTAssertEqual(GalleryEdit.settingCover([a, b, c], d), [a, b, c])
    }

    func testAddingAndChanges() {
        XCTAssertEqual(GalleryEdit.adding([b, c, d], to: [a, b], limit: 3), [a, b, c], "each once, up to the limit")
        let changes = GalleryEdit.changes(from: [a, b, c], to: [c, d, a])
        XCTAssertEqual(changes.removed, [b])
        XCTAssertEqual(changes.added, [d])
    }

    func testOrderComesFromThePage() {
        let records = [(id: a, key: "2026/12/a.png"), (id: b, key: "b.png"), (id: c, key: "2026/12/b.png"), (id: d, key: "photos/my file.jpg")]
        let urls = [
            "https://cdn.example.com/photos/my%20file.jpg",
            "https://acc.r2.cloudflarestorage.com/bucket/2026/12/b.png?X-Amz-Signature=x",
            "https://cdn.example.com/2026/12/a.png",
        ]
        XCTAssertEqual(GalleryEdit.ordered(records, byPageFiles: urls, extra: [b, a]), [d, c, a, b],
                       "the longest key wins, unlisted owners follow")
    }

    func testPageDatesAreReadBack() throws {
        let template = try XCTUnwrap(SharePages.bundledTemplate())
        let page = SharePage(kind: .gallery, lang: "en", created: created, expires: created.addingTimeInterval(86_400), files: [
            .init(name: "a.png", url: "https://cdn.example.com/a.png", size: 1, type: "image/png"),
            .init(name: "</script>b.png", url: "https://cdn.example.com/b.png?x=<1>", size: 2, type: "image/png"),
        ])
        let data = try XCTUnwrap(SharePages.pageData(fromHTML: SharePages.build(page, template: template)))
        XCTAssertEqual(data.created, created)
        XCTAssertEqual(data.expires, created.addingTimeInterval(86_400))
        XCTAssertEqual(data.fileURLs, ["https://cdn.example.com/a.png", "https://cdn.example.com/b.png?x=<1>"])
        XCTAssertNil(SharePages.pageData(fromHTML: "<html>not a page</html>"))
    }

    // MARK: - Checking received files

    private func header(_ bytes: [UInt8], _ ascii: String = "") -> Data {
        Data(bytes) + Data(ascii.utf8)
    }

    func testSignaturesThatMatch() {
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.PNG", header: header([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0])))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.jpeg", header: header([0xFF, 0xD8, 0xFF, 0xE0])))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.gif", header: header([], "GIF89a")))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.webp", header: header([], "RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ")))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.wav", header: header([], "RIFF\u{0}\u{0}\u{0}\u{0}WAVEfmt ")))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.pdf", header: header([0xEF, 0xBB, 0xBF], "%PDF-1.7")), "a little junk first")
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.docx", header: header([0x50, 0x4B, 0x03, 0x04])))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.mp4", header: header([0, 0, 0, 0x18], "ftypisom")))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.mov", header: header([0, 0, 0, 0x08], "wide")))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.mp3", header: header([], "ID3\u{4}")))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.mp3", header: header([0xFF, 0xFB, 0x90])))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.heic", header: header([0, 0, 0, 0x18], "ftypmif1\u{0}\u{0}\u{0}\u{0}mif1heic")))
    }

    func testSignaturesThatDont() {
        let html = header([], "<html><script>")
        XCTAssertEqual(ReceivedFileCheck.typeRefusal(filename: "a.png", header: html), .wrongType("png"))
        XCTAssertEqual(ReceivedFileCheck.typeRefusal(filename: "a.pdf", header: html), .wrongType("pdf"))
        XCTAssertEqual(ReceivedFileCheck.typeRefusal(filename: "a.xlsx", header: html), .wrongType("xlsx"))
        XCTAssertEqual(ReceivedFileCheck.typeRefusal(filename: "a.webp", header: header([], "RIFF\u{0}\u{0}\u{0}\u{0}WAVE")), .wrongType("webp"))
        XCTAssertEqual(ReceivedFileCheck.typeRefusal(filename: "a.heic", header: header([0, 0, 0, 0x14], "ftypisom\u{0}\u{0}\u{0}\u{0}mp41")), .wrongType("heic"))
        XCTAssertEqual(ReceivedFileCheck.typeRefusal(filename: "a.jpg", header: Data()), .wrongType("jpg"), "an empty file isn't a JPEG")
        XCTAssertEqual(ReceivedFileCheck.Refusal.wrongType("png").reason, "not a PNG file")
    }

    func testFormatsWithoutASignaturePass() {
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "notes.txt", header: header([0x00, 0x01])))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "a.svg", header: header([], "<svg")))
        XCTAssertNil(ReceivedFileCheck.typeRefusal(filename: "upload-3", header: Data()))
    }

    func testVirusTotalAnswers() {
        let flagged = Data(#"{"data":{"attributes":{"last_analysis_stats":{"harmless":60,"malicious":3,"suspicious":1}}}}"#.utf8)
        XCTAssertEqual(VirusTotal.verdict(status: 200, body: flagged), .malicious(3))
        XCTAssertEqual(VirusTotal.verdict(status: 200, body: flagged).refusal, .virusTotal(3))
        let clean = Data(#"{"data":{"attributes":{"last_analysis_stats":{"harmless":60,"malicious":0}}}}"#.utf8)
        XCTAssertEqual(VirusTotal.verdict(status: 200, body: clean), .clean)
        XCTAssertNil(VirusTotal.verdict(status: 200, body: clean).refusal)
        XCTAssertEqual(VirusTotal.verdict(status: 404, body: Data(#"{"error":{"code":"NotFoundError"}}"#.utf8)), .unknown)
        XCTAssertEqual(VirusTotal.verdict(status: 429, body: Data()), .rateLimited)
        XCTAssertEqual(VirusTotal.verdict(status: 401, body: Data()), .failed("HTTP 401"))
        XCTAssertEqual(VirusTotal.verdict(status: 200, body: Data("{}".utf8)), .failed("unreadable answer"))
        for verdict in [VirusTotal.Verdict.unknown, .rateLimited, .failed("x")] { XCTAssertNil(verdict.refusal, "lets the file through") }
        XCTAssertEqual(VirusTotal.lookupURL(sha256: "ABC")?.absoluteString, "https://www.virustotal.com/api/v3/files/abc")
    }

    func testRefusedLine() {
        XCTAssertNil(ReceivedFileCheck.refusedLine([]))
        XCTAssertEqual(ReceivedFileCheck.refusedLine([.wrongType("png")]), "1 file was refused (not a PNG file)")
        XCTAssertEqual(ReceivedFileCheck.refusedLine([.virusTotal(5)]), "1 file was refused (VirusTotal: flagged by 5 engines)")
        XCTAssertEqual(ReceivedFileCheck.refusedLine([.virusTotal(5), .wrongType("pdf")]), "2 files were refused")
    }
}
