import Foundation

/// Something with the date it's listed under.
protocol LibraryDated {
    var createdAt: Date { get }
}

extension UploadRecord: LibraryDated {}

/// Day groups: Today, Yesterday, then dates.
struct LibraryDaySection<Item: LibraryDated>: Identifiable {
    let id: String
    let date: Date
    let title: String
    let records: [Item]

    static func sections(_ records: [Item]) -> [LibraryDaySection] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [Item]] = [:]
        // Newest first as a rule, so most records are of the last one's day.
        var last: DateInterval?
        for record in records {
            let date = record.createdAt
            let day: Date
            if let last, date >= last.start, date < last.end {
                day = last.start
            } else {
                last = calendar.dateInterval(of: .day, for: date)
                day = last?.start ?? calendar.startOfDay(for: date)
            }
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(record)
        }
        return order.map { day in
            LibraryDaySection(id: day.ISO8601Format(), date: day, title: LibraryDates.dayTitle(day), records: buckets[day] ?? [])
        }
    }
}

/// The day groups of a list, kept until the list or the day changes.
@MainActor
final class LibraryDays {
    private struct Key: Equatable {
        let list: Int
        let today: Date
    }

    private let sections = LibraryMemo<Key, [LibraryDaySection<LibraryRow>]>()

    func sections(of list: LibraryList) -> [LibraryDaySection<LibraryRow>] {
        sections.value(for: Key(list: list.version, today: Calendar.current.startOfDay(for: .now))) { LibraryDaySection.sections(list.rows) }
    }
}

enum LibraryDates {
    /// Now, without the seconds: what "older than 90 days" counts from in
    /// a list that's kept while nothing in it changes.
    static var thisMinute: Date {
        Date(timeIntervalSinceReferenceDate: (Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }

    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: .now)
        return sameYear ? day.formatted(.dateTime.month(.wide).day()) : day.formatted(.dateTime.month(.wide).day().year())
    }

    /// "Today 13:11", "Dec 7 14:02".
    static func short(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return String(localized: "Today \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday \(time)") }
        return "\(date.formatted(.dateTime.month(.abbreviated).day())) \(time)"
    }
}
