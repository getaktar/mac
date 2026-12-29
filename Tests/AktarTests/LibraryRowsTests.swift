import SwiftData
import XCTest

/// The Library's lists (LibraryRows.swift, LibraryFilter.swift): what's read
/// of the uploads once and kept, and what a filter leaves of them.
@MainActor
final class LibraryRowsTests: XCTestCase {
    private var container: ModelContainer!
    private var store: LibraryStore!

    override func setUp() async throws {
        let schema = LibraryStoreTests.schema
        container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        store = LibraryStore(modelContext: container.mainContext, isSyncEnabled: { false })
    }

    private func record(_ name: String, destination: UUID = UUID(), folder: UUID? = nil, daysAgo: Double = 0) -> UploadRecord {
        let record = UploadRecord(localFilename: name, objectKey: "2026/\(name)", publicURLString: "https://cdn.example.com/2026/\(name)",
                                  destinationID: destination, destinationName: "R2", mimeType: "image/png", byteSize: 10,
                                  createdAt: Date(timeIntervalSince1970: 1_790_000_000 - daysAgo * 86_400), watchedFolderID: folder)
        container.mainContext.insert(record)
        return record
    }

    // MARK: - Rows

    func testTheSameUploadsKeepTheirList() {
        let cache = LibraryRows()
        let records = (0..<250).map { record("\($0).png") }
        let list = cache.list(of: records)
        XCTAssertEqual(list.rows.map(\.filename), records.map(\.localFilename))
        XCTAssertEqual(cache.list(of: records).version, list.version)
        // A query that ran again gives another array of the same uploads.
        XCTAssertEqual(cache.list(of: records.reversed().reversed()).version, list.version)
    }

    func testAChangedUploadIsReadAgain() {
        let cache = LibraryRows()
        let records = (0..<250).map { record("\($0).png") }
        let before = cache.list(of: records)
        records[120].starredAt = .now
        records[120].note = "Fatura"
        let after = cache.list(of: records)
        XCTAssertNotEqual(after.version, before.version)
        XCTAssertEqual(after.rows.filter(\.isStarred).map(\.id), [records[120].id])
        XCTAssertTrue(after.rows[120].hasNote)
        XCTAssertTrue(after.rows[120].text.contains("fatura"))
        XCTAssertFalse(before.rows[120].text.contains("fatura"))
        // Watched again: a second change is seen too.
        records[120].starredAt = nil
        XCTAssertTrue(cache.list(of: records).rows.allSatisfy { !$0.isStarred })
    }

    func testWhatShowsTheListHearsOfAChange() {
        let cache = LibraryRows()
        let records = [record("a.png"), record("b.png")]
        let heard = expectation(description: "the view updates")
        // Once for the list, and once for the upload itself, which was read
        // while the list was.
        heard.assertForOverFulfill = false
        withObservationTracking { _ = cache.list(of: records) } onChange: { heard.fulfill() }
        records[1].localFilename = "c.png"
        wait(for: [heard], timeout: 1)
        XCTAssertEqual(cache.list(of: records).rows.map(\.filename), ["a.png", "c.png"])
    }

    func testUploadsComeGoAndMove() {
        let cache = LibraryRows()
        let a = record("a.png"), b = record("b.png"), c = record("c.png")
        let first = cache.list(of: [a, b])
        let added = cache.list(of: [c, a, b])
        XCTAssertEqual(added.rows.map(\.filename), ["c.png", "a.png", "b.png"])
        XCTAssertNotEqual(added.version, first.version)
        XCTAssertEqual(cache.list(of: [b, a, c]).rows.map(\.filename), ["b.png", "a.png", "c.png"])
        XCTAssertEqual(cache.list(of: [c]).rows.map(\.filename), ["c.png"])
        XCTAssertTrue(cache.list(of: []).rows.isEmpty)
    }

    func testAMemoWorksOnlyWhenItsKeyChanges() {
        let memo = LibraryMemo<Int, String>()
        var worked = 0
        func value(_ key: Int) -> String { memo.value(for: key) { worked += 1; return "\(key)" } }
        XCTAssertEqual([value(1), value(1), value(2), value(2), value(1)], ["1", "1", "2", "2", "1"])
        XCTAssertEqual(worked, 3)
    }

    // MARK: - Filter

    private func shown(_ filter: LibraryFilter, of records: [UploadRecord], text: LibraryTextMatches = .none) -> [String] {
        filter.apply(to: records.map(LibraryRow.init), snapshot: store.snapshot, text: text).map(\.filename)
    }

    func testScopes() {
        let records = ["a.png", "b.png", "c.png"].map { record($0) }
        records[2].starredAt = .now
        XCTAssertTrue(LibraryFilter().isEmpty)
        XCTAssertEqual(shown(LibraryFilter(), of: records), ["a.png", "b.png", "c.png"])
        XCTAssertEqual(shown(LibraryFilter(scope: .starred), of: records), ["c.png"])
        XCTAssertEqual(shown(LibraryFilter(scope: .only([records[2].id, records[0].id, UUID()])), of: records), ["a.png", "c.png"])
        XCTAssertEqual(shown(LibraryFilter(scope: .only([])), of: records), [])
        // A collection's own order; one that isn't in the history is left out.
        XCTAssertEqual(shown(LibraryFilter(scope: .ordered([records[2].id, UUID(), records[0].id])), of: records), ["c.png", "a.png"])
    }

    func testDestinationAndWatchedFolder() {
        let here = UUID(), there = UUID(), folder = UUID()
        let records = [record("a.png", destination: here), record("b.png", destination: there, folder: folder), record("c.png", destination: here, folder: UUID())]
        XCTAssertEqual(shown(LibraryFilter(destination: here), of: records), ["a.png", "c.png"])
        XCTAssertEqual(shown(LibraryFilter(destinations: [there]), of: records), ["b.png"])
        XCTAssertEqual(shown(LibraryFilter(folder: .any), of: records), ["b.png", "c.png"])
        XCTAssertEqual(shown(LibraryFilter(folder: .one(folder)), of: records), ["b.png"])
        XCTAssertEqual(shown(LibraryFilter(destination: here, folder: .any), of: records), ["c.png"])
    }

    func testSearchInsideAScope() throws {
        let records = ["Invoice 1.png", "Invoice 2.png", "Photo.png"].map { record($0) }
        records[1].starredAt = .now
        records[2].note = "Müşteriye gönderildi"
        XCTAssertEqual(shown(LibraryFilter(query: .parse("invoice")), of: records), ["Invoice 1.png", "Invoice 2.png"])
        XCTAssertEqual(shown(LibraryFilter(scope: .starred, query: .parse("invoice")), of: records), ["Invoice 2.png"])
        XCTAssertEqual(shown(LibraryFilter(query: .parse("musteri has:note")), of: records), ["Photo.png"])
        _ = try store.addTags(named: ["Bug Report"], to: [records[0].id])
        XCTAssertEqual(shown(LibraryFilter(query: .parse("tag:\"bug report\"")), of: records), ["Invoice 1.png"])
        XCTAssertEqual(shown(LibraryFilter(query: .parse("-has:tag invoice")), of: records), ["Invoice 2.png"])
        let read = LibraryTextMatches(byWord: ["total": [records[2].id]], withText: [records[2].id])
        XCTAssertEqual(shown(LibraryFilter(query: .parse("total")), of: records, text: read), ["Photo.png"])
    }

    /// Typing in the search runs this for each letter.
    func testSearchingALargeHistoryIsQuick() {
        let records = (0..<5000).map { record("Screenshot 2026-12-01 at \($0).png", daysAgo: Double($0) / 12) }
        let rows = LibraryRows().list(of: records).rows
        let snapshot = store.snapshot
        // The first search folds every name and link; the ones after it don't.
        _ = LibraryFilter(query: .parse("s")).apply(to: rows, snapshot: snapshot)
        let began = ContinuousClock.now
        XCTAssertEqual(LibraryFilter(query: .parse("at 4999")).apply(to: rows, snapshot: snapshot).count, 1)
        XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(150))
    }
}
