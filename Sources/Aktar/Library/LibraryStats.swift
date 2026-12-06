import Foundation

/// A storage price (docs/library.md, "Price data"): `price` on each entry
/// of docs/s3-providers.json and `presetPrices` for the built-in presets.
struct StoragePrice: Codable, Hashable, Sendable {
    var currency: String
    /// "GB" (10^9 bytes) or "GiB" (2^30).
    var unit: String?
    var perGBMonth: Double
    var freeGB: Double?
    var freePlanGB: Double?
    var includedGB: Double?
    var baseMonthly: Double?
    var minimumMonthly: Double?
    var minimumBilledGB: Double?
    var minimumDays: Int?
    var egress: String?
    var note: String?
    var source: String?

    init(currency: String, unit: String? = "GB", perGBMonth: Double, freeGB: Double? = nil, freePlanGB: Double? = nil,
         includedGB: Double? = nil, baseMonthly: Double? = nil, minimumMonthly: Double? = nil, minimumBilledGB: Double? = nil,
         minimumDays: Int? = nil, egress: String? = nil, note: String? = nil, source: String? = nil) {
        self.currency = currency
        self.unit = unit
        self.perGBMonth = perGBMonth
        self.freeGB = freeGB
        self.freePlanGB = freePlanGB
        self.includedGB = includedGB
        self.baseMonthly = baseMonthly
        self.minimumMonthly = minimumMonthly
        self.minimumBilledGB = minimumBilledGB
        self.minimumDays = minimumDays
        self.egress = egress
        self.note = note
        self.source = source
    }

    var bytesPerGB: Double { unit == "GiB" ? 1_073_741_824 : 1_000_000_000 }

    /// Whether the account's free tier or base fee is shared by its
    /// destinations.
    var hasAccountParts: Bool {
        freeGB != nil || freePlanGB != nil || includedGB != nil || baseMonthly != nil || minimumMonthly != nil || minimumBilledGB != nil
    }
}

/// Your Price: Set Price... per destination, on this Mac only
/// (`statsPriceOverrides`).
struct PriceOverride: Codable, Hashable, Sendable {
    var perGBMonth: Double
    var currency: String
    var baseMonthly: Double?

    var price: StoragePrice {
        StoragePrice(currency: currency, unit: "GB", perGBMonth: perGBMonth, baseMonthly: baseMonthly)
    }

    static let defaultsKey = "statsPriceOverrides"

    static func all(_ defaults: UserDefaults = .standard) -> [String: PriceOverride] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: PriceOverride].self, from: data)) ?? [:]
    }

    static func set(_ value: PriceOverride?, for destinationID: UUID, defaults: UserDefaults = .standard) {
        var all = all(defaults)
        all[destinationID.uuidString] = value
        defaults.set(try? JSONEncoder().encode(all), forKey: defaultsKey)
    }
}

/// Count Everything in the Bucket, kept with its date
/// (`statsBucketCounts`, per destination id).
struct BucketCount: Codable, Hashable, Sendable {
    var objects: Int
    var bytes: Int64
    /// Aktar's own: thumbnail folders, `.aktar-trash/`, `.aktar/`, pages.
    var aktarBytes: Int64
    var countedAt: Date
    /// Stopped at 1,000,000 objects.
    var truncated: Bool = false

    static let defaultsKey = "statsBucketCounts"
    static let maxObjects = 1_000_000
    static let freshDays = 30

    func isFresh(now: Date = .now) -> Bool {
        now.timeIntervalSince(countedAt) < TimeInterval(Self.freshDays) * 86_400
    }

    static func all(_ defaults: UserDefaults = .standard) -> [String: BucketCount] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: BucketCount].self, from: data)) ?? [:]
    }

    static func set(_ value: BucketCount?, for destinationID: UUID, defaults: UserDefaults = .standard) {
        var all = all(defaults)
        all[destinationID.uuidString] = value
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        defaults.set(try? encoder.encode(all), forKey: defaultsKey)
    }

    /// Whether a key is Aktar's own rather than an upload.
    static func isAktarOwn(_ key: String, thumbnailPrefixes: [String]) -> Bool {
        key.hasPrefix(".aktar/") || Trash.isTrashKey(key) || SharePages.isPageKey(key) || key.hasSuffix(".html.closed")
            || ThumbnailKeys.isThumbnail(key, prefixes: thumbnailPrefixes)
    }
}

/// The estimated monthly cost (docs/library.md, "Estimated monthly cost").
enum CostEstimator {
    /// One destination's price input.
    struct Input: Equatable {
        var destinationID: UUID
        /// Destinations with the same key are one account: free tiers and
        /// base fees are counted once and split by stored size.
        var accountKey: String
        var storedBytes: Int64
        var price: StoragePrice?
        /// Set Price...: always per destination, never grouped.
        var isOverride = false
    }

    /// The formula for one account:
    /// billableGB = max(storedGB, minimumBilledGB ?? 0)
    /// cost = (baseMonthly ?? 0) + max(0, billableGB - included - free) * perGBMonth
    /// cost = max(cost, minimumMonthly ?? 0)
    /// cost = 0 when freePlanGB is set and storedGB <= freePlanGB
    static func monthlyCost(storedBytes: Int64, price: StoragePrice) -> Double {
        let storedGB = Double(storedBytes) / price.bytesPerGB
        if let freePlan = price.freePlanGB, storedGB <= freePlan { return 0 }
        let billable = max(storedGB, price.minimumBilledGB ?? 0)
        var cost = (price.baseMonthly ?? 0) + max(0, billable - (price.includedGB ?? 0) - (price.freeGB ?? 0)) * price.perGBMonth
        cost = max(cost, price.minimumMonthly ?? 0)
        return cost
    }

    /// Each destination's cost: an account's cost split by stored size
    /// (evenly when nothing is stored). Nil for a destination without a
    /// price.
    static func estimate(_ inputs: [Input]) -> [UUID: Double] {
        var result: [UUID: Double] = [:]
        var groups: [String: [Input]] = [:]
        var order: [String] = []
        for input in inputs {
            guard let price = input.price else { continue }
            if input.isOverride || !price.hasAccountParts {
                result[input.destinationID] = monthlyCost(storedBytes: input.storedBytes, price: price)
                continue
            }
            let key = input.accountKey + "|" + price.currency
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(input)
        }
        for key in order {
            guard let members = groups[key], let price = members.first?.price else { continue }
            let total = members.reduce(Int64(0)) { $0 + $1.storedBytes }
            let cost = monthlyCost(storedBytes: total, price: price)
            for member in members {
                let share = total > 0 ? Double(member.storedBytes) / Double(total) : 1 / Double(members.count)
                result[member.destinationID] = cost * share
            }
        }
        return result
    }

    /// Which account a destination is on: the same preset (or S3 service)
    /// and, for R2, the same account id (the endpoint's host,
    /// `<account>.r2.cloudflarestorage.com`); for the others the same
    /// endpoint and access key id. A guess: two keys of one account look
    /// like two accounts.
    static func accountKey(preset: ProviderPreset, s3Provider: String?, endpoint: String, accessKeyID: String) -> String {
        let service = preset == .customS3 ? "customS3:" + (s3Provider ?? "") : preset.rawValue
        let host = (URL(string: endpoint.contains("://") ? endpoint : "https://" + endpoint)?.host() ?? endpoint).lowercased()
        if preset == .cloudflareR2 {
            let account = host.hasSuffix(".r2.cloudflarestorage.com") ? String(host.split(separator: ".").first ?? "") : host
            return service + "|" + account
        }
        return service + "|" + host + "|" + accessKeyID
    }

    /// The list price for a destination: its preset's, or its S3 service's
    /// for Other S3-Compatible; nil when unknown.
    static func listPrice(preset: ProviderPreset, s3Provider: String?, prices: S3Providers.PriceFile = S3Providers.prices, services: [S3ProviderPreset] = S3Providers.all) -> StoragePrice? {
        if preset == .customS3 {
            guard let id = s3Provider, let service = services.first(where: { $0.id == id }) else { return nil }
            return service.price
        }
        return prices.presetPrices?[preset.rawValue] ?? nil
    }

    /// "$1.23" / "1,23 €"
    static func format(_ amount: Double, currency: String) -> String {
        amount.formatted(.currency(code: currency).precision(.fractionLength(amount > 0 && amount < 0.01 ? 4 : 2)))
    }
}

/// The numbers of Library > Statistics, from the history on this Mac.
struct LibraryStatistics {
    enum Range: String, CaseIterable, Identifiable {
        case allTime, last12Months, last30Days
        var id: String { rawValue }

        func start(now: Date, calendar: Calendar = .current) -> Date? {
            switch self {
            case .allTime: nil
            case .last12Months: calendar.date(byAdding: .month, value: -12, to: now)
            case .last30Days: calendar.date(byAdding: .day, value: -30, to: now)
            }
        }
    }

    enum Source: String, CaseIterable {
        case byHand, watchedFolders, fileRequests, imported
    }

    /// One record, as Statistics needs it.
    struct Item {
        var id: UUID
        var filename: String
        var destinationID: UUID
        var destinationName: String
        var objectKey: String
        var mimeType: String
        var byteSize: Int64
        var createdAt: Date
        var writtenAt: Date
        var expiresAt: Date?
        var remoteDeletedAt: Date?
        var isTrashed: Bool
        var source: Source
    }

    struct Totals: Equatable {
        var count = 0
        var bytes: Int64 = 0

        mutating func add(_ size: Int64) {
            count += 1
            bytes += size
        }
    }

    struct Month: Identifiable, Equatable {
        var id: Date { start }
        var start: Date
        var totals: Totals
    }

    var uploads = Totals()
    var storedNow = Totals()
    var perDestination: [UUID: (name: String, uploads: Totals, stored: Totals)] = [:]
    var months: [Month] = []
    var byKind: [LibraryFileKind: Totals] = [:]
    var bySource: [Source: Totals] = [:]
    var largest: [Item] = []

    static func compute(_ items: [Item], range: Range, now: Date = .now, calendar: Calendar = .current) -> LibraryStatistics {
        var stats = LibraryStatistics()
        let start = range.start(now: now, calendar: calendar)
        // The newest write per destination and key: an older record at the
        // same key was superseded.
        var newest: [String: Date] = [:]
        for item in items where !item.isTrashed {
            let key = item.destinationID.uuidString + "\n" + item.objectKey
            newest[key] = max(newest[key] ?? .distantPast, item.writtenAt)
        }
        var monthTotals: [Date: Totals] = [:]
        var stored: [Item] = []
        for item in items where !item.isTrashed {
            var entry = stats.perDestination[item.destinationID] ?? (item.destinationName, Totals(), Totals())
            if start.map({ item.createdAt >= $0 }) ?? true {
                stats.uploads.add(item.byteSize)
                entry.uploads.add(item.byteSize)
                stats.byKind[LibraryFileKind.of(mimeType: item.mimeType), default: Totals()].add(item.byteSize)
                stats.bySource[item.source, default: Totals()].add(item.byteSize)
                if let month = calendar.dateInterval(of: .month, for: item.createdAt)?.start {
                    monthTotals[month, default: Totals()].add(item.byteSize)
                }
            }
            let key = item.destinationID.uuidString + "\n" + item.objectKey
            let isStored = item.remoteDeletedAt == nil
                && (item.expiresAt.map { $0 > now } ?? true)
                && (newest[key] ?? item.writtenAt) <= item.writtenAt
            if isStored {
                stats.storedNow.add(item.byteSize)
                entry.stored.add(item.byteSize)
                stored.append(item)
            }
            stats.perDestination[item.destinationID] = entry
        }
        // By month: the last 12 months, or the months in the range.
        let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let monthCount: Int
        switch range {
        case .last30Days: monthCount = 2
        case .last12Months, .allTime: monthCount = 12
        }
        stats.months = (0..<monthCount).reversed().compactMap { offset in
            guard let month = calendar.date(byAdding: .month, value: -offset, to: thisMonth) else { return nil }
            return Month(start: month, totals: monthTotals[month] ?? Totals())
        }
        stats.largest = Array(stored.sorted { $0.byteSize > $1.byteSize }.prefix(10))
        return stats
    }
}
