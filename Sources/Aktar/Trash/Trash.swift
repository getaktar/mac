import Foundation

/// Deleted files kept in the bucket for 30 days (docs/trash.md): keys,
/// dates and names, without any storage around them so the tests can use
/// them.
enum Trash {
    static let prefix = ".aktar-trash/"
    static let days = 30
    static let ruleID = "aktar-trash-30d"

    /// One object in the trash, read back from its key.
    struct Entry: Equatable, Sendable {
        let trashKey: String
        /// Where it was before the delete.
        let originalKey: String
        /// The day of the delete (UTC midnight).
        let deletedOn: Date

        var name: String { String(originalKey.split(separator: "/").last ?? "") }
        /// The original folder, "" at the bucket's root.
        var folder: String {
            guard let slash = originalKey.lastIndex(of: "/") else { return "" }
            return String(originalKey[..<slash])
        }
    }

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// "2026-12-04", the day in UTC.
    static func dayName(_ date: Date) -> String {
        let parts = utc.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The date of a "yyyy-MM-dd" folder name, or nil for anything else.
    static func day(named name: String) -> Date? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: utc), let date = utc.date(from: components) else { return nil }
        return date
    }

    static func isTrashKey(_ key: String) -> Bool { key.hasPrefix(prefix) }

    /// `.aktar-trash/2026-12-04/2026/12/x7Kp2.png` for `2026/12/x7Kp2.png`
    /// deleted on 2026-12-04.
    static func key(for originalKey: String, deletedAt: Date) -> String {
        prefix + dayName(deletedAt) + "/" + originalKey
    }

    /// The same delete's folder for another key (a file's share page).
    static func key(for originalKey: String, besides trashKey: String) -> String? {
        entry(forTrashKey: trashKey).map { prefix + dayName($0.deletedOn) + "/" + originalKey }
    }

    static func entry(forTrashKey key: String) -> Entry? {
        guard isTrashKey(key) else { return nil }
        let rest = key.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/"), let day = day(named: String(rest[..<slash])) else { return nil }
        let original = String(rest[rest.index(after: slash)...])
        guard !original.isEmpty, !original.hasSuffix("/") else { return nil }
        return Entry(trashKey: key, originalKey: original, deletedOn: day)
    }

    /// The date the Trash shows for a delete: the record's own deletion time
    /// (`trashedAt`) in local time when there is one, else the folder's UTC
    /// day as it is (formatting that UTC midnight in local time could give
    /// the day before).
    static func deletedDate(deletedOn: Date, deletedAt: Date?, timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        if let deletedAt {
            return deletedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: timeZone))
        }
        return deletedOn.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, timeZone: utc.timeZone))
    }

    /// "Deleted for good in N days": 30 minus the days since the delete,
    /// at least 0.
    static func daysLeft(deletedOn: Date, now: Date = .now) -> Int {
        let today = utc.startOfDay(for: now)
        let passed = utc.dateComponents([.day], from: deletedOn, to: today).day ?? 0
        return max(0, days - passed)
    }

    /// The `.aktar-trash/<date>/` folders the app empties itself (no
    /// lifecycle rule): dated more than 30 days ago. Folders whose name
    /// isn't a date are left alone.
    static func expiredFolders(_ folders: [String], now: Date = .now) -> [String] {
        let today = utc.startOfDay(for: now)
        return folders.filter { folder in
            guard folder.hasPrefix(prefix) else { return false }
            let name = folder.dropFirst(prefix.count).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let day = day(named: name) else { return false }
            return (utc.dateComponents([.day], from: day, to: today).day ?? 0) > days
        }
    }

    /// `name-2.ext`, `name-3.ext`, ... for a restore whose key is taken.
    static func candidate(_ key: String, number: Int) -> String {
        let slash = key.lastIndex(of: "/")
        let folder = slash.map { String(key[...$0]) } ?? ""
        let name = slash.map { String(key[key.index(after: $0)...]) } ?? key
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            return folder + name[..<dot] + "-\(number)" + name[dot...]
        }
        return folder + name + "-\(number)"
    }

    /// What goes with a file in the trash, so the view lists the file
    /// alone: its share pages (`<file>.html`, `<file>.gallery.html` and
    /// their `.closed` copies) and its captions (`<file>.vtt`,
    /// docs/local-transcripts.md).
    static let companionSuffixes = [".html", ".gallery.html", ".html.closed", ".gallery.html.closed", ".vtt"]

    /// Whether `key` leaves the trash for good with the file at `fileKey`.
    /// Not a gallery's page: that's its whole group's, whichever file it's
    /// named after (`GalleryKeeper.pagesLeaving`).
    static func isCompanion(_ key: String, of fileKey: String) -> Bool {
        companionSuffixes.contains { !$0.hasPrefix(".gallery.") && key == fileKey + $0 }
    }

    /// What the Trash view lists: everything but the pages of files that
    /// are listed too, newest delete first. `galleries`: the page keys of
    /// the galleries that files in the trash open.
    static func listed(_ objects: [BucketObject], galleries: Set<String> = []) -> [(entry: Entry, size: Int64)] {
        let keys = Set(objects.map(\.key))
        return objects.compactMap { object -> (Entry, Int64)? in
            guard let entry = entry(forTrashKey: object.key) else { return nil }
            if galleries.contains(entry.originalKey) || galleries.contains(where: { SharePages.closedKey(of: $0) == entry.originalKey }) { return nil }
            for suffix in companionSuffixes where object.key.hasSuffix(suffix) {
                if keys.contains(String(object.key.dropLast(suffix.count))) { return nil }
            }
            return (entry, object.size)
        }
        .sorted { $0.0.deletedOn != $1.0.deletedOn ? $0.0.deletedOn > $1.0.deletedOn : $0.0.trashKey < $1.0.trashKey }
    }
}

/// The destinations whose bucket has the trash rule, so the app doesn't
/// sweep them itself.
@MainActor
final class TrashRuleStore {
    static let shared = TrashRuleStore()
    private static let defaultsKey = "trashRuleDestinations"
    private var ids: Set<String>

    private init() {
        ids = Set(UserDefaults.standard.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func isActive(_ destinationID: UUID) -> Bool { ids.contains(destinationID.uuidString) }

    func set(_ destinationID: UUID, active: Bool) {
        if active { ids.insert(destinationID.uuidString) } else { ids.remove(destinationID.uuidString) }
        UserDefaults.standard.set(Array(ids).sorted(), forKey: Self.defaultsKey)
    }
}
