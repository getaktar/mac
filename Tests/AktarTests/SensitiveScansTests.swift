import CoreText
import Vision
import XCTest

/// The sensitive info check's scans (`SensitiveScans`): two at a time,
/// within the time limit.
final class SensitiveScansTests: XCTestCase {
    private static func run<Finding: Sendable>(_ urls: [URL], limit: TimeInterval = 5, slowLimit: TimeInterval = 5, slow: Bool = false, scan: @escaping @Sendable (URL) -> Finding?) async -> [URL: Finding] {
        await SensitiveScans.run(urls, limit: limit, slowLimit: slowLimit, target: { _ in slow }, isSlow: { $0 }, scan: { url, _ in scan(url) })
    }

    private func urls(_ count: Int) -> [URL] {
        (0..<count).map { URL(fileURLWithPath: "/tmp/scan-\($0)") }
    }

    /// More images than cores used to block every one of Swift's threads
    /// for good, and with them every later upload.
    func testMoreImagesThanCoresAreAllRead() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 200))
        let text = NSAttributedString(string: "Hello Aktar", attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 60, nil)])
        context.textPosition = CGPoint(x: 40, y: 80)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        let image = try XCTUnwrap(context.makeImage())
        let files = urls(ProcessInfo.processInfo.activeProcessorCount * 2)
        let done = expectation(description: "every scan came back")
        // Plain and detached: Xcode 26's compiler can't check a generic call
        // with its closure inside a Task here.
        let count = files.count
        let recognize: @Sendable (URL) -> Int? = { _ in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return request.results?.count
        }
        Task.detached { @Sendable in
            // Long: the very first recognition on a Mac prepares its models.
            let found: [URL: Int] = await SensitiveScansTests.run(files, limit: 100, slowLimit: 100, scan: recognize)
            if found.count == count { done.fulfill() }
        }
        await fulfillment(of: [done], timeout: 110)
        // Swift's own threads are free.
        let value = await Task.detached(priority: .userInitiated) { 1 }.value
        XCTAssertEqual(value, 1)
    }

    /// A scan that takes too long isn't waited for; what was found is kept.
    func testTheLimitHolds() async {
        let files = urls(2)
        let start = Date()
        let found = await Self.run(files, limit: 0.4, slowLimit: 0.4) { url -> String? in
            if url == files[0] { return "found" }
            Thread.sleep(forTimeInterval: 1.5)
            return "late"
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.2)
        XCTAssertEqual(found, [files[0]: "found"])
    }

    func testSlowTargetsGetTheLongLimit() async {
        let files = urls(1)
        let found = await Self.run(files, limit: 0.2, slowLimit: 5, slow: true) { _ -> Int? in
            Thread.sleep(forTimeInterval: 0.6)
            return 1
        }
        XCTAssertEqual(found.count, 1)
    }

    /// However many uploads ask at once.
    func testTwoAtATimeAcrossCalls() async {
        let counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for call in 0..<6 {
                group.addTask {
                    let file = URL(fileURLWithPath: "/tmp/call-\(call)")
                    _ = await SensitiveScans.run([file], limit: 5, slowLimit: 5, target: { _ in 1 }, isSlow: { _ in false }) { _, _ -> Int? in
                        counter.enter()
                        Thread.sleep(forTimeInterval: 0.05)
                        counter.leave()
                        return 1
                    }
                }
            }
        }
        XCTAssertEqual(counter.total, 6)
        XCTAssertLessThanOrEqual(counter.most, SensitiveScans.width)
    }

    func testFilesTheCheckDoesNotReadAreLeftOut() async {
        let found = await SensitiveScans.run(urls(4), limit: 5, slowLimit: 5, target: { _ -> Int? in nil }, isSlow: { _ in false }) { _, _ -> Int? in 1 }
        XCTAssertTrue(found.isEmpty)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private(set) var most = 0
        private(set) var total = 0
        func enter() { lock.withLock { now += 1; total += 1; most = max(most, now) } }
        func leave() { lock.withLock { now -= 1 } }
    }
}
