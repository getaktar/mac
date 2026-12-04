import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Aktar

final class WatermarkTests: XCTestCase {
    func testDecodingIsLenient() throws {
        let json = #"{"format":"original","watermark":{"text":"  © Me  ","position":"middle","opacity":45,"scale":99}}"#
        let processing = try JSONDecoder().decode(ImageProcessing.self, from: Data(json.utf8))
        let watermark = try XCTUnwrap(processing.watermark)
        XCTAssertEqual(watermark.cleanText, "© Me")
        XCTAssertEqual(watermark.position, .bottomRight)
        XCTAssertEqual(watermark.opacity, 50)
        XCTAssertEqual(watermark.scale, 30)
        XCTAssertFalse(processing.isOff)
        let empty = try JSONDecoder().decode(ImageProcessing.self, from: Data(#"{"format":"original","watermark":{"text":" "}}"#.utf8))
        XCTAssertNil(empty.watermark)
        XCTAssertTrue(empty.isOff)
        let broken = try JSONDecoder().decode(ImageProcessing.self, from: Data(#"{"format":"webp","watermark":7}"#.utf8))
        XCTAssertEqual(broken.format, .webp)
        XCTAssertNil(broken.watermark)
    }

    func testFrame() {
        let frame = Watermark.frame(markWidth: 100, markHeight: 20, imageWidth: 1000, imageHeight: 500, position: .bottomRight)
        XCTAssertEqual(frame, CGRect(x: 885, y: 15, width: 100, height: 20))
        XCTAssertEqual(Watermark.frame(markWidth: 100, markHeight: 20, imageWidth: 1000, imageHeight: 500, position: .topLeft).origin, CGPoint(x: 15, y: 465))
        XCTAssertEqual(Watermark.frame(markWidth: 100, markHeight: 20, imageWidth: 1000, imageHeight: 500, position: .center).origin, CGPoint(x: 450, y: 240))
    }

    private func solid(_ width: Int, _ height: Int, gray: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// The mean brightness of a region (top-left origin, as stored).
    private func brightness(_ image: CGImage, x: Int, y: Int, width: Int, height: Int) -> Double {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        var total = 0.0
        for row in y..<(y + height) {
            for column in x..<(x + width) { total += Double(bytes[(row * image.width + column) * 4]) }
        }
        return total / Double(width * height)
    }

    func testLogoIsDrawnInTheCorner() throws {
        let photo = solid(400, 200, gray: 0)
        let logo = solid(100, 50, gray: 1)
        let marked = try XCTUnwrap(Watermark(logo: true, position: .bottomRight, opacity: 100, scale: 20).draw(on: photo, logo: logo))
        // 20% of 400 = 80 wide, 40 high; margin 6 from the right and bottom.
        XCTAssertGreaterThan(brightness(marked, x: 320, y: 160, width: 70, height: 30), 240)
        XCTAssertLessThan(brightness(marked, x: 10, y: 10, width: 50, height: 50), 5)
        let faint = try XCTUnwrap(Watermark(logo: true, position: .bottomRight, opacity: 50, scale: 20).draw(on: photo, logo: logo))
        XCTAssertEqual(brightness(faint, x: 320, y: 160, width: 70, height: 30), 128, accuracy: 6)
    }

    func testTextIsDrawn() throws {
        let photo = solid(800, 400, gray: 0)
        let marked = try XCTUnwrap(Watermark(text: "Aktar", position: .topLeft, opacity: 100, scale: 30).draw(on: photo, logo: nil))
        XCTAssertGreaterThan(brightness(marked, x: 12, y: 12, width: 240, height: 30), 20)
        XCTAssertLessThan(brightness(marked, x: 500, y: 300, width: 200, height: 80), 5)
        XCTAssertNil(Watermark(logo: true).draw(on: photo, logo: nil))
    }

    func testProcessingAPNGWithOnlyAWatermark() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("shot.png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, solid(300, 200, gray: 0.2), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let settings = ImageProcessing(watermark: Watermark(text: "Aktar"))
        let output = try XCTUnwrap(ImageProcessor.process(url, filename: "shot.png", settings: settings, policy: .keepAll))
        defer { ImageProcessor.removeCopy(output.url) }
        XCTAssertEqual(output.filename, "shot.png")
        XCTAssertNil(try ImageProcessor.process(url, filename: "shot.png", settings: ImageProcessing(), policy: .keepAll))
        // A logo whose file is gone: nothing to draw, so nothing to do here,
        // but a conversion still happens.
        XCTAssertNil(try ImageProcessor.process(url, filename: "shot.png", settings: ImageProcessing(watermark: Watermark(logo: true)), policy: .keepAll))
        let converted = try XCTUnwrap(ImageProcessor.process(url, filename: "shot.png", settings: ImageProcessing(format: .jpeg, watermark: Watermark(logo: true)), policy: .keepAll))
        XCTAssertEqual(converted.filename, "shot.jpg")
        ImageProcessor.removeCopy(converted.url)
    }

    func testTransferLeavesTheLogoOut() throws {
        func roundTrip(_ watermark: Watermark) throws -> Watermark? {
            let destination = DestinationConfig(
                id: UUID(), name: "W", preset: .amazonS3, accountID: nil, endpoint: "https://s3.amazonaws.com", region: "us-east-1",
                bucket: "b", publicBaseURL: "https://b.example.com", objectPathTemplate: "{short}.{ext}", forcePathStyle: false, isDefault: false,
                imageProcessing: ImageProcessing(watermark: watermark)
            )
            let code = DestinationTransfer.generateCode()
            let link = try DestinationTransfer.seal(.init(destination: destination, credentials: StorageCredentials(accessKeyId: "a", secretAccessKey: "b", sessionToken: nil, cloudflareToken: nil)), code: code)
            return try DestinationTransfer.open(link, code: code).destination.imageProcessing?.watermark
        }
        let text = try roundTrip(Watermark(text: "© Me", logo: true, position: .topLeft, opacity: 80, scale: 10))
        XCTAssertEqual(text, Watermark(text: "© Me", position: .topLeft, opacity: 80, scale: 10))
        XCTAssertNil(try roundTrip(Watermark(logo: true)))
    }
}
