import AppKit
import XCTest

/// The text in images index (docs/library.md, part 5): SQLite FTS5 trigram
/// over folded text, the short-query fallback, triggers, and reading a
/// generated screenshot with Vision.
final class TextIndexTests: XCTestCase {
    private func makeIndex() -> TextIndex {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("textindex-\(UUID().uuidString).sqlite")
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }
        return TextIndex(url: url)
    }

    func testQueueAndStore() throws {
        let index = makeIndex()
        let a = UUID(), b = UUID()
        index.enqueue([a, b])
        XCTAssertEqual(index.pending(), [a, b])
        index.store(a, text: "Invoice 4471\nTotal\t€12", engine: "vision")
        index.store(b, text: "  ", engine: "vision")
        XCTAssertEqual(index.row(a)?.status, .done)
        XCTAssertEqual(index.row(b)?.status, TextIndex.Status.none, "no text found")
        XCTAssertTrue(index.pending().isEmpty)
        XCTAssertEqual(index.count([.done, .none]), 2)
        // Enqueueing again leaves indexed ones alone; requeue starts over.
        index.enqueue([a])
        XCTAssertEqual(index.row(a)?.status, .done)
        index.enqueue([a], requeue: true)
        XCTAssertEqual(index.row(a)?.status, .pending)
        XCTAssertTrue(index.search(word: "invoice").isEmpty, "the update trigger took its text out of the index")
    }

    func testMatchAndShortQueryFallback() {
        let index = makeIndex()
        let a = UUID(), b = UUID()
        index.store(a, text: "Çalışma saatleri: 09:00\nFATURA no 4471", engine: "vision")
        index.store(b, text: "東京の天気は晴れ", engine: "vision")
        XCTAssertEqual(index.search(word: "calisma"), [a], "folded, found by its unaccented spelling")
        XCTAssertEqual(index.search(word: "ÇALIŞMA"), [a])
        XCTAssertEqual(index.search(word: "fatura no"), [a])
        XCTAssertEqual(index.search(word: "447"), [a], "a substring (trigram)")
        XCTAssertEqual(index.search(word: "天気"), [b], "two characters: instr fallback, no spaces needed")
        XCTAssertEqual(index.search(word: "の天気は"), [b])
        XCTAssertEqual(index.search(word: "09"), [a])
        XCTAssertTrue(index.search(word: "missing").isEmpty)
        XCTAssertTrue(index.search(word: "\"quote").isEmpty, "quotes are escaped")
        let matches = index.matches(words: ["calisma", "4471"], needsWithText: true)
        XCTAssertEqual(matches.byWord["4471"], [a])
        XCTAssertEqual(matches.withText, [a, b])
    }

    func testDeleteAndClear() {
        let index = makeIndex()
        let a = UUID()
        index.store(a, text: "secret token", engine: "vision")
        index.delete(a)
        XCTAssertNil(index.row(a))
        XCTAssertTrue(index.search(word: "secret").isEmpty, "the delete trigger took it out of FTS")
        index.store(a, text: "again", engine: "vision")
        index.clear()
        XCTAssertTrue(index.search(word: "again").isEmpty)
        XCTAssertEqual(index.count([.done]), 0)
    }

    func testFailureIsRetriedOnceThenFailed() {
        let index = makeIndex()
        let a = UUID()
        index.enqueue([a])
        index.recordFailure(a)
        XCTAssertEqual(index.row(a)?.status, .pending)
        XCTAssertEqual(index.row(a)?.attempts, 1)
        index.recordFailure(a)
        XCTAssertEqual(index.row(a)?.status, .failed)
    }

    func testUnreadableFileIsMadeAgain() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("textindex-bad-\(UUID().uuidString).sqlite")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try Data("not a database".utf8).write(to: url)
        let index = TextIndex(url: url)
        let a = UUID()
        index.store(a, text: "works", engine: "vision")
        XCTAssertEqual(index.search(word: "works"), [a])
    }

    func testTextIsCutAtALine() {
        let line = String(repeating: "a", count: 999) + "\n"
        let cut = TextIndex.cut(String(repeating: line, count: 40))
        XCTAssertLessThanOrEqual(cut.count, TextIndex.maxTextLength)
        XCTAssertTrue(cut.hasSuffix("a"))
    }

    func testEligibilityAndThrottle() {
        XCTAssertTrue(TextIndexEligibility.isIndexable(mimeType: "image/png", filename: "a.png", byteSize: 10, isEncrypted: false, isTrashed: false))
        XCTAssertTrue(TextIndexEligibility.isIndexable(mimeType: "application/octet-stream", filename: "a.HEIC", byteSize: 10, isEncrypted: false, isTrashed: false))
        XCTAssertFalse(TextIndexEligibility.isIndexable(mimeType: "image/svg+xml", filename: "a.svg", byteSize: 10, isEncrypted: false, isTrashed: false))
        XCTAssertFalse(TextIndexEligibility.isIndexable(mimeType: "image/png", filename: "a.png", byteSize: 41 * 1024 * 1024, isEncrypted: false, isTrashed: false))
        XCTAssertFalse(TextIndexEligibility.isIndexable(mimeType: "image/png", filename: "a.png", byteSize: 10, isEncrypted: true, isTrashed: false))
        XCTAssertFalse(TextIndexEligibility.isIndexable(mimeType: "application/zip", filename: "folder.zip", byteSize: 10, isEncrypted: false, isTrashed: false))

        XCTAssertNil(TextIndexThrottle.reason(enabled: true, lowPower: false, thermal: .fair, onBattery: true, batteryPercent: 50))
        XCTAssertEqual(TextIndexThrottle.reason(enabled: false, lowPower: false, thermal: .nominal, onBattery: false, batteryPercent: nil), .off)
        XCTAssertEqual(TextIndexThrottle.reason(enabled: true, lowPower: true, thermal: .nominal, onBattery: false, batteryPercent: nil), .lowPower)
        XCTAssertEqual(TextIndexThrottle.reason(enabled: true, lowPower: false, thermal: .serious, onBattery: false, batteryPercent: nil), .thermal)
        XCTAssertEqual(TextIndexThrottle.reason(enabled: true, lowPower: false, thermal: .nominal, onBattery: true, batteryPercent: 19), .lowBattery)
        XCTAssertNil(TextIndexThrottle.reason(enabled: true, lowPower: false, thermal: .nominal, onBattery: false, batteryPercent: 5), "charging")
    }

    /// A generated screenshot with English and Turkish text, read with
    /// Vision and found by "calisma".
    func testScreenshotIsReadAndFound() throws {
        let size = NSSize(width: 1100, height: 220)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black]
        ("Invoice 4471 approved" as NSString).draw(at: NSPoint(x: 30, y: 130), withAttributes: attributes)
        ("Çalışma saatleri" as NSString).draw(at: NSPoint(x: 30, y: 40), withAttributes: attributes)
        image.unlockFocus()
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ocr-index-\(UUID().uuidString).png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let text = TextRecognition.text(in: url, languages: ["tr", "en"])
        let index = makeIndex()
        let id = UUID()
        index.store(id, text: text, engine: "vision")
        XCTAssertEqual(index.search(word: "invoice 4471"), [id], text)
        XCTAssertEqual(index.search(word: "calisma"), [id], text)
        let snippet = try XCTUnwrap(LibrarySearch.snippet(text: try XCTUnwrap(index.text(id)), words: ["calisma"]))
        // Folded: some macOS versions' Vision reads "Calisma" without the
        // Turkish letters (the GitHub runner's does); search still finds it.
        let shown = String(snippet.characters)
        XCTAssertTrue(LibraryFolding.fold(shown).contains("calisma"), shown)
    }
}
