import XCTest

final class LibraryDaySectionTests: XCTestCase {
    private let calendar = Calendar.current

    private func record(_ name: String, at date: Date) -> UploadRecord {
        let record = UploadRecord(localFilename: name, objectKey: name, publicURLString: "https://x/\(name)", destinationID: UUID(),
                                  destinationName: "R2", mimeType: "image/png", byteSize: 1)
        record.createdAt = date
        return record
    }

    private func noon(daysAgo days: Int) -> Date {
        calendar.date(byAdding: DateComponents(day: -days, hour: 12), to: calendar.startOfDay(for: .now))!
    }

    func testGroupsByDayWithOneTitleEach() {
        let old = calendar.date(from: DateComponents(year: 2024, month: 2, day: 29, hour: 9))!
        let sections = LibraryDaySection.sections([
            record("a", at: noon(daysAgo: 0)),
            record("b", at: noon(daysAgo: 1).addingTimeInterval(60)),
            record("c", at: noon(daysAgo: 1)),
            record("d", at: old),
        ])
        XCTAssertEqual(sections.map { $0.records.map(\.localFilename) }, [["a"], ["b", "c"], ["d"]])
        XCTAssertEqual(sections.map(\.title), [
            String(localized: "Today"), String(localized: "Yesterday"), old.formatted(.dateTime.month(.wide).day().year()),
        ])
        XCTAssertEqual(Set(sections.map(\.id)).count, 3)
    }

    /// A collection lists what was added last first, so its days repeat.
    func testRecordsOutOfOrderStayInTheirDay() {
        let sections = LibraryDaySection.sections([
            record("a", at: noon(daysAgo: 5)),
            record("b", at: noon(daysAgo: 2)),
            record("c", at: noon(daysAgo: 5).addingTimeInterval(3600)),
        ])
        XCTAssertEqual(sections.map { $0.records.map(\.localFilename) }, [["a", "c"], ["b"]])
    }

    /// Midnight belongs to the day it starts.
    func testDayBounds() {
        let midnight = calendar.startOfDay(for: noon(daysAgo: 3))
        let sections = LibraryDaySection.sections([
            record("a", at: midnight),
            record("b", at: midnight.addingTimeInterval(-1)),
        ])
        XCTAssertEqual(sections.map(\.date), [midnight, calendar.startOfDay(for: midnight.addingTimeInterval(-1))])
    }

    /// The Library groups its whole history on every update.
    func testALargeHistoryIsQuick() {
        let start = noon(daysAgo: 0)
        let records = (0..<5000).map { record("\($0)", at: start.addingTimeInterval(-Double($0) * 7200)) }
        let began = ContinuousClock.now
        let sections = LibraryDaySection.sections(records)
        XCTAssertGreaterThan(sections.count, 400)
        XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(250))
    }
}
