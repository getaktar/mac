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

/// The list next to its details (History, a bucket, Requests, Trash, Galleries).
final class LibraryListWidthTests: XCTestCase {
    func testListWidthLeavesRoomForTheDetails() {
        XCTAssertEqual(LibraryListWidth.clamped(320, available: 1200), 320)
        XCTAssertEqual(LibraryListWidth.clamped(900, available: 1200), LibraryListWidth.maximum)
        XCTAssertEqual(LibraryListWidth.clamped(100, available: 1200), LibraryListWidth.minimum)
        // The smallest window (860) with the widest sidebar (260).
        XCTAssertEqual(LibraryListWidth.clamped(560, available: 600), 260)
        XCTAssertEqual(LibraryListWidth.clamped(320, available: 400), LibraryListWidth.minimum)
    }
}

/// Storage Map tiles: how much of the label a tile's size leaves room for.
final class StorageMapTileTests: XCTestCase {
    private typealias Label = StorageMapTileLabel

    func testBigTilesShowTitleAndSize() {
        XCTAssertEqual(Label.fitting(CGSize(width: 300, height: 200)), .full)
        XCTAssertEqual(Label.fitting(CGSize(width: 120, height: 58)), .full)
    }

    func testShortOrNarrowTilesShowOnlyTheTitle() {
        XCTAssertEqual(Label.fitting(CGSize(width: 300, height: 40)), .title)
        XCTAssertEqual(Label.fitting(CGSize(width: 100, height: 200)), .title)
    }

    func testSliversShowNoText() {
        XCTAssertEqual(Label.fitting(CGSize(width: 89, height: 200)), Label.none)
        XCTAssertEqual(Label.fitting(CGSize(width: 300, height: 35)), Label.none)
        XCTAssertEqual(Label.fitting(.zero), Label.none)
    }
}
