import Foundation

// E3 (docs/aktar-edge.md): private links longer than SigV4's 7 days,
// signed on this Mac with the edge key: the Link picker's 30 days and 1
// year, Copy Temporary Link's longer durations and the local API.

enum EdgeLongLinks {
    /// One day before the year 2101 starts in UTC: 2100-12-31 23:59:59.
    static let latestExpiry = 4_133_980_799
    static let presignedMax: Int64 = 604_800

    /// The expiry of a link made now for `days`.
    static func expiry(days: Int, now: Date = .now) -> Int {
        Int(now.timeIntervalSince1970) + days * 86_400
    }

    /// "Until a Date…": the end of that day (23:59:59) in `calendar`'s time zone.
    static func expiry(endOf day: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: day)
        let next = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return Int(next.timeIntervalSince1970) - 1
    }

    /// The days "Until a Date…" offers: tomorrow to 2100-12-31.
    static func dateRange(now: Date = .now, calendar: Calendar = .current) -> ClosedRange<Date> {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let last = calendar.date(from: DateComponents(year: 2100, month: 12, day: 31)) ?? Date(timeIntervalSince1970: TimeInterval(latestExpiry))
        return tomorrow...max(tomorrow, last)
    }

    /// What `POST /v1/destinations/{id}/links` makes for `expiresIn`
    /// seconds: a presigned link up to 7 days (clamped as before, also
    /// past 7 days without Edge), a long link past 7 days with Edge.
    enum APILink: Equatable {
        case presigned(seconds: Int64)
        case long(expires: Int)
        case tooLate
    }

    static let tooLateMessage = "expiresIn can't reach past the year 2100."

    static func apiLink(expiresIn: Int64?, hasEdge: Bool, now: Date = .now) -> APILink {
        let requested = expiresIn ?? 3600
        if requested > presignedMax, hasEdge {
            let (expires, overflow) = Int(now.timeIntervalSince1970).addingReportingOverflow(Int(clamping: requested))
            return overflow || expires > latestExpiry ? .tooLate : .long(expires: expires)
        }
        return .presigned(seconds: min(max(requested, 60), presignedMax))
    }
}

/// The Link picker of a destination (Settings, the panel): Public, the
/// presigned durations and, with Edge, 30 days and 1 year. Choosing an Edge
/// one also sets `temporaryLink` to 7 days, which an older app (or this one
/// when Edge can't be reached) copies instead.
enum LinkChoice: Hashable, Identifiable {
    case presigned(TemporaryLinkDuration?)
    case edge(days: Int)

    static let edgeDays = [30, 365]

    var id: String {
        switch self {
        case .presigned(let duration): "p\(duration?.rawValue ?? 0)"
        case .edge(let days): "e\(days)"
        }
    }

    static func current(temporaryLink: TemporaryLinkDuration?, linkDays: Int?) -> LinkChoice {
        if let linkDays, edgeDays.contains(linkDays) { return .edge(days: linkDays) }
        return .presigned(temporaryLink)
    }

    static func current(_ destination: DestinationConfig) -> LinkChoice {
        current(temporaryLink: destination.temporaryLink, linkDays: destination.edge?.linkDays)
    }

    static func choices(hasEdge: Bool) -> [LinkChoice] {
        [.presigned(nil)] + TemporaryLinkDuration.allCases.map { .presigned($0) } + (hasEdge ? edgeDays.map { .edge(days: $0) } : [])
    }

    /// The two settings this choice stands for.
    var temporaryLink: TemporaryLinkDuration? {
        switch self {
        case .presigned(let duration): duration
        case .edge: .week
        }
    }

    var linkDays: Int? {
        if case .edge(let days) = self { return days }
        return nil
    }

    func apply(to destination: inout DestinationConfig) {
        destination.temporaryLink = temporaryLink
        // Without Edge only the presigned choices exist.
        if destination.edge == nil {
            if linkDays != nil { destination.temporaryLink = .week }
        } else {
            destination.edge?.linkDays = linkDays
        }
    }

    var label: String {
        switch self {
        case .presigned(let duration): TemporaryLinkDuration.label(duration)
        case .edge(let days): EdgeLinkLabels.days(days)
        }
    }
}

enum EdgeLinkLabels {
    static func days(_ days: Int) -> String {
        days == 365 ? String(localized: "1 year") : String(localized: "30 days")
    }

    static func menuTitle(days: Int) -> String {
        days == 365 ? String(localized: "Valid for 1 Year") : String(localized: "Valid for 30 Days")
    }
}

extension EdgeLinkMaker {
    /// A long private link to `key`, signed here (no request).
    func longLink(key: String, expires: Int, recordID: UUID, destinationID: UUID) -> EdgeLinkEntry {
        let token = EdgeKeys.sign(key: key, expires: expires, edgeKey: edgeKey).token
        let url = EdgeKeys.longLink(base: edge.url, key: key, expires: expires, edgeKey: edgeKey)
        return EdgeLinkEntry(recordId: recordID, kind: .signed, key: key, token: token, url: url, expires: expires, destinationId: destinationID)
    }
}
