import AppKit
import XCTest

/// Copy Text from Screen's reading (docs/text-from-screen.md).
final class TextRecognitionTests: XCTestCase {
    /// Black text on white, drawn at a size Vision reads reliably.
    private func image(lines: [String]) throws -> URL {
        let size = NSSize(width: 900, height: 80 * lines.count + 40)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black]
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 30, y: size.height - CGFloat(80 * (index + 1))), withAttributes: attributes)
        }
        image.unlockFocus()
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ocr-\(UUID().uuidString).png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testReadsLinesInOrder() throws {
        let text = TextRecognition.text(in: try image(lines: ["Upload finished", "Link copied to clipboard"]))
        XCTAssertEqual(text, "Upload finished\nLink copied to clipboard")
    }

    func testNoTextIsEmpty() throws {
        XCTAssertEqual(TextRecognition.text(in: try image(lines: [])), "")
    }

    func testPiecesOnOneLineAreJoinedLeftToRight() {
        let pieces: [(box: CGRect, text: String)] = [
            (CGRect(x: 0.6, y: 0.8, width: 0.2, height: 0.05), "right"),
            (CGRect(x: 0.1, y: 0.81, width: 0.2, height: 0.05), "left"),
            (CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.05), "below"),
        ]
        XCTAssertEqual(TextRecognition.lines(from: pieces), "left\tright\nbelow")
    }
}
