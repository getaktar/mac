import CoreImage
import CoreImage.CIFilterBuiltins
import XCTest

/// Read QR Code's decoding (docs/qr-from-screen.md).
final class QRPayloadsTests: XCTestCase {
    /// A PNG with each text as a QR code, side by side on white.
    private func image(with texts: [String]) throws -> URL {
        let context = CIContext()
        var codes: [CIImage] = []
        for text in texts {
            let filter = CIFilter.qrCodeGenerator()
            filter.message = Data(text.utf8)
            filter.correctionLevel = "M"
            let code = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
            codes.append(code)
        }
        let size = codes.first?.extent.width ?? 100
        let margin: CGFloat = 40
        var canvas = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: (size + margin) * CGFloat(codes.count) + margin, height: size + margin * 2))
        for (index, code) in codes.enumerated() {
            let x = margin + CGFloat(index) * (size + margin) - code.extent.minX
            canvas = code.transformed(by: CGAffineTransform(translationX: x, y: margin - code.extent.minY)).composited(over: canvas)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("qr-\(UUID().uuidString).png")
        try context.writePNGRepresentation(of: canvas, to: url, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testReadsOneCode() throws {
        XCTAssertEqual(QRPayloads.payloads(in: try image(with: ["https://getaktar.com/"])), ["https://getaktar.com/"])
    }

    func testReadsSeveralLeftToRightWithoutRepeats() throws {
        let url = try image(with: ["first", "second", "first"])
        XCTAssertEqual(QRPayloads.payloads(in: url), ["first", "second"])
    }

    func testNoCode() throws {
        XCTAssertEqual(QRPayloads.payloads(in: try image(with: [])), [])
    }

    func testOnlyWebLinksOpen() {
        XCTAssertEqual(QRPayloads.webLink("https://example.com/a?b=1"), URL(string: "https://example.com/a?b=1"))
        XCTAssertNotNil(QRPayloads.webLink("HTTP://example.com"))
        XCTAssertNil(QRPayloads.webLink("aktar://import#x"))
        XCTAssertNil(QRPayloads.webLink("file:///etc/passwd"))
        XCTAssertNil(QRPayloads.webLink("javascript:alert(1)"))
        XCTAssertNil(QRPayloads.webLink("WIFI:S:home;T:WPA;P:secret;;"))
        XCTAssertNil(QRPayloads.webLink("https://"))
        XCTAssertNil(QRPayloads.webLink("just text"))
    }
}
