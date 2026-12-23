import Foundation

/// Day groups: Today, Yesterday, then dates.
struct LibraryDaySection: Identifiable {
    let id: String
    let date: Date
    let title: String
    let records: [UploadRecord]

    static func sections(_ records: [UploadRecord]) -> [LibraryDaySection] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [UploadRecord]] = [:]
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

enum LibraryDates {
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
