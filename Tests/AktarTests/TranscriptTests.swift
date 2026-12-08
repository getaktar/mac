import XCTest

/// Local transcripts (docs/local-transcripts.md): the WebVTT writer against
/// the shared vectors, the page data rewrite, and which uploads qualify.
final class TranscriptTests: XCTestCase {
    // MARK: - WebVTT

    func testSharedVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "transcript-vtt-vectors", withExtension: "json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let cases = try XCTUnwrap(root["cases"] as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for vector in cases {
            let name = vector["name"] as? String ?? "?"
            let segments = try XCTUnwrap(vector["segments"] as? [[String: Any]]).map { item in
                TranscriptSegment(
                    start: (item["start"] as? NSNumber)?.doubleValue ?? 0,
                    end: (item["end"] as? NSNumber)?.doubleValue ?? 0,
                    text: item["text"] as? String ?? ""
                )
            }
            XCTAssertEqual(WebVTT.write(segments), vector["vtt"] as? String, name)
        }
    }

    func testTimestampsAndEscaping() {
        XCTAssertEqual(WebVTT.timestamp(0), "00:00:00.000")
        XCTAssertEqual(WebVTT.timestamp(3661.5), "01:01:01.500")
        XCTAssertEqual(WebVTT.timestamp(1.0004), "00:00:01.000")
        XCTAssertEqual(WebVTT.timestamp(1.0005), "00:00:01.001")
        XCTAssertEqual(WebVTT.escape("a --> b & <c>"), "a --&gt; b &amp; &lt;c&gt;")
        XCTAssertEqual(WebVTT.unescape("a --&gt; b &amp; &lt;c&gt;"), "a --> b & <c>")
    }

    func testReadingBackWhatWasWritten() {
        let segments = [
            TranscriptSegment(start: 0, end: 2, text: "Hello there."),
            TranscriptSegment(start: 2.5, end: 9, text: "A slow speaker says this line and then pauses before saying the next words & more."),
        ]
        let cues = WebVTT.parse(WebVTT.write(segments))
        XCTAssertEqual(cues.map(\.text), WebVTT.cues(segments).map(\.text))
        XCTAssertEqual(cues.first?.start, 0)
        XCTAssertEqual(cues.first?.end, 2)
        XCTAssertTrue(cues.map(\.text).joined(separator: " ").hasSuffix("next words & more."))
        XCTAssertEqual(WebVTT.timestampedText(Array(cues.prefix(1))), "[00:00:00] Hello there.\n")
        // Another app's file: identifiers, settings and a NOTE block.
        let other = "WEBVTT\n\nNOTE made elsewhere\n\n1\n00:01.000 --> 00:02.500 align:start\nHi\n"
        XCTAssertEqual(WebVTT.parse(other), [TranscriptCue(start: 1, end: 2.5, lines: ["Hi"])])
        XCTAssertEqual(WebVTT.write([]), "WEBVTT\n")
    }

    func testWordsAreGroupedIntoSegments() {
        let words = [
            TranscriptWords.Word(start: 0, duration: 0.4, text: "Hello"),
            TranscriptWords.Word(start: 0.5, duration: 0.4, text: "there."),
            TranscriptWords.Word(start: 1, duration: 0.3, text: "Next"),
            TranscriptWords.Word(start: 1.4, duration: 0.3, text: "one"),
            TranscriptWords.Word(start: 4, duration: 0.5, text: "later"),
        ]
        let segments = TranscriptWords.segments(words)
        XCTAssertEqual(segments.map(\.text), ["Hello there.", "Next one", "later"])
        XCTAssertEqual(segments[0].start, 0)
        XCTAssertEqual(segments[0].end, 0.9, accuracy: 0.0001)
        let long = (0..<30).map { TranscriptWords.Word(start: Double($0) * 0.5, duration: 0.4, text: "word") }
        XCTAssertTrue(TranscriptWords.segments(long).allSatisfy { $0.end - $0.start <= 7 })
    }

    // MARK: - Page data

    private func page(files: [SharePage.File], kind: SharePage.Kind = .file) throws -> String {
        let template = try XCTUnwrap(SharePages.bundledTemplate())
        var page = SharePage(kind: kind, lang: "en", created: Date(timeIntervalSince1970: 1_800_000_000), files: files)
        page.title = kind == .gallery ? "A <b> & \u{2028} title" : nil
        return SharePages.build(page, template: template)
    }

    private let caption = SharePage.Caption(url: "https://cdn.test/v/clip%20one.mp4.vtt", lang: "en-US", label: "English")

    func testAddingAndRemovingCaptionsLeavesTheRestAlone() throws {
        let video = SharePage.File(name: "clip one.mp4", url: "https://cdn.test/v/clip%20one.mp4", size: 10, type: "video/mp4", thumb: "https://cdn.test/t.webp")
        let original = try page(files: [video])
        let added = try XCTUnwrap(SharePages.settingCaptions([caption], forFileKey: "v/clip one.mp4", inPageHTML: original))
        var withCaptions = video
        withCaptions.captions = [caption]
        // The same bytes as a page written with the captions from the start.
        XCTAssertEqual(added, try page(files: [withCaptions]))
        XCTAssertTrue(added.contains(#""thumb":"https://cdn.test/t.webp","captions":[{"url":"https://cdn.test/v/clip%20one.mp4.vtt","lang":"en-US","label":"English"}]"#))
        XCTAssertEqual(SharePages.captions(forFileKey: "v/clip one.mp4", inPageHTML: added), [caption])
        // Setting them again doesn't add a second entry; removing gives the
        // original page back, byte for byte.
        XCTAssertEqual(SharePages.settingCaptions([caption], forFileKey: "v/clip one.mp4", inPageHTML: added), added)
        XCTAssertEqual(SharePages.settingCaptions(nil, forFileKey: "v/clip one.mp4", inPageHTML: added), original)
        XCTAssertEqual(SharePages.settingCaptions([], forFileKey: "v/clip one.mp4", inPageHTML: added), original)
        // A key the page doesn't list, and HTML that isn't a page.
        XCTAssertNil(SharePages.settingCaptions([caption], forFileKey: "one.mp4.x", inPageHTML: original))
        XCTAssertNil(SharePages.settingCaptions([caption], forFileKey: "v/clip one.mp4", inPageHTML: "<html></html>"))
    }

    func testGalleryEntryGetsCaptionsBeforeItsNote() throws {
        let image = SharePage.File(name: "a.png", url: "https://cdn.test/a.png", size: 1, type: "image/png", thumb: nil, note: "First")
        var video = SharePage.File(name: "b.mp4", url: "https://bucket.test/b.mp4?X-Amz-Signature=abc", size: 2, type: "video/mp4", thumb: nil)
        video.note = "Second <step>"
        let original = try page(files: [image, video], kind: .gallery)
        let added = try XCTUnwrap(SharePages.settingCaptions([caption], forFileKey: "b.mp4", inPageHTML: original))
        var expected = video
        expected.captions = [caption]
        XCTAssertEqual(added, try page(files: [image, expected], kind: .gallery))
        XCTAssertTrue(added.contains(#""captions":[{"url":"https://cdn.test/v/clip%20one.mp4.vtt","lang":"en-US","label":"English"}],"note":"Second "#
                                     + "\\u003cstep\\u003e\""))
        XCTAssertNil(SharePages.captions(forFileKey: "a.png", inPageHTML: added))
        XCTAssertEqual(SharePages.settingCaptions(nil, forFileKey: "b.mp4", inPageHTML: added), original)
    }

    func testOrderedJSONRoundTrips() throws {
        let json = #"{"v":1,"z":null,"a":[true,false,-3,"\u003c\"\\\n\ud83d\ude00"],"o":{}}"#
        let parsed = try XCTUnwrap(JSJSON.parse(json))
        XCTAssertEqual(parsed.serialized, #"{"v":1,"z":null,"a":[true,false,-3,"<\"\\\n😀"],"o":{}}"#)
        XCTAssertNil(JSJSON.parse(#"{"a":1.5}"#))
        XCTAssertNil(JSJSON.parse(#"{"a":1"#))
        XCTAssertNil(JSJSON.parse(#"[1,]x"#))
    }

    // MARK: - Eligibility

    private func problem(_ type: String = "video/mp4", name: String = "a.mp4", encrypted: Bool = false, request: Bool = false,
                         shareOnce: Bool = false, trashed: Bool = false, supports: Bool = true) -> TranscriptEligibility.Problem? {
        TranscriptEligibility.problem(mimeType: type, filename: name, isEncrypted: encrypted, isRequestFile: request,
                                      isShareOnce: shareOnce, isTrashed: trashed, destinationSupports: supports)
    }

    func testEligibility() {
        XCTAssertNil(problem())
        XCTAssertNil(problem("audio/mpeg", name: "a.mp3"))
        XCTAssertNil(problem("application/octet-stream", name: "talk.MOV"))
        XCTAssertNil(problem("video/quicktime; codecs=x", name: "x"))
        XCTAssertEqual(problem("image/png", name: "a.png"), .notMedia)
        XCTAssertEqual(problem("application/octet-stream", name: "a.bin"), .notMedia)
        XCTAssertEqual(problem(encrypted: true), .encrypted)
        XCTAssertEqual(problem(request: true), .requestFile)
        XCTAssertEqual(problem(shareOnce: true), .shareOnce)
        XCTAssertEqual(problem(trashed: true), .trashed)
        XCTAssertEqual(problem(supports: false), .unsupportedDestination)
        XCTAssertNil(TranscriptEligibility.problem(duration: 7200))
        XCTAssertEqual(TranscriptEligibility.problem(duration: 7200.5), .tooLong)
        XCTAssertEqual(TranscriptEligibility.transcriptKey(forFileKey: "2026/12/a.mp4"), "2026/12/a.mp4.vtt")
    }

    func testLanguageLabels() {
        XCTAssertEqual(TranscriptLanguage.label(for: "en-US"), "English")
        XCTAssertEqual(TranscriptLanguage.label(for: "tr-TR"), "Türkçe")
        XCTAssertEqual(TranscriptLanguage.label(for: "de"), "Deutsch")
        XCTAssertEqual(TranscriptLanguage.tag(Locale(identifier: "en_US")), "en-US")
    }

    // MARK: - Following the file

    func testCaptionsGoWithTheirFileInTheTrash() {
        XCTAssertTrue(Trash.isCompanion(".aktar-trash/2026-12-01/a.mp4.vtt", of: ".aktar-trash/2026-12-01/a.mp4"))
        let objects = [
            BucketObject(key: ".aktar-trash/2026-12-01/a.mp4", size: 10, lastModified: nil),
            BucketObject(key: ".aktar-trash/2026-12-01/a.mp4.vtt", size: 1, lastModified: nil),
            BucketObject(key: ".aktar-trash/2026-12-01/b.vtt", size: 1, lastModified: nil),
        ]
        XCTAssertEqual(Set(Trash.listed(objects).map(\.entry.originalKey)), ["a.mp4", "b.vtt"])
    }

    @MainActor
    func testTranscriptFieldsTravelWithHistorySync() throws {
        let record = UploadRecord(localFilename: "a.mp4", objectKey: "a.mp4", publicURLString: "https://x.test/a.mp4", destinationID: UUID(), destinationName: "d", mimeType: "video/mp4", byteSize: 1)
        record.transcriptKey = "a.mp4.vtt"
        record.transcriptLang = "en-US"
        let value = SyncHistory.fileValue(record)
        XCTAssertEqual(value["transcriptKey"]?.stringValue, "a.mp4.vtt")
        XCTAssertEqual(value["transcriptLang"]?.stringValue, "en-US")
        XCTAssertTrue(SyncHistory.fileFields.contains("transcriptKey"))
        let copy = UploadRecord(localFilename: "", objectKey: "", publicURLString: "", destinationID: UUID(), destinationName: "", mimeType: "", byteSize: 0)
        SyncHistory.apply(file: value, to: copy, required: try XCTUnwrap(SyncHistory.required(value)))
        XCTAssertEqual(copy.transcriptKey, "a.mp4.vtt")
        XCTAssertEqual(copy.transcriptLang, "en-US")
        record.transcriptKey = nil
        record.transcriptLang = nil
        XCTAssertNil(SyncHistory.fileValue(record)["transcriptKey"])
    }

    @MainActor
    func testGalleryBuilderWritesCaptions() async throws {
        let destination = BulkDestination(id: UUID(), name: "R2", kind: .s3, capabilities: StorageCapabilities(preset: .cloudflareR2), expiryDurations: [])
        let member = LibraryGalleryBuilder.Member(
            id: UUID(), name: "a.mp4", size: 1, mimeType: "video/mp4", destination: destination, objectKey: "a.mp4",
            publicURL: "https://cdn.test/a.mp4", thumbnailURL: nil, expiresAt: nil, transcriptKey: "a.mp4.vtt", transcriptLang: "tr"
        )
        let (files, _) = try await LibraryGalleryBuilder.files(
            [member],
            keyLink: { _ in (URL(string: "https://cdn.test/a.mp4")!, nil) },
            bucketThumbnail: { _ in nil },
            captionLink: { URL(string: "https://cdn.test/" + ($0.transcriptKey ?? "")) }
        )
        XCTAssertEqual(files.first?.captions, [SharePage.Caption(url: "https://cdn.test/a.mp4.vtt", lang: "tr", label: "Türkçe")])
    }
}
