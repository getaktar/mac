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

    // MARK: Formats (docs/text-from-screen.md, shared vectors)

    private struct Vectors: Decodable {
        struct Case: Decodable {
            struct Piece: Decodable { let text: String; let box: [Double] }
            let name: String
            let pieces: [Piece]
            let plain: String
            let markdown: String
        }
        let cases: [Case]
    }

    func testSharedVectors() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "text-from-screen-vectors", withExtension: "json"))
        let data = try Data(contentsOf: url)
        let vectors = try JSONDecoder().decode(Vectors.self, from: data)
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let expectedJSON = try XCTUnwrap(raw["cases"] as? [[String: Any]]).map { $0["json"] as? NSDictionary }
        XCTAssertFalse(vectors.cases.isEmpty)
        for (index, vector) in vectors.cases.enumerated() {
            let rows = TextRecognition.rows(from: vector.pieces.map {
                TextRecognition.Piece(text: $0.text, box: CGRect(x: $0.box[0], y: $0.box[1], width: $0.box[2], height: $0.box[3]))
            })
            XCTAssertEqual(TextRecognition.format(rows, as: .plain), vector.plain, vector.name)
            XCTAssertEqual(TextRecognition.format(rows, as: .markdown), vector.markdown, vector.name)
            let json = TextRecognition.format(rows, as: .json)
            let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary, vector.name)
            XCTAssertEqual(parsed, expectedJSON[index], vector.name)
        }
    }
}
