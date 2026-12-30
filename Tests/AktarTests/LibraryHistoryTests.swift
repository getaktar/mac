import SwiftData
import XCTest

/// The Library's uploads, kept up to date from what each save says it
/// changed: always the same as reading the history again.
@MainActor
final class LibraryHistoryTests: XCTestCase {
    private var container: ModelContainer!
    private let start = Date(timeIntervalSince1970: 1_796_904_000)

    override func setUp() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Only used on macOS 15 and later") }
        let schema = LibraryStoreTests.schema
        container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }

    private var context: ModelContext { container.mainContext }

    @discardableResult
    private func upload(_ name: String, minute: Double) -> UploadRecord {
        let record = UploadRecord(localFilename: name, objectKey: name, publicURLString: "https://cdn.example.com/\(name)",
                                  destinationID: UUID(), destinationName: "R2", mimeType: "image/png", byteSize: 1,
                                  createdAt: start.addingTimeInterval(minute * 60))
        context.insert(record)
        return record
    }

    @available(macOS 15, *)
    private func names(_ history: LibraryHistory) -> [String] {
        history.records(in: context).map(\.localFilename)
    }

    @available(macOS 15, *)
    func testFollowsNewTrashedRestoredAndDeletedUploads() throws {
        let old = upload("old", minute: 1)
        upload("new", minute: 3)
        try context.save()
        let library = LibraryHistory(withoutTrash: true)
        let all = LibraryHistory(withoutTrash: false)
        XCTAssertEqual(names(library), ["new", "old"])
        XCTAssertEqual(names(all), ["new", "old"])

        upload("newest", minute: 4)
        upload("between", minute: 2)
        XCTAssertEqual(names(library), ["new", "old"], "not saved yet")
        try context.save()
        XCTAssertEqual(names(library), ["newest", "new", "between", "old"])

        old.trashedAt = start
        try context.save()
        XCTAssertEqual(names(library), ["newest", "new", "between"])
        XCTAssertEqual(names(all), ["newest", "new", "between", "old"])

        old.trashedAt = nil
        try context.save()
        XCTAssertEqual(names(library), ["newest", "new", "between", "old"])

        context.delete(old)
        try context.save()
        XCTAssertEqual(names(library), ["newest", "new", "between"])
        XCTAssertEqual(names(all), ["newest", "new", "between"])
    }

    @available(macOS 15, *)
    func testAChangedDateMovesTheUpload() throws {
        let first = upload("first", minute: 1)
        upload("second", minute: 2)
        upload("third", minute: 3)
        try context.save()
        let history = LibraryHistory(withoutTrash: true)
        XCTAssertEqual(names(history), ["third", "second", "first"])
        first.createdAt = start.addingTimeInterval(2.5 * 60)
        try context.save()
        XCTAssertEqual(names(history), ["third", "first", "second"])
        first.createdAt = start.addingTimeInterval(9 * 60)
        try context.save()
        XCTAssertEqual(names(history), ["first", "third", "second"])
    }

    /// History sync can change many dates in one save, and the save names
    /// them in any order.
    @available(macOS 15, *)
    func testManyChangedDatesInOneSave() throws {
        var random = SplitMix(state: 3)
        let uploads = (0..<40).map { upload("\($0)", minute: Double($0)) }
        try context.save()
        let history = LibraryHistory(withoutTrash: true)
        _ = history.records(in: context)
        for round in 0..<30 {
            for record in uploads where random.next() % 2 == 0 {
                record.createdAt = start.addingTimeInterval(Double(random.next() % 100_000))
            }
            uploads[Int(random.next() % 40)].trashedAt = round % 2 == 0 ? start : nil
            try context.save()
            let dates = history.records(in: context).map(\.createdAt)
            XCTAssertEqual(dates, dates.sorted(by: >), "round \(round)")
        }
    }

    /// Only a list that changed is a reason to draw the Library again.
    @available(macOS 15, *)
    func testAStarLeavesTheListAlone() throws {
        let record = upload("a", minute: 1)
        try context.save()
        let history = LibraryHistory(withoutTrash: true)
        XCTAssertEqual(names(history), ["a"])
        nonisolated(unsafe) var changed = false
        withObservationTracking { _ = history.records(in: context) } onChange: { changed = true }
        record.starredAt = start
        try context.save()
        XCTAssertFalse(changed)
        XCTAssertTrue(history.records(in: context)[0].isStarred)
        upload("b", minute: 2)
        try context.save()
        XCTAssertTrue(changed)
    }

    @available(macOS 15, *)
    func testAnUploadThatIsInsertedAndTrashedAtOnceStaysOut() throws {
        let history = LibraryHistory(withoutTrash: true)
        XCTAssertEqual(names(history), [])
        upload("gone", minute: 1).trashedAt = start
        upload("here", minute: 1)
        try context.save()
        XCTAssertEqual(names(history), ["here"])
    }

    @available(macOS 15, *)
    func testManyChangesInOneSave() throws {
        let history = LibraryHistory(withoutTrash: true)
        XCTAssertEqual(names(history), [])
        for minute in 0..<1200 { upload("\(minute)", minute: Double(minute)) }
        try context.save()
        XCTAssertEqual(names(history), (0..<1200).reversed().map(String.init))
        for record in history.records(in: context) where Int(record.localFilename)! % 2 == 0 { context.delete(record) }
        try context.save()
        XCTAssertEqual(names(history), (0..<1200).reversed().filter { $0 % 2 == 1 }.map(String.init))
    }

    /// Whatever is saved, the list is what a fetch gives.
    @available(macOS 15, *)
    func testSameAsAFetchAfterManySaves() throws {
        var random = SplitMix(state: 7)
        let history = LibraryHistory(withoutTrash: true)
        _ = history.records(in: context)
        for step in 0..<150 {
            let all = try context.fetch(FetchDescriptor<UploadRecord>())
            for _ in 0...Int(random.next() % 3) {
                let some = all.isEmpty ? nil : all[Int(random.next() % UInt64(all.count))]
                switch random.next() % 5 {
                case 0: if let some, !some.isDeleted { context.delete(some) }
                case 1: some?.trashedAt = some?.trashedAt == nil ? start : nil
                case 2: some?.createdAt = start.addingTimeInterval(Double(random.next() % 100_000))
                default: upload("\(step)-\(random.next())", minute: Double(random.next() % 1_000_000) / 60)
                }
            }
            try context.save()
            let fetched = try context.fetch(FetchDescriptor<UploadRecord>(
                predicate: #Predicate { $0.trashedAt == nil }, sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
            let followed = history.records(in: context)
            XCTAssertEqual(Set(followed.map(\.id)), Set(fetched.map(\.id)), "step \(step)")
            XCTAssertEqual(followed.map(\.createdAt), fetched.map(\.createdAt), "step \(step)")
        }
    }

    private struct SplitMix {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
