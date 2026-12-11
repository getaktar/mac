import XCTest

/// docs/recording-tools.md, part 2: where the webcam bubble goes, and how
/// keystrokes are shown.
final class RecordingEffectsTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    func testBubbleSitsInTheCornerOfABigArea() {
        let area = CGRect(x: 100, y: 100, width: 1200, height: 800)
        let placed = WebcamBubble.frame(size: 240, corner: .bottomLeft, area: area, screen: screen)
        XCTAssertEqual(placed.frame, CGRect(x: 116, y: 116, width: 240, height: 240))
        XCTAssertTrue(placed.inside)
        let topRight = WebcamBubble.frame(size: 240, corner: .topRight, area: area, screen: screen)
        XCTAssertEqual(topRight.frame.maxX, area.maxX - 16)
        XCTAssertEqual(topRight.frame.maxY, area.maxY - 16)
    }

    func testBubbleGoesOutsideASmallArea() {
        // Under 3 times the bubble on one side.
        let area = CGRect(x: 600, y: 300, width: 700, height: 600)
        let placed = WebcamBubble.frame(size: 240, corner: .bottomLeft, area: area, screen: screen)
        XCTAssertFalse(placed.inside)
        XCTAssertEqual(placed.frame.maxX, area.minX - 16)
        XCTAssertFalse(placed.frame.intersects(area))
        // No room on the left: the right side.
        let edge = CGRect(x: 10, y: 300, width: 700, height: 600)
        let right = WebcamBubble.frame(size: 240, corner: .bottomLeft, area: edge, screen: screen)
        XCTAssertEqual(right.frame.minX, edge.maxX + 16)
        XCTAssertFalse(right.inside)
    }

    func testNearestCorner() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertEqual(WebcamBubble.nearestCorner(of: CGRect(x: 10, y: 10, width: 100, height: 100), in: area), .bottomLeft)
        XCTAssertEqual(WebcamBubble.nearestCorner(of: CGRect(x: 800, y: 600, width: 100, height: 100), in: area), .topRight)
        XCTAssertEqual(WebcamBubble.nearestCorner(of: CGRect(x: 800, y: 10, width: 100, height: 100), in: area), .bottomRight)
    }

    func testKeycaps() {
        XCTAssertEqual(KeystrokeFormatter.keycaps(keyCode: 21, character: "4", modifiers: [.command, .shift]), ["\u{21E7}", "\u{2318}", "4"])
        XCTAssertEqual(KeystrokeFormatter.keycaps(keyCode: 8, character: "c", modifiers: [.control]), ["\u{2303}", "C"])
        XCTAssertEqual(KeystrokeFormatter.keycaps(keyCode: 36, character: "\r", modifiers: []), ["\u{21A9}"])
        XCTAssertEqual(KeystrokeFormatter.keycaps(keyCode: 122, character: nil, modifiers: [.option]), ["\u{2325}", "F1"])
    }

    func testOnlyShortcutsByDefault() {
        var display = KeystrokeDisplay()
        display.keyDown(keyCode: 0, character: "a", typed: "a", modifiers: [], mode: .shortcuts, at: 0)
        XCTAssertNil(display.visibleText(at: 0.1))
        display.keyDown(keyCode: 0, character: "a", typed: "A", modifiers: [.shift], mode: .shortcuts, at: 0.2)
        XCTAssertNil(display.visibleText(at: 0.3))
        display.keyDown(keyCode: 8, character: "c", typed: "c", modifiers: [.command], mode: .shortcuts, at: 1)
        XCTAssertEqual(display.visibleText(at: 1.2), "\u{2318} C")
        // Fades after 1.5 s.
        XCTAssertNil(display.visibleText(at: 2.6))
    }

    func testTypingIsGroupedAsWords() {
        var display = KeystrokeDisplay()
        for (index, letter) in ["h", "i", " ", "y", "o"].enumerated() {
            display.keyDown(keyCode: letter == " " ? 49 : 4, character: letter, typed: letter, modifiers: [], mode: .all, at: Double(index) * 0.1)
        }
        XCTAssertEqual(display.visibleText(at: 0.5), "hi yo")
        // A shortcut replaces the word; typing after a pause starts afresh.
        display.keyDown(keyCode: 1, character: "s", typed: "s", modifiers: [.command], mode: .all, at: 0.6)
        XCTAssertEqual(display.visibleText(at: 0.7), "\u{2318} S")
        display.keyDown(keyCode: 0, character: "a", typed: "a", modifiers: [], mode: .all, at: 0.8)
        XCTAssertEqual(display.visibleText(at: 0.9), "a")
        display.keyDown(keyCode: 0, character: "b", typed: "b", modifiers: [], mode: .all, at: 3)
        XCTAssertEqual(display.visibleText(at: 3.1), "b")
        // Return is a key of its own.
        display.keyDown(keyCode: 36, character: "\r", typed: "\r", modifiers: [], mode: .all, at: 3.2)
        XCTAssertEqual(display.visibleText(at: 3.3), "\u{21A9}")
    }

    func testLongTypingScrolls() {
        var display = KeystrokeDisplay()
        for index in 0 ..< 40 {
            display.keyDown(keyCode: 0, character: "a", typed: "a", modifiers: [], mode: .all, at: Double(index) * 0.05)
        }
        let text = display.visibleText(at: 2)
        XCTAssertEqual(text?.count, KeystrokeDisplay.maximumTyped)
        XCTAssertEqual(text?.first, "\u{2026}")
    }

    func testHeldModifiersStayAndSecureInputShowsALock() {
        var display = KeystrokeDisplay()
        display.modifiersChanged([.command, .shift], mode: .shortcuts, at: 0)
        XCTAssertEqual(display.visibleText(at: 5), "\u{21E7} \u{2318}")
        display.modifiersChanged([], mode: .shortcuts, at: 5)
        XCTAssertNil(display.visibleText(at: 5))
        display.isSecure = true
        display.keyDown(keyCode: 8, character: "c", typed: "c", modifiers: [.command], mode: .shortcuts, at: 6)
        XCTAssertEqual(display.visibleText(at: 6), "\u{1F512}")
        display.isSecure = false
        XCTAssertNil(display.visibleText(at: 6.1), "nothing was taken while secure")
    }
}
