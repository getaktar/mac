import AppKit
import XCTest

/// docs/capture-editor.md: the document format against the shared vectors
/// (docs/capture-editor-vectors.json), the export canvas, step numbering,
/// the editor's model and the renderer's blur and pixelate.
@MainActor
final class CaptureEditorTests: XCTestCase {
    // MARK: - Shared vectors

    private func vectorCases() throws -> [SyncJSON] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "capture-editor-vectors", withExtension: "json"))
        let json = try XCTUnwrap(SyncJSON.parse(Data(contentsOf: url)))
        XCTAssertEqual(json["version"]?.intValue, 1)
        let cases = try XCTUnwrap(json["cases"]?.arrayValue)
        XCTAssertFalse(cases.isEmpty)
        return cases
    }

    func testVectorsParseAndSerialiseToEqualJSON() throws {
        for vector in try vectorCases() {
            let name = vector["name"]?.stringValue ?? "?"
            let source = try XCTUnwrap(vector["document"], name)
            let document = try CaptureDocument(json: source)
            // Through bytes and back, as document.json is written.
            let reread = try CaptureDocument.parse(document.data())
            XCTAssertTrue(reread.json.sameValue(as: source), name)
            XCTAssertEqual(reread, document, name)
        }
    }

    func testVectorsDrawOnlyKnownItemsInOrder() throws {
        for vector in try vectorCases() {
            guard let expected = vector["expect"]?["drawnItemIds"]?.arrayValue else { continue }
            let document = try CaptureDocument(json: XCTUnwrap(vector["document"]))
            XCTAssertEqual(document.drawnItems.map(\.id), expected.compactMap(\.stringValue))
            // The unknown item is still there, untouched.
            XCTAssertTrue(document.items.contains { $0.type == "future-shape" && $0.fields["anything"]?["nested"] != nil })
        }
    }

    func testVectorsCanvas() throws {
        for vector in try vectorCases() {
            let name = vector["name"]?.stringValue ?? "?"
            let expected = try XCTUnwrap(vector["expect"]?["canvas"], name)
            let canvas = try CaptureDocument(json: XCTUnwrap(vector["document"])).canvas
            XCTAssertEqual(canvas.width, Int(expected["width"]?.intValue ?? -1), name)
            XCTAssertEqual(canvas.height, Int(expected["height"]?.intValue ?? -1), name)
            XCTAssertEqual(canvas.contentX, Int(expected["contentX"]?.intValue ?? -1), name)
            XCTAssertEqual(canvas.contentY, Int(expected["contentY"]?.intValue ?? -1), name)
        }
    }

    func testVectorsStepRenumbering() throws {
        var checked = 0
        for vector in try vectorCases() {
            guard let expect = vector["expect"]?["stepNumbersAfterDeleting"],
                  let id = expect["id"]?.stringValue, let numbers = expect["numbers"]?.objectValue else { continue }
            var document = try CaptureDocument(json: XCTUnwrap(vector["document"]))
            document.removeItems(ids: [id])
            for (stepID, number) in numbers {
                XCTAssertEqual(document.items.first { $0.id == stepID }?.stepNumber, Int(number.intValue ?? -1), stepID)
            }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0)
    }

    // MARK: - Document

    func testNewDocumentHasTheFormatAndWholeImage() throws {
        let document = CaptureDocument(width: 2880, height: 1800, scale: 2, now: Date(timeIntervalSince1970: 0))
        let json = document.json
        XCTAssertEqual(json["format"]?.stringValue, "aktar-capture")
        XCTAssertEqual(json["version"]?.intValue, 1)
        XCTAssertEqual(json["image"]?["width"]?.intValue, 2880)
        XCTAssertEqual(json["crop"], .null)
        XCTAssertEqual(json["backdrop"], .null)
        XCTAssertEqual(json["items"], .array([]))
        XCTAssertEqual(json["createdAt"]?.stringValue, "1970-01-01T00:00:00Z")
        XCTAssertEqual(document.canvas, CaptureDocument.Canvas(width: 2880, height: 1800, contentX: 0, contentY: 0, content: CGRect(x: 0, y: 0, width: 2880, height: 1800)))
    }

    func testNewerVersionOpensReadOnlyAndUnknownKeysStay() throws {
        let data = Data(##"{"format":"aktar-capture","version":2,"image":{"width":10,"height":10,"scale":1,"hdr":true},"crop":null,"backdrop":null,"items":[{"id":"a1","type":"arrow","from":[0,0],"to":[5,5],"color":"#FF3B30","width":4,"curve":0.5}],"layers":[1],"createdAt":"x","updatedAt":"y"}"##.utf8)
        let document = try CaptureDocument.parse(data)
        XCTAssertTrue(document.isReadOnly)
        let again = try XCTUnwrap(SyncJSON.parse(document.data()))
        XCTAssertTrue(again.sameValue(as: try XCTUnwrap(SyncJSON.parse(data))))

        let model = EditorModel(document: document)
        model.perform { $0.items.removeAll() }
        XCTAssertFalse(model.hasChanges)
    }

    func testNotADocumentIsRefused() {
        XCTAssertThrowsError(try CaptureDocument.parse(Data("[]".utf8)))
        XCTAssertThrowsError(try CaptureDocument.parse(Data(#"{"format":"other","image":{"width":1,"height":1}}"#.utf8)))
        XCTAssertThrowsError(try CaptureDocument.parse(Data("nope".utf8)))
    }

    func testCropIsClippedAndTheWholeImageIsNoCrop() {
        var document = CaptureDocument(width: 100, height: 50, scale: 1)
        document.crop = CGRect(x: 80, y: -10, width: 40, height: 30)
        XCTAssertEqual(document.crop, CGRect(x: 80, y: 0, width: 20, height: 20))
        document.crop = CGRect(x: 0, y: 0, width: 100, height: 50)
        XCTAssertNil(document.crop)
    }

    func testRectStrokeWidthDoesNotClashWithItsSize() {
        var item = CaptureItem(id: "r1", kind: .rect)
        item.box = CGRect(x: 10, y: 10, width: 200, height: 80)
        item.strokeWidth = 8
        XCTAssertEqual(item.box.width, 200)
        XCTAssertEqual(item.number("lineWidth"), 8)
        var arrow = CaptureItem(id: "a1", kind: .arrow)
        arrow.strokeWidth = 2
        XCTAssertEqual(arrow.number("width"), 2)
    }

    func testNewIDsAreFreeAndTyped() {
        var document = CaptureDocument(width: 10, height: 10, scale: 1)
        document.items = [CaptureItem(id: "a1", kind: .arrow), CaptureItem(id: "a2", kind: .arrow)]
        XCTAssertEqual(document.newItemID(for: .arrow), "a3")
        XCTAssertEqual(document.newItemID(for: .step), "s1")
    }

    // MARK: - Canvas math beyond the vectors

    func testCanvasPaddingAndAspects() {
        let content = CGRect(x: 0, y: 0, width: 100, height: 100)
        let square = CaptureDocument.canvas(content: content, backdrop: Backdrop(kind: .solid, colors: ["#000000"], padding: 10, aspect: .square))
        XCTAssertEqual([square.width, square.height, square.contentX, square.contentY], [120, 120, 10, 10])
        let wide = CaptureDocument.canvas(content: content, backdrop: Backdrop(kind: .solid, colors: ["#000000"], padding: 0, aspect: .wide))
        XCTAssertEqual([wide.width, wide.height, wide.contentX, wide.contentY], [178, 100, 39, 0])
        let tall = CaptureDocument.canvas(content: content, backdrop: Backdrop(kind: .solid, colors: ["#000000"], padding: 0, aspect: .tall))
        XCTAssertEqual([tall.width, tall.height, tall.contentX, tall.contentY], [100, 178, 0, 39])
    }

    func testBackdropValuesAreClamped() {
        var backdrop = Backdrop()
        backdrop.padding = 500
        backdrop.cornerRadius = -3
        XCTAssertEqual(backdrop.padding, 200)
        XCTAssertEqual(backdrop.cornerRadius, 0)
        XCTAssertEqual(Backdrop.gradients.count, 6)
        XCTAssertEqual(Backdrop.Aspect.allCases.map(\.rawValue), ["auto", "16:9", "4:3", "1:1", "4:5", "9:16"])
    }

    // MARK: - Editor model

    private func model(width: Int = 400, height: Int = 300) -> EditorModel {
        EditorModel(document: CaptureDocument(width: width, height: height, scale: 1))
    }

    func testDrawingAnArrowIsOneUndoStep() {
        let model = model()
        model.tool = .arrow
        model.pointerDown(at: CGPoint(x: 10, y: 10), shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 50, y: 20), shift: false)
        model.pointerDragged(to: CGPoint(x: 100, y: 40), shift: false)
        model.pointerUp()
        XCTAssertEqual(model.document.items.count, 1)
        XCTAssertEqual(model.document.items[0].point("to"), CGPoint(x: 100, y: 40))
        XCTAssertTrue(model.hasChanges)
        model.undo()
        XCTAssertTrue(model.document.items.isEmpty)
        XCTAssertFalse(model.hasChanges)
        model.redo()
        XCTAssertEqual(model.document.items.count, 1)
    }

    func testShiftSnapsTo45DegreesAndSquares() {
        let model = model()
        model.tool = .line
        model.pointerDown(at: .zero, shift: true, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 100, y: 90), shift: true)
        model.pointerUp()
        let to = model.document.items[0].point("to")!
        XCTAssertEqual(to.x, to.y, accuracy: 0.001)

        model.tool = .rect
        model.pointerDown(at: CGPoint(x: 200, y: 200), shift: true, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 150, y: 260), shift: true)
        model.pointerUp()
        XCTAssertEqual(model.document.items[1].box, CGRect(x: 140, y: 200, width: 60, height: 60))
    }

    func testAClickWithAShapeToolDrawsNothing() {
        let model = model()
        model.tool = .rect
        model.pointerDown(at: CGPoint(x: 5, y: 5), shift: false, tolerance: 4)
        model.pointerUp()
        XCTAssertTrue(model.document.items.isEmpty)
        XCTAssertFalse(model.canUndo)
    }

    func testStepsNumberInOrderAndRenumberOnDelete() {
        let model = model()
        model.tool = .step
        for x in [10, 60, 110] { model.pointerDown(at: CGPoint(x: x, y: 10), shift: false, tolerance: 4) }
        XCTAssertEqual(model.document.items.map(\.stepNumber), [1, 2, 3])
        model.tool = .select
        model.pointerDown(at: CGPoint(x: 60, y: 10), shift: false, tolerance: 4)
        model.pointerUp()
        XCTAssertEqual(model.selectedID, "s2")
        model.deleteSelected()
        XCTAssertEqual(model.document.items.map(\.id), ["s1", "s3"])
        XCTAssertEqual(model.document.items.map(\.stepNumber), [1, 2])
        model.undo()
        XCTAssertEqual(model.document.items.map(\.stepNumber), [1, 2, 3])
    }

    func testClicksOutsideTheImageMakeNoItems() {
        let model = model()
        let size = model.document.imageRect.size
        model.tool = .step
        model.pointerDown(at: CGPoint(x: size.width + 50, y: 10), shift: false, tolerance: 4)
        model.pointerDown(at: CGPoint(x: -5, y: 10), shift: false, tolerance: 4)
        XCTAssertTrue(model.document.items.isEmpty)
        model.pointerDown(at: CGPoint(x: 10, y: 10), shift: false, tolerance: 4)
        XCTAssertEqual(model.document.items.map(\.stepNumber), [1])
    }

    func testSelectMoveDuplicateAndOrder() {
        let model = model()
        model.tool = .rect
        model.pointerDown(at: CGPoint(x: 10, y: 10), shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 60, y: 60), shift: false)
        model.pointerUp()
        model.tool = .ellipse
        model.pointerDown(at: CGPoint(x: 200, y: 200), shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 260, y: 260), shift: false)
        model.pointerUp()

        model.tool = .select
        // On the rectangle's outline.
        model.pointerDown(at: CGPoint(x: 10, y: 30), shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 20, y: 40), shift: false)
        model.pointerUp()
        XCTAssertEqual(model.selectedID, "r1")
        XCTAssertEqual(model.document.items[0].box, CGRect(x: 20, y: 20, width: 50, height: 50))

        model.bringToFront()
        XCTAssertEqual(model.document.items.map(\.id), ["e1", "r1"])
        model.sendToBack()
        XCTAssertEqual(model.document.items.map(\.id), ["r1", "e1"])
        model.duplicateSelected()
        XCTAssertEqual(model.document.items.map(\.id), ["r1", "r2", "e1"])
        XCTAssertEqual(model.document.items[1].box.origin, CGPoint(x: 40, y: 40))
        XCTAssertEqual(model.selectedID, "r2")
    }

    func testResizingABoxByItsCorner() {
        let model = model()
        model.tool = .blur
        model.pointerDown(at: CGPoint(x: 10, y: 10), shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 110, y: 60), shift: false)
        model.pointerUp()
        model.tool = .select
        model.pointerDown(at: CGPoint(x: 50, y: 30), shift: false, tolerance: 4)
        model.pointerUp()
        model.pointerDown(at: CGPoint(x: 110, y: 60), shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 150, y: 100), shift: false)
        model.pointerUp()
        XCTAssertEqual(model.document.items[0].box, CGRect(x: 10, y: 10, width: 140, height: 90))
    }

    func testEmptyTextIsRemovedWhenTypingEnds() {
        let model = model()
        model.tool = .text
        model.pointerDown(at: CGPoint(x: 50, y: 50), shift: false, tolerance: 4)
        XCTAssertNotNil(model.editingTextID)
        model.endTextEditing()
        XCTAssertTrue(model.document.items.isEmpty)

        model.pointerDown(at: CGPoint(x: 50, y: 50), shift: false, tolerance: 4)
        model.setText("Hi", for: model.editingTextID!)
        model.endTextEditing()
        XCTAssertEqual(model.document.items.map(\.text), ["Hi"])
        XCTAssertEqual(model.document.items[0].background, CaptureColor.defaultColor)
    }

    func testPenIsSmoothedAndCropIsKept() {
        let model = model()
        model.tool = .pen
        model.pointerDown(at: CGPoint(x: 0, y: 0), shift: false, tolerance: 4)
        for x in stride(from: 1, through: 40, by: 1) {
            model.pointerDragged(to: CGPoint(x: Double(x), y: x % 2 == 0 ? 10 : 0), shift: false)
        }
        model.pointerUp()
        let ys = model.document.items[0].points.dropFirst().dropLast().map(\.y)
        XCTAssertTrue(ys.allSatisfy { $0 > 1 && $0 < 9 }, "\(ys)")

        model.tool = .crop
        model.pointerDown(at: CGPoint(x: 20, y: 20), shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 120.4, y: 80.6), shift: false)
        model.pointerUp()
        XCTAssertEqual(model.document.crop, CGRect(x: 20, y: 20, width: 100, height: 61))
        model.undo()
        XCTAssertNil(model.document.crop)
    }

    func testStyleFollowsTheSelection() {
        let model = model()
        model.tool = .arrow
        model.pointerDown(at: .zero, shift: false, tolerance: 4)
        model.pointerDragged(to: CGPoint(x: 100, y: 100), shift: false)
        model.pointerUp()
        model.tool = .select
        model.pointerDown(at: CGPoint(x: 50, y: 50), shift: false, tolerance: 4)
        model.pointerUp()
        model.style.color = "#007AFF"
        model.style.width = 8
        model.applyStyleToSelection()
        XCTAssertEqual(model.document.items[0].color, "#007AFF")
        XCTAssertEqual(model.document.items[0].strokeWidth, 8)
    }

    func testToolKeys() {
        XCTAssertEqual(EditorTool.forKey("V"), .select)
        XCTAssertEqual(EditorTool.forKey("x"), .pixelate)
        XCTAssertEqual(EditorTool.forKey("n"), .step)
        XCTAssertEqual(Set(EditorTool.allCases.map(\.key)).count, EditorTool.allCases.count)
    }

    // MARK: - Rendering

    /// A noisy image: no two neighbouring pixels alike.
    private func noiseImage(width: Int, height: Int) -> CGImage {
        let context = CaptureImageIO.context(width: width, height: height)!
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        var seed: UInt32 = 12345
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * context.bytesPerRow + x * 4
                for c in 0..<3 {
                    seed = seed &* 1_103_515_245 &+ 12345
                    pixels[offset + c] = UInt8((seed >> 16) & 0xFF)
                }
                pixels[offset + 3] = 255
            }
        }
        return context.makeImage()!
    }

    private func pixels(_ image: CGImage) -> (bytes: [UInt8], bytesPerRow: Int) {
        let normalized = CaptureImageIO.normalized(image)!
        return ([UInt8](normalized.dataProvider!.data! as Data), normalized.bytesPerRow)
    }

    func testPixelateLeavesNoOriginalPixels() throws {
        let image = noiseImage(width: 100, height: 80)
        var document = CaptureDocument(width: 100, height: 80, scale: 1)
        var item = CaptureItem(id: "x1", kind: .pixelate)
        item.box = CGRect(x: 10.5, y: 10.5, width: 48, height: 36)
        document.items = [item]
        let output = try XCTUnwrap(CaptureRenderer.render(document, image: image))
        let original = pixels(image), rendered = pixels(output)
        // The patch covers the whole pixels the box touches: x 10..<59, y 10..<47.
        var same = 0, total = 0
        for y in 10..<47 {
            for x in 10..<59 {
                let o = y * original.bytesPerRow + x * 4, r = y * rendered.bytesPerRow + x * 4
                if Array(original.bytes[o..<o + 3]) == Array(rendered.bytes[r..<r + 3]) { same += 1 }
                total += 1
                // Each 12 px block is one colour.
                let bx = 10 + ((x - 10) / 12) * 12, by = 10 + ((y - 10) / 12) * 12
                let b = by * rendered.bytesPerRow + bx * 4
                XCTAssertEqual(Array(rendered.bytes[r..<r + 3]), Array(rendered.bytes[b..<b + 3]))
            }
        }
        XCTAssertLessThan(Double(same) / Double(total), 0.02)
        // Outside, nothing changed.
        let o = 70 * original.bytesPerRow + 80 * 4, r = 70 * rendered.bytesPerRow + 80 * 4
        XCTAssertEqual(Array(original.bytes[o..<o + 4]), Array(rendered.bytes[r..<r + 4]))
    }

    func testBlurReplacesThePixelsUnderIt() throws {
        let image = noiseImage(width: 120, height: 120)
        var document = CaptureDocument(width: 120, height: 120, scale: 1)
        var item = CaptureItem(id: "b1", kind: .blur)
        item.box = CGRect(x: 20, y: 20, width: 80, height: 80)
        document.items = [item]
        let output = try XCTUnwrap(CaptureRenderer.render(document, image: image))
        let original = pixels(image), rendered = pixels(output)
        var same = 0, total = 0
        var spread = 0
        for y in 20..<100 {
            for x in 20..<100 {
                let o = y * original.bytesPerRow + x * 4, r = y * rendered.bytesPerRow + x * 4
                if Array(original.bytes[o..<o + 3]) == Array(rendered.bytes[r..<r + 3]) { same += 1 }
                total += 1
                spread = max(spread, abs(Int(rendered.bytes[r]) - 128))
            }
        }
        XCTAssertLessThan(Double(same) / Double(total), 0.02)
        // Noise blurred with radius 12 is close to its mean everywhere.
        XCTAssertLessThan(spread, 40)
    }

    func testBlurIsTakenFromWhatWasDrawnBeforeIt() throws {
        // A white rectangle filled under the blur ends up blurred too: the
        // export shows no sharp edge of it.
        let context = CaptureImageIO.context(width: 60, height: 60)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        let black = context.makeImage()!
        var document = CaptureDocument(width: 60, height: 60, scale: 1)
        var rect = CaptureItem(id: "r1", kind: .rect)
        rect.box = CGRect(x: 0, y: 0, width: 30, height: 60)
        rect.color = "#FFFFFF"
        rect.fill = "#FFFFFF"
        var blur = CaptureItem(id: "b1", kind: .blur)
        blur.box = CGRect(x: 0, y: 0, width: 60, height: 60)
        document.items = [rect, blur]
        let output = pixels(try XCTUnwrap(CaptureRenderer.render(document, image: black)))
        let edgeLeft = Int(output.bytes[30 * output.bytesPerRow + 28 * 4]), edgeRight = Int(output.bytes[30 * output.bytesPerRow + 32 * 4])
        XCTAssertLessThan(abs(edgeLeft - edgeRight), 60)
    }

    func testRenderedSizeFollowsCropAndBackdrop() throws {
        let image = noiseImage(width: 200, height: 100)
        var document = CaptureDocument(width: 200, height: 100, scale: 1)
        document.crop = CGRect(x: 50, y: 0, width: 100, height: 100)
        var output = try XCTUnwrap(CaptureRenderer.render(document, image: image))
        XCTAssertEqual([output.width, output.height], [100, 100])
        document.backdrop = Backdrop(kind: .gradient, padding: 20, aspect: .wide)
        output = try XCTUnwrap(CaptureRenderer.render(document, image: image))
        let canvas = document.canvas
        XCTAssertEqual([output.width, output.height], [canvas.width, canvas.height])
        document.backdrop = Backdrop(kind: .blurred, colors: [], padding: 10)
        output = try XCTUnwrap(CaptureRenderer.render(document, image: image))
        XCTAssertEqual([output.width, output.height], [120, 120])
        // Half scale for the editor's view.
        output = try XCTUnwrap(CaptureRenderer.render(document, image: image, scale: 0.5))
        XCTAssertEqual([output.width, output.height], [60, 60])
    }

    func testEveryItemTypeRenders() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "capture-editor-vectors", withExtension: "json"))
        let first = try XCTUnwrap(SyncJSON.parse(Data(contentsOf: url))?["cases"]?.arrayValue?.first?["document"])
        let document = try CaptureDocument(json: first)
        let image = noiseImage(width: 2880, height: 1800)
        let output = try XCTUnwrap(CaptureRenderer.render(document, image: image, scale: 0.25))
        XCTAssertEqual([output.width, output.height], [720, 450])
    }

    /// The editor's view, with the surround kept between renders, shows
    /// what the export has.
    func testTheEditorsViewLooksLikeTheExport() throws {
        let image = noiseImage(width: 200, height: 120)
        var backdrops: [Backdrop?] = [Backdrop(kind: .gradient, padding: 20), Backdrop(kind: .solid, colors: ["#336699"], padding: 12), Backdrop(kind: .blurred, colors: [], padding: 16), nil]
        backdrops[0]?.cornerRadius = 14
        for backdrop in backdrops {
            for position in [nil, CaptureBorder.Position.inside, .outside] {
                var document = CaptureDocument(width: 200, height: 120, scale: 1)
                document.backdrop = backdrop
                document.border = position.map { CaptureBorder(width: 4, color: "#FF0000", position: $0, cornerRadius: 10) }
                if backdrop == nil { document.shadow = CaptureShadow() }
                var surround: CaptureRenderer.Surround?
                for step in 0..<3 {
                    var rect = CaptureItem(id: "r1", kind: .rect)
                    rect.box = CGRect(x: 20 + step * 15, y: 30, width: 60, height: 40)
                    document.items = [rect]
                    for scale in [1, 0.5] {
                        let view = try XCTUnwrap(CaptureRenderer.renderView(document, image: image, scale: scale, skipping: nil, layers: [:], dragging: false, surround: &surround))
                        let export = try XCTUnwrap(CaptureRenderer.render(document, image: image, scale: scale))
                        XCTAssertEqual(pixels(view).bytes, pixels(export).bytes)
                    }
                }
            }
        }
    }

    /// While dragging, a blurred backdrop stays as it was, and says so.
    func testABlurredBackdropWaitsForTheEndOfADrag() throws {
        let image = noiseImage(width: 100, height: 80)
        var document = CaptureDocument(width: 100, height: 80, scale: 1)
        document.backdrop = Backdrop(kind: .blurred, colors: [], padding: 10)
        var surround: CaptureRenderer.Surround?
        _ = CaptureRenderer.renderView(document, image: image, scale: 1, skipping: nil, layers: [:], dragging: false, surround: &surround)
        XCTAssertEqual(surround?.isExact(for: document, skipping: nil), true)
        var rect = CaptureItem(id: "r1", kind: .rect)
        rect.box = CGRect(x: 0, y: 0, width: 50, height: 50)
        document.items = [rect]
        _ = CaptureRenderer.renderView(document, image: image, scale: 1, skipping: nil, layers: [:], dragging: true, surround: &surround)
        XCTAssertEqual(surround?.isExact(for: document, skipping: nil), false)
        _ = CaptureRenderer.renderView(document, image: image, scale: 1, skipping: nil, layers: [:], dragging: false, surround: &surround)
        XCTAssertEqual(surround?.isExact(for: document, skipping: nil), true)
    }

    /// Copy reuses a capture's PNG: the same picture, without its scale.
    func testPNGWithoutItsScaleIsThePNGAtScaleOne() throws {
        let image = noiseImage(width: 60, height: 40)
        let plain = try XCTUnwrap(CaptureImageIO.data(image))
        let retina = try XCTUnwrap(CaptureImageIO.data(image, scale: 2))
        func dpi(_ png: Data) -> Double? {
            let source = CGImageSourceCreateWithData(png as CFData, nil)
            let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
            return properties?[kCGImagePropertyDPIWidth] as? Double
        }
        let stripped = try XCTUnwrap(CaptureImageIO.pngWithoutScale(retina))
        XCTAssertEqual(try XCTUnwrap(dpi(retina)), 144, accuracy: 0.1)
        XCTAssertEqual(dpi(stripped) ?? 72, 72, accuracy: 0.1)
        // ImageIO writes an `eXIf` at scale 1 too, so both go through it.
        XCTAssertEqual(stripped, CaptureImageIO.pngWithoutScale(plain))
        XCTAssertEqual(CaptureImageIO.load(stripped)?.dataProvider?.data as Data?, CaptureImageIO.load(plain)?.dataProvider?.data as Data?)
        XCTAssertNil(CaptureImageIO.pngWithoutScale(Data("not a PNG".utf8)))
        XCTAssertNil(CaptureImageIO.pngWithoutScale(plain.prefix(plain.count - 4)))
    }

    func testColors() {
        XCTAssertEqual(CaptureColor.hex(r: 26, g: 43, b: 60), "#1A2B3C")
        XCTAssertTrue(CaptureColor.components("#1a2b3c")! == (26, 43, 60))
        XCTAssertNil(CaptureColor.components("#12345"))
        XCTAssertEqual(CaptureColor.presets.count, 8)
        XCTAssertEqual(CaptureColor.presets.first, "#FF3B30")
        XCTAssertEqual(EditorModel.textColor(on: "#FFCC00"), "#000000")
        XCTAssertEqual(EditorModel.textColor(on: "#FF3B30"), "#FFFFFF")
    }

    func testSliderChangesAreOneUndoStep() {
        let model = model()
        var backdrop = Backdrop(kind: .solid, colors: ["#000000"], padding: 10)
        model.setBackdrop(backdrop)
        for padding in 11...40 {
            backdrop.padding = padding
            model.setBackdrop(backdrop, coalescing: true)
        }
        XCTAssertEqual(model.document.backdrop?.padding, 40)
        model.undo()
        XCTAssertEqual(model.document.backdrop?.padding, 10)
        model.undo()
        XCTAssertNil(model.document.backdrop)
        XCTAssertFalse(model.canUndo)
    }

    func testPNGKeepsItsScaleAsDPI() throws {
        let image = noiseImage(width: 8, height: 8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scale-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try CaptureImageIO.write(image, to: url, scale: 2)
        XCTAssertEqual(CaptureImageIO.scale(of: url), 2)
        try CaptureImageIO.write(image, to: url)
        XCTAssertEqual(CaptureImageIO.scale(of: url), 1)
    }

    // MARK: - History

    func testCaptureIdTravelsWithHistorySync() throws {
        let id = UUID().uuidString
        let record = UploadRecord(localFilename: "a.png", objectKey: "a.png", publicURLString: "https://x.test/a.png", destinationID: UUID(), destinationName: "d", mimeType: "image/png", byteSize: 1)
        record.captureId = id
        let value = SyncHistory.fileValue(record)
        XCTAssertEqual(value["captureId"]?.stringValue, id)
        let copy = UploadRecord(localFilename: "", objectKey: "", publicURLString: "", destinationID: UUID(), destinationName: "", mimeType: "", byteSize: 0)
        SyncHistory.apply(file: value, to: copy, required: try XCTUnwrap(SyncHistory.required(value)))
        XCTAssertEqual(copy.captureId, id)
        record.captureId = nil
        XCTAssertNil(SyncHistory.fileValue(record)["captureId"])
    }
}
