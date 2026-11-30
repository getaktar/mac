import Foundation

/// Expiring uploads ("Delete after N days"). An expiring upload is stored
/// under `tmp/{N}d/` in front of the key the destination's template would
/// produce, and a bucket lifecycle rule per duration deletes everything under
/// that prefix N days after upload, whether or not any Aktar app is still
/// around. The Windows and mobile apps use the same prefixes and rule IDs, so
/// a bucket shared between devices ends up with one set of rules.
enum UploadExpiry {
    /// The only durations offered. Each one is its own prefix and its own
    /// lifecycle rule, so arbitrary values aren't possible. Lifecycle rules
    /// count in whole days, so nothing shorter than a day.
    static let options = [1, 3, 7, 14, 30, 60, 90, 180, 365]

    /// The durations of Aktar 0.24.0 and earlier (desktop 0.18.0, mobile
    /// 1.13.0). A bucket set up by those has only these rules, and a
    /// destination marked active by them is taken to have these.
    static let firstOptions = [1, 7, 14, 30]

    static let rootPrefix = "tmp/"
    static let defaultsKey = "uploadExpiryDays"

    static func prefix(days: Int) -> String {
        "\(rootPrefix)\(days)d/"
    }

    static func ruleID(days: Int) -> String {
        "aktar-expire-\(days)d"
    }

    static func key(_ key: String, days: Int?) -> String {
        guard let days else { return key }
        return prefix(days: days) + key
    }

    /// The duration a key's prefix stands for, or nil if it isn't under one
    /// of the expiring prefixes.
    static func days(forKey key: String) -> Int? {
        options.first { key.hasPrefix(prefix(days: $0)) }
    }

    /// Accepts 0 (off) or one of `options`; anything else is invalid.
    static func isValid(_ days: Int) -> Bool {
        days == 0 || options.contains(days)
    }

    /// What a "Delete after" picker lists: Never, the durations `offered`,
    /// and `selected` too when it isn't one of them, so the picker never
    /// shows blank for a choice saved before the bucket lost that rule.
    static func choices(offered: [Int], selected: Int? = nil) -> [Int] {
        var days = Set(offered)
        if let selected, options.contains(selected) { days.insert(selected) }
        return [0] + options.filter(days.contains)
    }

    static func label(days: Int) -> String {
        switch days {
        case 0: return String(localized: "Never")
        case 1: return String(localized: "1 day")
        default: return String(localized: "\(days) days")
        }
    }

    /// "3, 60 and 90 days" in the app's language.
    static func listLabel(_ days: [Int]) -> String {
        let numbers = days.map { $0.formatted() }
        let list = numbers.formatted(.list(type: .and))
        return days == [1] ? label(days: 1) : String(localized: "\(list) days", comment: "A list of numbers, such as \u{201C}3, 60 and 90\u{201D}.")
    }

    static func deletionLabel(for date: Date, now: Date = .now) -> String {
        if date <= now { return String(localized: "Expired") }
        return String(localized: "Deletes \(date.formatted(.dateTime.month(.abbreviated).day()))")
    }
}

/// Which destinations have Aktar's lifecycle rules in their bucket, and for
/// which durations. Only those offer "Delete after", and only with those
/// durations: without a rule nothing would delete the file while Aktar
/// isn't running. A bucket set up by an older version has the first four
/// rules only; Check Again in the destination's settings adds the rest.
/// Observable so the menu bar updates as soon as a destination is set up.
@MainActor
@Observable
final class ExpiryRuleStore {
    static let shared = ExpiryRuleStore()

    /// Destination ID to the durations whose rule is in its bucket.
    private static let defaultsKey = "expiryRuleDurations"
    /// What versions before the longer durations kept: the IDs of
    /// destinations with all of `UploadExpiry.firstOptions`.
    private static let legacyDefaultsKey = "expiryRulesActiveDestinations"
    private var durationsByID: [String: [Int]]

    private init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.dictionary(forKey: Self.defaultsKey) as? [String: [Int]] {
            durationsByID = saved
        } else {
            let legacy = defaults.stringArray(forKey: Self.legacyDefaultsKey) ?? []
            durationsByID = Dictionary(uniqueKeysWithValues: legacy.map { ($0, UploadExpiry.firstOptions) })
        }
    }

    func isActive(_ destinationID: UUID) -> Bool {
        !durations(destinationID).isEmpty
    }

    /// The durations "Delete after" offers for the destination, shortest
    /// first; empty when its bucket has none of the rules.
    func durations(_ destinationID: UUID) -> [Int] {
        let saved = Set(durationsByID[destinationID.uuidString] ?? [])
        return UploadExpiry.options.filter(saved.contains)
    }

    /// The durations still to be set up on an active destination's bucket.
    func missingDurations(_ destinationID: UUID) -> [Int] {
        guard isActive(destinationID) else { return [] }
        let saved = Set(durations(destinationID))
        return UploadExpiry.options.filter { !saved.contains($0) }
    }

    /// `active: true` is what setting the rules up leaves: every duration.
    func set(_ destinationID: UUID, active: Bool) {
        set(destinationID, durations: active ? UploadExpiry.options : [])
    }

    func set(_ destinationID: UUID, durations: [Int]) {
        let valid = UploadExpiry.options.filter(Set(durations).contains)
        durationsByID[destinationID.uuidString] = valid.isEmpty ? nil : valid
        let defaults = UserDefaults.standard
        defaults.set(durationsByID, forKey: Self.defaultsKey)
        // Kept for a downgrade to a version that only reads this list.
        let legacy = durationsByID.filter { Set($0.value).isSuperset(of: UploadExpiry.firstOptions) }.keys
        defaults.set(Array(legacy), forKey: Self.legacyDefaultsKey)
    }
}
