import XCTest

/// The Library layouts' right-hand panel at the window's smallest sizes
/// (860 wide, with a sidebar of up to 260 or without one).
final class LibrarySidePanelTests: XCTestCase {
    private typealias Panel = LibrarySidePanelWidth

    func testKeepsItsWidthWhileTheMainAreaHasRoom() {
        XCTAssertEqual(Panel.width(available: 860, preferred: 320, mainMinimum: 440), 320)
    }

    func testNarrowsTo260BesideTheSidebar() {
        // 860 - 200 px sidebar.
        XCTAssertEqual(Panel.width(available: 660, preferred: 320, mainMinimum: 440), 260)
        XCTAssertEqual(Panel.width(available: 660, preferred: 300, mainMinimum: 460), 260)
    }

    func testHidesWhenEvenTheNarrowPanelLeavesTooLittle() {
        // 860 - 260 px sidebar, for the Calendar's month grid.
        XCTAssertNil(Panel.width(available: 600, preferred: 300, mainMinimum: 460))
        XCTAssertNil(Panel.width(available: 600, preferred: 320, mainMinimum: 440))
        XCTAssertEqual(Panel.width(available: 640, preferred: 320, mainMinimum: 440), 260)
    }
}
