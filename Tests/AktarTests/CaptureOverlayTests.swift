import AppKit
import XCTest

/// docs/capture-editor.md, "Capture overlay" and "Captures folder": the
/// overlay's selection, nudging, Space-move and Shift-square, the
/// magnifier and C on a still fed in by the test, the ruler, window
/// picking, R's last area, and the captures folder with its retention.
@MainActor
final class CaptureOverlayTests: XCTestCase {
    // MARK: - Selection

    func testDraggingMakesAWholePixelArea() {
        var selection = OverlaySelection(size: CGSize(width: 2880, height: 1800))
        selection.mouseDown(at: CGPoint(x: 100.4, y: 200.6))
        selection.mouseDragged(to: CGPoint(x: 50.2, y: 400.4), square: false, moveWhole: false)
        XCTAssertTrue(selection.mouseUp())
        XCTAssertEqual(selection.rect, CGRect(x: 50, y: 201, width: 50, height: 199))
        XCTAssertEqual(selection.phase, .selected)
    }

    func testAClickIsNotAnArea() {
        var selection = OverlaySelection(size: CGSize(width: 100, height: 100))
        selection.mouseDown(at: CGPoint(x: 10, y: 10))
        selection.mouseDragged(to: CGPoint(x: 12, y: 11), square: false, moveWhole: false)
        XCTAssertFalse(selection.mouseUp())
        XCTAssertNil(selection.rect)
        XCTAssertEqual(selection.phase, .idle)
    }

    func testShiftKeepsItSquareInsideTheStill() {
        var selection = OverlaySelection(size: CGSize(width: 300, height: 200))
        selection.mouseDown(at: CGPoint(x: 100, y: 100))
        selection.mouseDragged(to: CGPoint(x: 400, y: 160), square: true, moveWhole: false)
        selection.mouseUp()
        // Only 100 px of room below the anchor.
        XCTAssertEqual(selection.rect, CGRect(x: 100, y: 100, width: 100, height: 100))
    }

    func testSpaceMovesTheAreaBeingDrawn() {
        var selection = OverlaySelection(size: CGSize(width: 1000, height: 1000))
        selection.mouseDown(at: CGPoint(x: 100, y: 100))
        selection.mouseDragged(to: CGPoint(x: 200, y: 150), square: false, moveWhole: false)
        selection.mouseDragged(to: CGPoint(x: 260, y: 170), square: false, moveWhole: true)
        XCTAssertEqual(selection.rect, CGRect(x: 160, y: 120, width: 100, height: 50))
        // Space let go: it grows from the moved anchor.
        selection.mouseDragged(to: CGPoint(x: 300, y: 200), square: false, moveWhole: false)
        selection.mouseUp()
        XCTAssertEqual(selection.rect, CGRect(x: 160, y: 120, width: 140, height: 80))
    }

    func testDraggingInsideMovesTheFinishedAreaAndStaysInside() {
        var selection = OverlaySelection(size: CGSize(width: 500, height: 500))
        selection.select(CGRect(x: 100, y: 100, width: 100, height: 100))
        selection.mouseDown(at: CGPoint(x: 150, y: 150))
        selection.mouseDragged(to: CGPoint(x: 600, y: 160), square: false, moveWhole: false)
        selection.mouseUp()
        XCTAssertEqual(selection.rect, CGRect(x: 400, y: 110, width: 100, height: 100))
    }

    func testNudgeByOneOrTenPixels() {
        var selection = OverlaySelection(size: CGSize(width: 500, height: 500))
        selection.select(CGRect(x: 10, y: 10, width: 50, height: 50))
        selection.nudge(dx: -1, dy: 0, big: false)
        XCTAssertEqual(selection.rect?.origin, CGPoint(x: 9, y: 10))
        selection.nudge(dx: 0, dy: 1, big: true)
        XCTAssertEqual(selection.rect?.origin, CGPoint(x: 9, y: 20))
        selection.nudge(dx: -1, dy: 0, big: true)
        XCTAssertEqual(selection.rect?.origin, CGPoint(x: 0, y: 20))
    }

    func testPointsAndPixels() {
        XCTAssertEqual(OverlayPixels.pixel(for: CGPoint(x: 10.7, y: 3.2), scale: 2), CGPoint(x: 21, y: 6))
        XCTAssertEqual(OverlayPixels.points(for: CGRect(x: 20, y: 10, width: 100, height: 50), scale: 2), CGRect(x: 10, y: 5, width: 50, height: 25))
        XCTAssertEqual(OverlayPixels.sizeLabel(CGRect(x: 0, y: 0, width: 1440, height: 900)), "1440 \u{00D7} 900")
    }

    // MARK: - Ruler, magnifier, colour

    func testRuler() {
        let measure = RulerMeasurement(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 130, y: 90))
        XCTAssertEqual(measure.width, 120)
        XCTAssertEqual(measure.height, 80)
        XCTAssertEqual(measure.length, 144.2)
        XCTAssertEqual(measure.label, "W 120  H 80  L 144.2")
        XCTAssertEqual(RulerMeasurement(from: .zero, to: CGPoint(x: 3, y: 4)).label, "W 3  H 4  L 5")
    }

    /// A still with a known colour per pixel: red = x, green = y, blue 7.
    private func gradientStill(width: Int, height: Int) -> CGImage {
        let context = CaptureImageIO.context(width: width, height: height)!
        let pixels = context.data!.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * context.bytesPerRow + x * 4
                pixels[offset] = UInt8(x)
                pixels[offset + 1] = UInt8(y)
                pixels[offset + 2] = 7
                pixels[offset + 3] = 255
            }
        }
        return context.makeImage()!
    }

    func testColourUnderTheCursorFromTheStill() throws {
        let sampler = try XCTUnwrap(PixelSampler(image: gradientStill(width: 64, height: 32)))
        XCTAssertEqual(sampler.color(x: 26, y: 11)?.hex, "#1A0B07")
        XCTAssertEqual(sampler.color(at: CGPoint(x: 26.9, y: 11.2))?.hex, "#1A0B07")
        XCTAssertNil(sampler.color(x: 64, y: 0))
        XCTAssertNil(sampler.color(x: -1, y: 0))
    }

    func testMagnifierGridAndPlacement() {
        let cells = Magnifier.grid(around: CGPoint(x: 10.5, y: 20))
        XCTAssertEqual(cells.count, 121)
        XCTAssertTrue(cells.first! == (5, 15))
        XCTAssertTrue(cells[60] == (10, 20))
        XCTAssertTrue(cells.last! == (15, 25))
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 100, height: 120)
        XCTAssertEqual(Magnifier.frame(cursor: CGPoint(x: 100, y: 100), size: size, in: bounds).origin, CGPoint(x: 120, y: 120))
        XCTAssertEqual(Magnifier.frame(cursor: CGPoint(x: 950, y: 750), size: size, in: bounds).origin, CGPoint(x: 830, y: 610))
    }

    // MARK: - Windows and R

    func testWindowPickTakesTheFrontmost() {
        let windows = [
            OverlayWindow(id: 1, frame: CGRect(x: 100, y: 100, width: 200, height: 200)),
            OverlayWindow(id: 2, frame: CGRect(x: 0, y: 0, width: 1000, height: 1000)),
        ]
        XCTAssertEqual(WindowPick.window(at: CGPoint(x: 150, y: 150), in: windows)?.id, 1)
        XCTAssertEqual(WindowPick.window(at: CGPoint(x: 50, y: 50), in: windows)?.id, 2)
        XCTAssertNil(WindowPick.window(at: CGPoint(x: 2000, y: 50), in: windows))
        // A window on a second display to the right, in its pixels.
        XCTAssertEqual(
            WindowPick.pixels(of: CGRect(x: 1540, y: 100, width: 300, height: 200), display: CGRect(x: 1440, y: 0, width: 1920, height: 1080), scale: 2),
            CGRect(x: 200, y: 200, width: 600, height: 400)
        )
    }

    func testLastAreaIsRememberedPerDisplay() throws {
        let suite = "CaptureOverlayTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(LastCaptureArea.load(from: defaults))
        LastCaptureArea(display: "A", rect: CGRect(x: 100, y: 100, width: 400, height: 300)).save(to: defaults)
        let last = try XCTUnwrap(LastCaptureArea.load(from: defaults))
        XCTAssertEqual(last.area(onDisplays: ["A": CGSize(width: 2880, height: 1800)])?.rect, CGRect(x: 100, y: 100, width: 400, height: 300))
        XCTAssertNil(last.area(onDisplays: ["B": CGSize(width: 2880, height: 1800)]))
        // A smaller resolution clips it.
        XCTAssertEqual(last.area(onDisplays: ["A": CGSize(width: 300, height: 300)])?.rect, CGRect(x: 100, y: 100, width: 200, height: 200))
        XCTAssertNil(last.area(onDisplays: ["A": CGSize(width: 50, height: 50)]))
    }

    // MARK: - Settings

    func testSettingsNormalise() {
        XCTAssertEqual(CaptureSettings.normalizedDelay(5), 5)
        XCTAssertEqual(CaptureSettings.normalizedDelay(4), 0)
        XCTAssertEqual(CaptureSettings.normalizedRetention(nil), 30)
        XCTAssertEqual(CaptureSettings.normalizedRetention(0), 0)
        XCTAssertEqual(CaptureSettings.normalizedRetention(12), 30)
        XCTAssertEqual(CaptureSettings.AfterCapture.allCases.map(\.rawValue), ["upload", "quickAccess", "editor"])
    }

    // MARK: - Captures folder

    private func temporaryFolder() throws -> CapturesFolder {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CapturesTest-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return CapturesFolder(root: root)
    }

    private func png() -> Data {
        let context = CaptureImageIO.context(width: 4, height: 4)!
        return CaptureImageIO.data(context.makeImage()!)!
    }

    private func age(_ capture: CapturesFolder.Capture, days: Double, now: Date) throws {
        let date = now.addingTimeInterval(-days * 86_400)
        for name in [CapturesFolder.originalName, CapturesFolder.documentName, CapturesFolder.renderedName] {
            let path = capture.folder.appendingPathComponent(name).path
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: path)
            }
        }
    }

    func testCaptureLayout() throws {
        let folder = try temporaryFolder()
        let capture = try folder.add(png: png())
        XCTAssertTrue(folder.exists(capture.id))
        XCTAssertEqual(capture.originalURL.lastPathComponent, "original.png")
        XCTAssertEqual(capture.folder.lastPathComponent, capture.id.uuidString)
        XCTAssertFalse(capture.hasDocument)
        XCTAssertEqual(capture.currentImageURL, capture.originalURL)
        XCTAssertNil(folder.document(capture.id))

        let document = CaptureDocument(width: 4, height: 4, scale: 1)
        try folder.save(document: document, rendered: png(), for: capture.id)
        let saved = try XCTUnwrap(folder.capture(capture.id))
        XCTAssertTrue(saved.hasDocument)
        XCTAssertEqual(saved.currentImageURL.lastPathComponent, "rendered.png")
        XCTAssertEqual(folder.document(capture.id), document)

        folder.remove(capture.id)
        XCTAssertFalse(folder.exists(capture.id))
    }

    func testRecentIsNewestFirstAndLimited() throws {
        let folder = try temporaryFolder()
        let now = Date()
        var ids: [UUID] = []
        for index in 0..<25 {
            let capture = try folder.add(png: png())
            try age(capture, days: Double(index), now: now)
            ids.append(capture.id)
        }
        let recent = folder.recent()
        XCTAssertEqual(recent.count, 20)
        XCTAssertEqual(recent.map(\.id), Array(ids.prefix(20)))
    }

    /// Read from the newest folders only, and still the same as looking
    /// at all of them; a long recording counts from its start.
    func testRecentLooksAtTheNewestFolders() throws {
        let folder = try temporaryFolder()
        let now = Date()
        var dates: [UUID: Date] = [:]
        for index in 0..<30 {
            let capture = try folder.add(png: png())
            let made = now.addingTimeInterval(-Double((index * 7) % 30) * 3600)
            if index % 5 == 0 { try Data([1]).write(to: capture.recordingURL) }
            for url in [capture.originalURL, capture.recordingURL, capture.folder] where FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.setAttributes([.creationDate: made, .modificationDate: made], ofItemAtPath: url.path)
            }
            dates[capture.id] = made
        }
        let expected = dates.sorted { $0.value > $1.value }.map(\.key)
        XCTAssertEqual(folder.recent(limit: 12).map(\.id), Array(expected.prefix(12)))
        XCTAssertEqual(folder.recent(limit: 12), Array(folder.all().prefix(12)))
        XCTAssertEqual(folder.recent(limit: 50).count, 30)
    }

    func testThumbnailFollowsTheImage() throws {
        func image(width: Int, height: Int) -> Data { CaptureImageIO.data(CaptureImageIO.context(width: width, height: height)!.makeImage()!)! }
        let folder = try temporaryFolder()
        var capture = try folder.add(png: image(width: 960, height: 600))
        XCTAssertNil(folder.thumbnail(capture, making: false))
        XCTAssertEqual(folder.thumbnail(capture, making: true)?.width, 480)
        XCTAssertEqual(folder.thumbnail(capture, making: false)?.height, 300)
        // It isn't a change to the capture.
        XCTAssertEqual(folder.capture(capture.id), capture)
        // An edit makes it old.
        try folder.save(document: CaptureDocument(width: 960, height: 600, scale: 1), rendered: image(width: 300, height: 600), for: capture.id)
        capture = try XCTUnwrap(folder.capture(capture.id))
        XCTAssertNil(folder.thumbnail(capture, making: false))
        folder.makeThumbnail(capture)
        XCTAssertEqual(folder.thumbnail(capture, making: false)?.width, 240)
        // Back to the original (a trim undone).
        try FileManager.default.removeItem(at: capture.renderedURL)
        capture = try XCTUnwrap(folder.capture(capture.id))
        XCTAssertNil(folder.thumbnail(capture, making: false))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: capture.folder.path).filter { $0.hasPrefix("making-") }, [])
    }

    func testRetentionKeepsStarredAndForever() throws {
        let folder = try temporaryFolder()
        let now = Date()
        let fresh = try folder.add(png: png())
        let old = try folder.add(png: png())
        let starred = try folder.add(png: png())
        let editedLately = try folder.add(png: png())
        try age(old, days: 40, now: now)
        try age(starred, days: 40, now: now)
        try age(editedLately, days: 40, now: now)
        // Its document was written 2 days ago: it counts from then.
        try folder.save(document: CaptureDocument(width: 4, height: 4, scale: 1), rendered: png(), for: editedLately.id)
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)
        for name in [CapturesFolder.documentName, CapturesFolder.renderedName] {
            try FileManager.default.setAttributes([.modificationDate: twoDaysAgo], ofItemAtPath: editedLately.folder.appendingPathComponent(name).path)
        }

        XCTAssertEqual(folder.purge(days: 0, starred: [], now: now), [])
        let gone = folder.purge(days: 30, starred: [starred.id], now: now)
        XCTAssertEqual(gone, [old.id])
        XCTAssertTrue(folder.exists(fresh.id))
        XCTAssertTrue(folder.exists(starred.id))
        XCTAssertTrue(folder.exists(editedLately.id))
        XCTAssertEqual(folder.purge(days: 7, starred: [], now: now), [starred.id])
    }
}
