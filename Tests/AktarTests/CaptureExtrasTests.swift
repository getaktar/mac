import XCTest

/// docs/capture-editor.md: sensitive info (AKT-57) against
/// docs/sensitive-info-vectors.json, the scrolling capture's stitcher
/// (AKT-56) against docs/scrolling-capture-vectors.json, and step
/// capture's guide (AKT-61) with the share page's notes and steps.
final class CaptureExtrasTests: XCTestCase {
    private func vectors(_ name: String) throws -> SyncJSON {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        let json = try XCTUnwrap(SyncJSON.parse(Data(contentsOf: url)))
        XCTAssertEqual(json["version"]?.intValue, 1)
        return json
    }

    // MARK: - Sensitive info

    func testSensitiveVectorsKindsAndPatternsMatchTheCode() throws {
        let json = try vectors("sensitive-info-vectors")
        let kinds = try XCTUnwrap(json["kinds"]?.arrayValue).compactMap(\.stringValue)
        XCTAssertEqual(kinds, SensitiveInfo.Kind.allCases.map(\.rawValue))
        let patterns = try XCTUnwrap(json["patterns"]?.objectValue)
        for kind in SensitiveInfo.Kind.allCases {
            XCTAssertEqual(patterns[kind.rawValue]?.stringValue, kind.pattern, kind.rawValue)
        }
    }

    func testSensitiveVectors() throws {
        let cases = try XCTUnwrap(vectors("sensitive-info-vectors")["cases"]?.arrayValue)
        XCTAssertGreaterThan(cases.count, 20)
        for vector in cases {
            let name = vector["name"]?.stringValue ?? "?"
            let text = try XCTUnwrap(vector["textParts"]?.arrayValue).compactMap(\.stringValue).joined()
            let matches = SensitiveInfo.matches(in: text)
            let expected = try XCTUnwrap(vector["expect"]?.arrayValue)
            XCTAssertEqual(matches.count, expected.count, name)
            for (match, want) in zip(matches, expected) {
                XCTAssertEqual(match.kind.rawValue, want["kind"]?.stringValue, name)
                XCTAssertEqual(match.start, Int(want["start"]?.intValue ?? -1), name)
                XCTAssertEqual(match.end, Int(want["end"]?.intValue ?? -1), name)
            }
            XCTAssertEqual(SensitiveInfo.masked(text, matches: matches), vector["masked"]?.stringValue, name)
        }
    }

    func testRecognizedTextJoinsLabelWords() throws {
        let json = try XCTUnwrap(vectors("sensitive-info-vectors")["recognizedText"])
        XCTAssertEqual(json["pattern"]?.stringValue, SensitiveInfo.labelWordsPattern)
        XCTAssertEqual(json["names"]?.stringValue, SensitiveInfo.labelNamesPattern)
        let cases = try XCTUnwrap(json["cases"]?.arrayValue)
        XCTAssertGreaterThan(cases.count, 5)
        for vector in cases {
            let text = try XCTUnwrap(vector["text"]?.stringValue)
            XCTAssertEqual(SensitiveInfo.joiningLabelWords(text), vector["joined"]?.stringValue, text)
        }
        // What Windows read in device QA: found once joined.
        let line = "AWS SECRET ACCESS KEY:" + "wJalrXUtnFEMI/K7MDENG"
        XCTAssertTrue(SensitiveInfo.matches(in: line).isEmpty)
        XCTAssertEqual(SensitiveInfo.matches(in: SensitiveInfo.joiningLabelWords(line)).map(\.kind), [.labelledSecret])
    }

    func testSensitiveSummaryCountsByCategory() {
        let summary = SensitiveInfo.counts([.awsAccessKey, .email, .githubToken])
        XCTAssertEqual(summary.map(\.0), [.apiKey, .email])
        XCTAssertEqual(summary.map(\.1), [2, 1])
        XCTAssertTrue(SensitiveInfo.luhn("4111111111111111"))
        XCTAssertFalse(SensitiveInfo.luhn("4111111111111112"))
        XCTAssertTrue(SensitiveInfo.ibanValid("DE89370400440532013000"))
    }

    func testPixelationIsPaddedAndMapsExportPixelsToTheImage() throws {
        var document = CaptureDocument(width: 400, height: 300, scale: 1)
        SensitiveRedaction.addPixelation(over: [CGRect(x: 10, y: 20, width: 100, height: 12), CGRect(x: 390, y: 290, width: 30, height: 30), CGRect(x: 900, y: 900, width: 5, height: 5)], to: &document, exported: false)
        XCTAssertEqual(document.items.count, 2)
        XCTAssertEqual(document.items.map(\.type), ["pixelate", "pixelate"])
        XCTAssertEqual(document.items[0].box, CGRect(x: 6, y: 16, width: 108, height: 20))
        // Cut at the image's edge.
        XCTAssertEqual(document.items[1].box, CGRect(x: 386, y: 286, width: 14, height: 14))
        XCTAssertNotEqual(document.items[0].id, document.items[1].id)
        // The block is the padded height, at least the editor's 12.
        XCTAssertEqual(document.items[0].number("block"), 20)
        XCTAssertEqual(document.items[1].number("block"), 14)
        XCTAssertEqual(SensitiveRedaction.block(forHeight: 5), 12)

        // An export with a crop and a backdrop: the box is moved back.
        var cropped = CaptureDocument(width: 400, height: 300, scale: 1)
        cropped.crop = CGRect(x: 100, y: 50, width: 200, height: 100)
        cropped.backdrop = Backdrop(kind: .solid, colors: ["#FFFFFF"], padding: 64, aspect: .auto)
        SensitiveRedaction.addPixelation(over: [CGRect(x: 64 + 10, y: 64 + 10, width: 20, height: 10)], to: &cropped, exported: true)
        XCTAssertEqual(cropped.items.first?.box, CGRect(x: 106, y: 56, width: 28, height: 18))
    }

    func testVisionBoxToPixels() {
        let box = SensitiveRedaction.pixelBox(CGRect(x: 0.1, y: 0.8, width: 0.5, height: 0.1), width: 1000, height: 500)
        XCTAssertEqual(box.minX, 100, accuracy: 0.001)
        XCTAssertEqual(box.minY, 50, accuracy: 0.001)
        XCTAssertEqual(box.width, 500, accuracy: 0.001)
        XCTAssertEqual(box.height, 50, accuracy: 0.001)
    }

    // MARK: - Scrolling capture

    /// The vectors' page pixel.
    private static func gray(_ x: Int, _ y: Int) -> UInt8 {
        let x = UInt64(x), y = UInt64(y)
        let value = (x &* 73_856_093) ^ (y &* 19_349_663) ^ ((x &* y) &* 83_492_791)
        return UInt8(value % 256)
    }

    private static func frame(direction: ScrollDirection, width: Int, height: Int, sticky: Int, offset: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let value: UInt8
                if direction == .vertical {
                    value = y < sticky ? gray(x, 1_000_000 + y) : gray(x, offset + (y - sticky))
                } else {
                    value = x < sticky ? gray(1_000_000 + x, y) : gray(offset + (x - sticky), y)
                }
                pixels[y * width + x] = value
            }
        }
        return pixels
    }

    func testScrollingVectors() throws {
        let cases = try XCTUnwrap(vectors("scrolling-capture-vectors")["cases"]?.arrayValue)
        XCTAssertFalse(cases.isEmpty)
        for vector in cases {
            let name = vector["name"]?.stringValue ?? "?"
            let direction = try XCTUnwrap(vector["direction"]?.stringValue.flatMap(ScrollDirection.init(rawValue:)), name)
            let width = Int(vector["width"]?.intValue ?? 0), height = Int(vector["height"]?.intValue ?? 0)
            let sticky = Int(vector["sticky"]?.intValue ?? 0)
            let offsets = try XCTUnwrap(vector["offsets"]?.arrayValue).compactMap(\.intValue).map(Int.init)
            var stitcher = ScrollStitcher()
            for offset in offsets {
                let pixels = Self.frame(direction: direction, width: width, height: height, sticky: sticky, offset: offset)
                if stitcher.add(GrayFrame(width: width, height: height, pixels: pixels, direction: direction)) == .noOverlap { break }
            }
            let expect = try XCTUnwrap(vector["expect"], name)
            XCTAssertEqual(stitcher.deltas, try XCTUnwrap(expect["deltas"]?.arrayValue).compactMap(\.intValue).map(Int.init), name)
            XCTAssertEqual(stitcher.framesUsed, Int(expect["framesUsed"]?.intValue ?? -1), name)
            XCTAssertEqual(stitcher.length, Int(expect["length"]?.intValue ?? -1), name)
            XCTAssertEqual(stitcher.stoppedEarly, expect["stoppedEarly"]?.boolValue, name)
            XCTAssertEqual(stitcher.leadingBand, sticky, name)
        }
    }

    /// The pieces put back together give the page: the header once, then
    /// the content as it was.
    func testScrollingPiecesRebuildThePage() {
        let width = 32, height = 100, sticky = 12
        let offsets = [0, 30, 55, 120]
        var stitcher = ScrollStitcher()
        var frames: [[UInt8]] = []
        for offset in offsets {
            let pixels = Self.frame(direction: .vertical, width: width, height: height, sticky: sticky, offset: offset)
            frames.append(pixels)
            stitcher.add(GrayFrame(width: width, height: height, pixels: pixels, direction: .vertical))
        }
        XCTAssertEqual(stitcher.length, 220)
        var result = [UInt8](repeating: 0, count: width * stitcher.length)
        for piece in stitcher.pieces(lines: height) {
            for line in piece.from..<piece.to {
                for x in 0..<width { result[(piece.at + line - piece.from) * width + x] = frames[piece.frame][line * width + x] }
            }
        }
        for y in 0..<stitcher.length {
            for x in 0..<width {
                let want = y < sticky ? Self.gray(x, 1_000_000 + y) : Self.gray(x, y - sticky)
                XCTAssertEqual(result[y * width + x], want, "\(x),\(y)")
                if result[y * width + x] != want { return }
            }
        }
    }

    /// A page that doesn't repeat every 256 rows (the vectors' does).
    private static func page(_ x: Int, _ y: Int) -> UInt8 {
        var z = UInt64(x) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(y) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 30)) &* 0x94D0_49BB_1331_11EB
        return UInt8(truncatingIfNeeded: z ^ (z >> 31))
    }

    private static func pageFrame(width: Int, height: Int, offset: Int) -> GrayFrame {
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { pixels[y * width + x] = page(x, offset + y) } }
        return GrayFrame(width: width, height: height, pixels: pixels, direction: .vertical)
    }

    func testScrollingStopsAtTheMaximumLength() {
        var stitcher = ScrollStitcher()
        let width = 16, height = 400
        var offset = 0
        var outcome: ScrollStitcher.Outcome = .started
        while offset < 40_000 {
            outcome = stitcher.add(Self.pageFrame(width: width, height: height, offset: offset))
            if outcome == .tooLong { break }
            offset += 300
        }
        XCTAssertEqual(outcome, .tooLong)
        XCTAssertLessThanOrEqual(stitcher.length, ScrollStitcher.maxLength)
        XCTAssertTrue(stitcher.stoppedEarly)
    }

    func testScrollingBackEndsTheCapture() {
        var stitcher = ScrollStitcher()
        var outcomes: [ScrollStitcher.Outcome] = []
        for offset in [0, 50, 20, 90] {
            outcomes.append(stitcher.add(Self.pageFrame(width: 32, height: 120, offset: offset)))
        }
        XCTAssertEqual(outcomes, [.started, .appended(50), .noOverlap, .noOverlap])
        XCTAssertEqual(stitcher.deltas, [50])
        XCTAssertTrue(stitcher.stoppedEarly)
    }

    /// A list whose rows repeat their colours every 10 rows and differ only
    /// in a small "number" (found on the M2: a jump past the visible area
    /// matched a row 10 further on and rows went missing).
    private static func listFrame(offset: Int, height: Int = 360) -> GrayFrame {
        let width = 512, rowHeight = 36
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let pageY = offset + y
            let row = pageY / rowHeight, inRow = pageY % rowHeight
            let background = UInt8(150 + (row % 10) * 9)
            for x in 0..<width {
                var value = background
                // The number: a few dark bits of the row's index.
                if inRow >= 8, inRow < 28, x >= 16, x < 64 {
                    let bit = (x - 16) / 8
                    if (row >> bit) & 1 == 1 { value = 30 }
                }
                pixels[y * width + x] = value
            }
        }
        return GrayFrame(width: width, height: height, pixels: pixels, direction: .vertical)
    }

    func testScrollingRepeatingRowsNeedTheirNumbersToMatch() {
        var stitcher = ScrollStitcher()
        XCTAssertEqual(stitcher.add(Self.listFrame(offset: 0)), .started)
        XCTAssertEqual(stitcher.add(Self.listFrame(offset: 100)), .appended(100))
        // 900 px on: no real overlap, only rows that look alike 10 rows on.
        XCTAssertEqual(stitcher.add(Self.listFrame(offset: 1000)), .noOverlap)
        XCTAssertEqual(stitcher.deltas, [100])
    }

    // MARK: - Step capture

    func testStepsGuideMarkdownAndCaptions() {
        let guide = StepsGuide(title: "  Set up  ", notes: ["Open Settings\nthen Capture", "", String(repeating: "x", count: 600)], copyMarkdown: true)
        XCTAssertEqual(guide.title, "Set up")
        XCTAssertEqual(guide.notes[0], "Open Settings then Capture")
        XCTAssertNil(guide.note(at: 1))
        XCTAssertEqual(guide.notes[2].count, 500)
        let markdown = guide.markdown(pageLink: "https://x.test/p.html", files: [(0, "https://x.test/1.png"), (1, "https://x.test/2.png")])
        XCTAssertEqual(markdown, "# Set up\n\nhttps://x.test/p.html\n\n## 1. Open Settings then Capture\n\n![](https://x.test/1.png)\n\n## 2.\n\n![](https://x.test/2.png)\n")
        XCTAssertFalse(StepsGuide(title: "", notes: []).title.isEmpty)
    }

    func testSharePageNotesAndSteps() throws {
        let files = [
            SharePage.File(name: "a.png", url: "https://x.test/a.png", size: 10, type: "image/png", note: "Open <b>it</b>\nnow"),
            SharePage.File(name: "b.png", url: "https://x.test/b.png", size: 20, type: "image/png", note: String(repeating: "y", count: 600)),
        ]
        var page = SharePage(kind: .gallery, lang: "en", created: Date(timeIntervalSince1970: 0), files: files)
        // Without title and steps: as before (no note keys when absent).
        let plain = SharePages.dataJSON(SharePage(kind: .gallery, lang: "en", created: Date(timeIntervalSince1970: 0), files: files.map { var f = $0; f.note = nil; return f }))
        XCTAssertFalse(plain.contains("note"))
        XCTAssertFalse(plain.contains("steps"))
        page.title = "Steps 1"
        page.steps = true
        let json = SharePages.dataJSON(page)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(object["steps"] as? Bool, true)
        XCTAssertEqual(object["title"] as? String, "Steps 1")
        let written = try XCTUnwrap(object["files"] as? [[String: Any]])
        XCTAssertEqual(written[0]["note"] as? String, "Open <b>it</b>\nnow")
        XCTAssertEqual((written[1]["note"] as? String)?.count, 500)
        XCTAssertTrue(json.hasSuffix(#","title":"Steps 1","steps":true}"#))
        XCTAssertEqual(SharePages.head(for: page).title, "Steps 1")
    }
}
