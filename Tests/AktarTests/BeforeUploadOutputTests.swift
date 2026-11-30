import XCTest

/// What a Before Upload script's output means (docs/destination-automation.md).
final class BeforeUploadOutputTests: XCTestCase {
    func testNewName() {
        XCTAssertEqual(BeforeUploadOutput.newName(fromOutput: "", original: "a.png"), "a.png")
        XCTAssertEqual(BeforeUploadOutput.newName(fromOutput: "\n  report-2026.pdf  \nmore", original: "a.pdf"), "report-2026.pdf")
        // No extension: the original one is kept.
        XCTAssertEqual(BeforeUploadOutput.newName(fromOutput: "shot", original: "a.png"), "shot.png")
        XCTAssertEqual(BeforeUploadOutput.newName(fromOutput: "shot.webp", original: "a.png"), "shot.webp")
        // Never a path or a hidden file.
        for bad in ["../x.png", "a/b.png", "C:\\\\x.png", ".hidden", "..", "a:b"] {
            XCTAssertEqual(BeforeUploadOutput.newName(fromOutput: bad, original: "a.png"), "a.png", bad)
        }
        XCTAssertEqual(BeforeUploadOutput.newName(fromOutput: String(repeating: "x", count: 300), original: "a.png"), "a.png")
    }

    func testReason() {
        XCTAssertNil(BeforeUploadOutput.reason(fromError: " \n"))
        XCTAssertEqual(BeforeUploadOutput.reason(fromError: "warning: x\nblocked: contains a token\n"), "blocked: contains a token")
        XCTAssertEqual(BeforeUploadOutput.reason(fromError: String(repeating: "y", count: 250))?.count, 201)
    }
}
