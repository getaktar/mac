import XCTest

/// docs/checks-and-extras.md, part 4 (AKT-129): border and shadow in the
/// canvas, Combine's layout and Split's parts. The expected values are the
/// desktop app's tests (captures/document.rs and captures/combine.rs), so
/// both apps place things the same way.
final class BorderCombineTests: XCTestCase {
    private func canvas(border: CaptureBorder? = nil, shadow: CaptureShadow? = nil, backdrop: Backdrop? = nil) -> CaptureDocument.Canvas {
        var document = CaptureDocument(width: 100, height: 50, scale: 1)
        document.border = border
        document.shadow = shadow
        document.backdrop = backdrop
        return document.canvas
    }

    private func assertCanvas(_ canvas: CaptureDocument.Canvas, _ width: Int, _ height: Int, _ x: Int, _ y: Int, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual([canvas.width, canvas.height, canvas.contentX, canvas.contentY], [width, height, x, y], file: file, line: line)
    }

    func testOutsideBorderGrowsTheCanvas() {
        assertCanvas(canvas(border: CaptureBorder(width: 8, position: .outside)), 116, 66, 8, 8)
        assertCanvas(canvas(border: CaptureBorder(width: 8, position: .inside)), 100, 50, 0, 0)
        var backdrop = Backdrop(kind: .solid, colors: ["#FFFFFF"])
        backdrop.padding = 10
        assertCanvas(canvas(border: CaptureBorder(width: 8, position: .outside), backdrop: backdrop), 136, 86, 18, 18)
    }

    func testShadowAddsItsMarginsWithoutABackdrop() {
        let shadow = CaptureShadow(offsetX: 0, offsetY: 12, blur: 30, opacity: 0.4)
        assertCanvas(canvas(shadow: shadow), 160, 110, 30, 18)
        assertCanvas(canvas(border: CaptureBorder(width: 2, position: .outside), shadow: shadow), 164, 114, 32, 20)
        assertCanvas(canvas(shadow: CaptureShadow(offsetX: -50, offsetY: 0, blur: 10, opacity: 1)), 160, 70, 60, 10)
        var backdrop = Backdrop(kind: .solid, colors: ["#FFFFFF"])
        backdrop.padding = 10
        assertCanvas(canvas(shadow: shadow, backdrop: backdrop), 120, 70, 10, 10)
    }

    func testBorderAndShadowRoundTripAndClamp() throws {
        var document = CaptureDocument(width: 10, height: 10, scale: 1)
        var border = CaptureBorder(width: 8, color: "#FF0000", position: .outside, cornerRadius: 6)
        border.width = 99
        document.border = border
        document.shadow = CaptureShadow()
        let parsed = try CaptureDocument.parse(document.data())
        XCTAssertEqual(parsed.border?.pixels, 40)
        XCTAssertEqual(parsed.border?.color, "#FF0000")
        XCTAssertEqual(parsed.border?.position, .outside)
        XCTAssertEqual(parsed.shadow?.blur, 30)
        XCTAssertEqual(parsed.shadow?.offsetY, 12)
        // An unknown position reads as inside, like the desktop app.
        XCTAssertEqual(CaptureBorder(fields: ["position": .string("middle")]).position, .inside)
    }

    func testRenderedSizeMatchesTheCanvas() throws {
        let context = try XCTUnwrap(CaptureImageIO.context(width: 100, height: 50))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 50))
        let image = try XCTUnwrap(context.makeImage())
        var document = CaptureDocument(width: 100, height: 50, scale: 1)
        document.border = CaptureBorder(width: 2, color: "#0000FF", position: .outside)
        document.shadow = CaptureShadow(offsetX: 0, offsetY: 12, blur: 30, opacity: 0.4)
        let rendered = try XCTUnwrap(CaptureRenderer.render(document, image: image))
        XCTAssertEqual([rendered.width, rendered.height], [164, 114])
    }

    func testImageLayerSources() {
        XCTAssertTrue(CaptureDocument.isLayerSource("layers/i1.png"))
        XCTAssertFalse(CaptureDocument.isLayerSource("layers/../original.png"))
        XCTAssertFalse(CaptureDocument.isLayerSource("layers/.hidden"))
        XCTAssertFalse(CaptureDocument.isLayerSource("/etc/passwd"))
        XCTAssertFalse(CaptureDocument.isLayerSource("layers/"))
        XCTAssertFalse(CaptureDocument.isLayerSource("layers/" + String(repeating: "a", count: 65)))
        var document = CaptureDocument(width: 10, height: 10, scale: 1)
        document.items.append(CaptureItem(id: "i1", kind: .image, fields: ["src": .string("layers/i1.png")]))
        document.items.append(CaptureItem(id: "i2", kind: .image, fields: ["src": .string("../x.png")]))
        XCTAssertEqual(document.layerSources, ["layers/i1.png"])
    }

    // MARK: - Combine

    private func options(_ arrangement: CombineLayout.Arrangement, _ gap: Int, _ align: CombineLayout.Align) -> CombineLayout.Options {
        CombineLayout.Options(arrangement: arrangement, gap: gap, background: "#FFFFFF", align: align)
    }

    private func frames(_ placement: CombineLayout.Placement) -> [[Int]] {
        placement.frames.map { [Int($0.minX), Int($0.minY), Int($0.width), Int($0.height)] }
    }

    func testSideBySideAlignsVerticallyWithTheGapAround() {
        let sizes = [(width: 100, height: 50), (width: 40, height: 80)]
        let placed = CombineLayout.layout(sizes, options: options(.horizontal, 10, .center))
        XCTAssertEqual([placed.width, placed.height], [170, 100])
        XCTAssertEqual(frames(placed), [[10, 25, 100, 50], [120, 10, 40, 80]])
        XCTAssertEqual(frames(CombineLayout.layout(sizes, options: options(.horizontal, 0, .end))), [[0, 30, 100, 50], [100, 0, 40, 80]])
        XCTAssertEqual(frames(CombineLayout.layout(sizes, options: options(.horizontal, 0, .start))), [[0, 0, 100, 50], [100, 0, 40, 80]])
    }

    func testStackedAlignsHorizontally() {
        let placed = CombineLayout.layout([(width: 100, height: 50), (width: 40, height: 80)], options: options(.vertical, 4, .end))
        XCTAssertEqual([placed.width, placed.height], [108, 142])
        XCTAssertEqual(frames(placed), [[4, 4, 100, 50], [64, 58, 40, 80]])
    }

    func testGridIsAsSquareAsItGets() {
        XCTAssertEqual([1, 2, 3, 4, 5, 9, 10, 20].map(CombineLayout.gridColumns), [1, 2, 2, 2, 3, 3, 4, 5])
        let sizes = [(width: 10, height: 10), (width: 20, height: 10), (width: 10, height: 30)]
        let placed = CombineLayout.layout(sizes, options: options(.grid, 0, .start))
        XCTAssertEqual([placed.width, placed.height], [30, 40])
        XCTAssertEqual(frames(placed), [[0, 0, 10, 10], [10, 0, 20, 10], [0, 10, 10, 30]])
        let centered = CombineLayout.layout(sizes, options: options(.grid, 0, .center))
        XCTAssertEqual(frames(centered)[0], [0, 0, 10, 10])
        XCTAssertEqual(frames(centered)[1], [10, 0, 20, 10])
    }

    func testHugeCombinationsAreScaledToFit() {
        let scale = CombineLayout.fitScale([(width: 10_000, height: 100), (width: 10_000, height: 100)], options: options(.horizontal, 0, .center))
        XCTAssertEqual(scale, 16_384.0 / 20_000.0, accuracy: 1e-9)
        XCTAssertEqual(CombineLayout.fitScale([(width: 10, height: 10), (width: 10, height: 10)], options: options(.grid, 8, .center)), 1)
    }

    // MARK: - Split

    func testGuidesMakePartsRowsFirst() {
        let parts = CombineLayout.parts(width: 100, height: 60, xs: [50], ys: [20, 40], name: "Shot")
        XCTAssertEqual(parts.count, 6)
        XCTAssertEqual(parts[0].rect, CGRect(x: 0, y: 0, width: 50, height: 20))
        XCTAssertEqual(parts[1].rect, CGRect(x: 50, y: 0, width: 50, height: 20))
        XCTAssertEqual(parts[5].rect, CGRect(x: 50, y: 40, width: 50, height: 20))
        XCTAssertEqual(parts[5].filename, "Shot 3-2.png")
        // Lines on the edge, outside, or repeated don't make empty parts.
        XCTAssertEqual(CombineLayout.parts(width: 100, height: 60, xs: [0, 100, 150, 30, 30], ys: [], name: "A").count, 2)
        // At most 10 x 10.
        let many = Array(1..<50)
        XCTAssertEqual(CombineLayout.parts(width: 100, height: 100, xs: many, ys: many, name: "A").count, 100)
    }
}
