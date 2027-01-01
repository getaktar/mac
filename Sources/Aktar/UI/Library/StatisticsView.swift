import Charts
import SwiftData
import SwiftUI

/// Library > Statistics (docs/library.md, part 4): computed on demand from
/// the history on this Mac, with an estimate of what the storage costs.
struct StatisticsView: View {
    let kept: StatisticsKept
    /// Selects a row in History.
    let reveal: (UUID) -> Void

    var body: some View {
        HistoryReader(withoutTrash: false, keeper: kept.history) { StatisticsPage(figures: kept.figures, reveal: reveal, records: $0) }
            .onAppear { kept.figures.forgetAccessKeys() }
    }
}

/// What the window keeps for the page, so going back to it doesn't read and
/// count the history again.
@MainActor
final class StatisticsKept {
    fileprivate let history = HistoryKeeper()
    fileprivate let figures = StatisticsFigures()
}

/// What the page counts, kept until an upload changes: reading 5,000 of them
/// takes a tenth of a second, and the range, a price or a sheet work the
/// page out again.
@MainActor
@Observable
private final class StatisticsFigures {
    private var changes = 0
    @ObservationIgnored private var records: [UploadRecord] = []
    @ObservationIgnored private var items: [LibraryStatistics.Item]?
    @ObservationIgnored private var stats: [LibraryStatistics.Range: LibraryStatistics] = [:]
    @ObservationIgnored private var accessKeys: [UUID: String] = [:]

    func items(of records: [UploadRecord]) -> [LibraryStatistics.Item] {
        _ = changes
        if let items, records.count == self.records.count, zip(records, self.records).allSatisfy({ $0 === $1 }) { return items }
        let items = withObservationTracking {
            records.map(Self.item)
        } onChange: { [weak self] in
            Task { @MainActor in self?.changed() }
        }
        self.records = records
        self.items = items
        stats = [:]
        return items
    }

    func stats(of records: [UploadRecord], range: LibraryStatistics.Range) -> LibraryStatistics {
        let items = items(of: records)
        if let known = stats[range] { return known }
        let made = LibraryStatistics.compute(items, range: range)
        stats[range] = made
        return made
    }

    /// From the Keychain, once per destination while the page is open.
    func accessKey(for destinationID: UUID) -> String {
        if let known = accessKeys[destinationID] { return known }
        let key = (try? KeychainService.load(for: destinationID))?.accessKeyId ?? ""
        accessKeys[destinationID] = key
        return key
    }

    /// They may have been changed in Settings since the page was last open.
    func forgetAccessKeys() { accessKeys = [:] }

    private func changed() {
        items = nil
        changes += 1
    }

    private static func item(_ record: UploadRecord) -> LibraryStatistics.Item {
        let source: LibraryStatistics.Source = record.importSource != nil && record.importSource != ShareOnce.source ? .imported
            : record.requestID != nil ? .fileRequests
            : record.watchedFolderID != nil ? .watchedFolders : .byHand
        return LibraryStatistics.Item(
            id: record.id, filename: record.localFilename, destinationID: record.destinationID, destinationName: record.destinationName,
            objectKey: record.objectKey, mimeType: record.mimeType, byteSize: Int64(record.byteSize), createdAt: record.createdAt,
            writtenAt: record.writtenAt, expiresAt: record.expiresAt, remoteDeletedAt: record.remoteDeletedAt,
            isTrashed: record.trashedAt != nil, source: source
        )
    }
}

private struct StatisticsPage: View {
    let figures: StatisticsFigures
    let reveal: (UUID) -> Void
    /// Every upload, also the ones in the trash.
    let records: [UploadRecord]

    @Environment(AppState.self) private var appState
    @State private var range: LibraryStatistics.Range = .allTime
    @State private var priceEditing: DestinationConfig?
    @State private var counting: (destination: DestinationConfig, progress: BulkProgress)?
    @State private var countError: String?
    /// Bumped when a price or a bucket count changes.
    @State private var refresh = 0

    var body: some View {
        let items = figures.items(of: records)
        let stats = figures.stats(of: records, range: range)
        let rows = destinationRows(stats)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text("Counted from this device\u{2019}s history. Aktar has no server, so link opens aren\u{2019}t tracked.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Picker("Range", selection: $range) {
                        Text("All Time").tag(LibraryStatistics.Range.allTime)
                        Text("Last 12 Months").tag(LibraryStatistics.Range.last12Months)
                        Text("Last 30 Days").tag(LibraryStatistics.Range.last30Days)
                    }
                    .labelsHidden()
                    .fixedSize()
                }

                HStack(alignment: .top, spacing: 14) {
                    tile("Uploads", value: stats.uploads.count.formatted(), detail: rangeLabel)
                    tile("Uploaded", value: bytes(stats.uploads.bytes), detail: String(localized: "across \(stats.perDestination.count) destinations"))
                    tile("Stored now", value: bytes(stats.storedNow.bytes), detail: String(localized: "\(stats.storedNow.count) files"))
                    tile("In Trash", value: items.count(where: \.isTrashed).formatted(), detail: nil)
                }

                section("Uploads per day", note: String(localized: "last 30 days \u{00B7} today highlighted")) { dailyChart(items) }
                HStack(alignment: .top, spacing: 14) {
                    section("By Type") {
                        typeBar(LibraryFileKind.allCases.compactMap { kind in stats.byKind[kind].map { (kind.label, $0) } })
                    }
                    section("By Source") {
                        breakdown(LibraryStatistics.Source.allCases.compactMap { source in stats.bySource[source].map { (sourceLabel(source), $0) } })
                    }
                }
                // Both cards as tall as the taller one.
                .fixedSize(horizontal: false, vertical: true)
                section("By Destination") { destinationTable(rows) }
                section("By Month", note: String(localized: "Uploads")) { monthChart(stats) }
                section("Largest Stored Files") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(stats.largest, id: \.id) { item in
                            Button { reveal(item.id) } label: {
                                HStack {
                                    Text(verbatim: item.filename).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(bytes(item.byteSize)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        if stats.largest.isEmpty { Text("Nothing stored yet.").foregroundStyle(.secondary) }
                    }
                }
                Text("From your history on this device. Files uploaded from other devices or without Aktar, thumbnails, share pages, the trash and old versions aren\u{2019}t counted unless you count the bucket.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(maxWidth: 1120, alignment: .leading)
            // The page fills the window, so its background and the scroll
            // bar reach the edges; only the cards stop growing.
            .frame(maxWidth: .infinity)
        }
        .background(SettingsColor.page)
        .sheet(item: $priceEditing) { destination in
            SetPriceSheet(destination: destination) { refresh += 1 }
        }
        .sheet(isPresented: Binding(get: { counting != nil }, set: { if !$0 { counting = nil } })) {
            if let counting { BulkProgressSheet(progress: counting.progress) }
        }
        .alert("Couldn\u{2019}t count the bucket", isPresented: Binding(get: { countError != nil }, set: { if !$0 { countError = nil } })) {
            Button("OK") {}
        } message: {
            Text(countError ?? "")
        }
    }

    // MARK: - Data

    private struct DestinationRow: Identifiable {
        let id: UUID
        let name: String
        let destination: DestinationConfig?
        let uploads: LibraryStatistics.Totals
        let stored: LibraryStatistics.Totals
        let count: BucketCount?
        let price: StoragePrice?
        let isOverride: Bool
        var cost: Double?
    }

    private func destinationRows(_ stats: LibraryStatistics) -> [DestinationRow] {
        _ = refresh
        let overrides = PriceOverride.all()
        let counts = BucketCount.all()
        var rows: [DestinationRow] = []
        var inputs: [CostEstimator.Input] = []
        var ids = stats.perDestination.keys.map { $0 }
        for destination in appState.destinationStore.destinations where !ids.contains(destination.id) { ids.append(destination.id) }
        for id in ids {
            let destination = appState.destinationStore.destinations.first { $0.id == id }
            let entry = stats.perDestination[id]
            let count = counts[id.uuidString].flatMap { $0.isFresh() ? $0 : nil }
            let override = overrides[id.uuidString]
            let price = override?.price ?? destination.flatMap { CostEstimator.listPrice(preset: $0.preset, s3Provider: $0.s3Provider) }
            let stored = count?.bytes ?? entry?.stored.bytes ?? 0
            rows.append(DestinationRow(
                id: id, name: destination?.name ?? entry?.name ?? "", destination: destination,
                uploads: entry?.uploads ?? .init(), stored: entry?.stored ?? .init(), count: count, price: destination == nil ? nil : price,
                isOverride: override != nil
            ))
            if let destination, let price {
                let accessKey = figures.accessKey(for: id)
                inputs.append(CostEstimator.Input(
                    destinationID: id,
                    accountKey: CostEstimator.accountKey(preset: destination.preset, s3Provider: destination.s3Provider, endpoint: destination.endpoint, accessKeyID: accessKey),
                    storedBytes: stored, price: price, isOverride: override != nil
                ))
            }
        }
        let costs = CostEstimator.estimate(inputs)
        for index in rows.indices { rows[index].cost = costs[rows[index].id] }
        return rows.sorted { ($0.destination == nil ? 1 : 0, $0.name) < ($1.destination == nil ? 1 : 0, $1.name) }
    }

    // MARK: - Views

    private var rangeLabel: String {
        switch range {
        case .allTime: String(localized: "All Time")
        case .last12Months: String(localized: "Last 12 Months")
        case .last30Days: String(localized: "Last 30 Days")
        }
    }

    private func tile(_ title: LocalizedStringKey, value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .bold)).monospacedDigit()
            Text(detail ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(.separator))
    }

    private func section<Content: View>(_ title: LocalizedStringKey, note: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.headline)
                if let note { Text(verbatim: note).font(.callout).foregroundStyle(.secondary) }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.background, in: RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(.separator))
    }

    /// Uploads on each of the last 30 days, today in full blue.
    private func dailyChart(_ items: [LibraryStatistics.Item]) -> some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let days = (0..<30).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let start = days.first ?? today
        var counts: [Date: Int] = [:]
        for item in items where item.createdAt >= start {
            counts[calendar.startOfDay(for: item.createdAt), default: 0] += 1
        }
        return Chart(days, id: \.self) { day in
            BarMark(x: .value("Day", day, unit: .day), y: .value("Uploads", counts[day] ?? 0))
                .foregroundStyle(day == today ? AktarColor.signal : AktarColor.signal.opacity(0.4))
                .cornerRadius(3)
        }
        .chartXAxis {
            // The outer two stay inside the chart; Charts would leave out
            // one that doesn't fit, and Today is the one that matters.
            AxisMarks(values: [days.first ?? today, days[days.count / 2], today]) { value in
                AxisValueLabel(
                    anchor: value.index == 0 ? .topLeading : value.index == value.count - 1 ? .topTrailing : .top,
                    collisionResolution: .disabled
                ) {
                    if let date = value.as(Date.self) {
                        Text(date == today ? String(localized: "Today") : date.formatted(.dateTime.month(.abbreviated).day()))
                    }
                }
            }
        }
        .frame(height: 170)
    }

    /// One bar split by kind, with a legend of shares.
    private func typeBar(_ entries: [(String, LibraryStatistics.Totals)]) -> some View {
        let total = max(entries.reduce(0) { $0 + $1.1.count }, 1)
        let shades: [Double] = [1, 0.7, 0.45, 0.25, 0.15]
        return VStack(alignment: .leading, spacing: 12) {
            GeometryReader { geometry in
                HStack(spacing: 3) {
                    ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(AktarColor.signal.opacity(shades[min(index, shades.count - 1)]))
                            .frame(width: max(2, (geometry.size.width - CGFloat(entries.count) * 3) * CGFloat(entry.1.count) / CGFloat(total)))
                    }
                }
            }
            .frame(height: 12)
            FlowLegend(items: entries.enumerated().map { index, entry in
                (entry.0, (Double(entry.1.count) / Double(total)).formatted(.percent.precision(.fractionLength(0))), AktarColor.signal.opacity(shades[min(index, shades.count - 1)]))
            })
            if entries.isEmpty { Text("No uploads in this range.").foregroundStyle(.secondary) }
        }
        .frame(minWidth: 260)
    }

    private func destinationTable(_ rows: [DestinationRow]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Text("Destination").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Uploads").gridColumnAlignment(.trailing)
                    Text("Stored now").gridColumnAlignment(.trailing)
                    Text("Monthly cost").gridColumnAlignment(.trailing)
                    Color.clear.frame(width: 1, height: 1).gridColumnAlignment(.trailing)
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(rows) { row in
                    Divider()
                    GridRow {
                        Text(verbatim: row.name).lineLimit(1)
                        Text(row.uploads.count.formatted()).monospacedDigit()
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(bytes(row.count?.bytes ?? row.stored.bytes)).monospacedDigit()
                            if let count = row.count {
                                Text("Counted \(count.countedAt.formatted(date: .abbreviated, time: .omitted))").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        costText(row).help(costHelp(row))
                        if let destination = row.destination {
                            Menu {
                                Button("Set Price\u{2026}") { priceEditing = destination }
                                if row.isOverride {
                                    Button("Use the List Price") {
                                        PriceOverride.set(nil, for: destination.id)
                                        refresh += 1
                                    }
                                }
                                if destination.capabilities.list {
                                    Button("Count Everything in the Bucket") { count(destination) }
                                        .help("Lists every file. On Amazon S3 this costs a little (list requests).")
                                }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        } else {
                            Text(verbatim: "")
                        }
                    }
                    .foregroundStyle(row.destination == nil ? .secondary : .primary)
                }
            }
            let totals = Dictionary(grouping: rows.compactMap { row in row.cost.map { (row.price?.currency ?? "USD", $0) } }, by: \.0)
                .mapValues { $0.reduce(0) { $0 + $1.1 } }
            if !totals.isEmpty {
                Text("Total: \(totals.sorted { $0.key < $1.key }.map { CostEstimator.format($0.value, currency: $0.key) }.formatted(.list(type: .and)))")
                    .font(.callout.bold())
            }
            Text("Prices as of \(S3Providers.prices.pricesAsOf ?? "2026-12-06"), approximate list prices without tax. Check your provider\u{2019}s bill.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Free tiers and base fees are per account. Destinations with the same service and keys count as one account; different keys of one account look like two.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func costText(_ row: DestinationRow) -> some View {
        if row.destination == nil {
            Text(verbatim: "")
        } else if let cost = row.cost, let price = row.price {
            Text(CostEstimator.format(cost, currency: price.currency) + (row.isOverride ? " *" : "")).monospacedDigit()
        } else {
            Button("Unknown, set a price") { priceEditing = row.destination }
                .buttonStyle(.link)
        }
    }

    private func costHelp(_ row: DestinationRow) -> String {
        guard let price = row.price else { return "" }
        var parts: [String] = []
        if row.isOverride { parts.append(String(localized: "Your price.")) }
        if let note = price.note { parts.append(note) }
        if let egress = price.egress { parts.append(egress) }
        if let days = price.minimumDays { parts.append(String(localized: "Files are billed for at least \(days) days.")) }
        if price.egress != nil || price.minimumDays != nil {
            parts.append(String(localized: "Storage only: egress, requests and minimum storage durations aren\u{2019}t counted."))
        }
        if let source = price.source { parts.append(source) }
        return parts.joined(separator: "\n")
    }

    private static func monthKey(_ start: Date) -> String { start.ISO8601Format() }

    private func monthChart(_ stats: LibraryStatistics) -> some View {
        // By name, not by date: a date axis puts the first and the last
        // month's label beside its bar.
        let months = Dictionary(uniqueKeysWithValues: stats.months.map { (Self.monthKey($0.start), $0) })
        return Chart(stats.months) { month in
            BarMark(
                x: .value("Month", Self.monthKey(month.start)),
                y: .value("Uploads", month.totals.count)
            )
            .foregroundStyle(Color.accentColor)
            .cornerRadius(3)
            // What the bar's height says; the size goes under the month.
            .annotation(position: .top) {
                if month.totals.count > 0 {
                    Text(month.totals.count.formatted()).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .chartXAxis {
            AxisMarks { value in
                AxisValueLabel(collisionResolution: .disabled) {
                    if let month = value.as(String.self).flatMap({ months[$0] }) {
                        VStack(spacing: 1) {
                            Text(month.start.formatted(.dateTime.month(.abbreviated)))
                            if month.totals.bytes > 0 {
                                Text(bytes(month.totals.bytes)).font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .frame(height: 190)
    }

    private func breakdown(_ entries: [(String, LibraryStatistics.Totals)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(entries, id: \.0) { label, totals in
                HStack {
                    Text(verbatim: label)
                    Spacer()
                    Text(totals.count.formatted()).monospacedDigit()
                    Text(bytes(totals.bytes)).foregroundStyle(.secondary).monospacedDigit().frame(width: 80, alignment: .trailing)
                }
            }
            if entries.isEmpty { Text("No uploads in this range.").foregroundStyle(.secondary) }
        }
        .frame(minWidth: 260)
    }

    private func sourceLabel(_ source: LibraryStatistics.Source) -> String {
        switch source {
        case .byHand: String(localized: "By hand")
        case .watchedFolders: String(localized: "Watched folders")
        case .fileRequests: String(localized: "File requests")
        case .imported: String(localized: "Imported")
        }
    }

    private func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    private func count(_ destination: DestinationConfig) {
        let progress = BulkProgress(title: String(localized: "Counting the files in \(destination.name)\u{2026}"), total: 0)
        counting = (destination, progress)
        Task {
            do {
                _ = try await appState.uploadManager.countBucket(destination, progress: progress)
            } catch is CancellationError {
            } catch {
                countError = BulkReport.shortReason(error)
            }
            counting = nil
            refresh += 1
        }
    }
}

/// Set Price...: per GB-month, USD or EUR, an optional monthly base; on
/// this Mac only.
private struct SetPriceSheet: View {
    let destination: DestinationConfig
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var perGB = ""
    @State private var base = ""
    @State private var currency = "USD"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set Price for \(destination.name)").font(.headline)
            Form {
                TextField("Per GB per month", text: $perGB)
                TextField("Monthly base (optional)", text: $base)
                Picker("Currency", selection: $currency) {
                    Text(verbatim: "USD").tag("USD")
                    Text(verbatim: "EUR").tag("EUR")
                }
            }
            Text("Kept on this Mac only.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    PriceOverride.set(PriceOverride(perGBMonth: number(perGB) ?? 0, currency: currency, baseMonthly: number(base)), for: destination.id)
                    saved()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(number(perGB) == nil)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            if let existing = PriceOverride.all()[destination.id.uuidString] {
                perGB = existing.perGBMonth.formatted()
                base = existing.baseMonthly?.formatted() ?? ""
                currency = existing.currency
            }
        }
    }

    private func number(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return (try? Double(trimmed, format: .number)) ?? Double(trimmed.replacingOccurrences(of: ",", with: "."))
    }
}

/// "Images 64%  Video 21%" with a swatch each, wrapping.
private struct FlowLegend: View {
    let items: [(String, String, Color)]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(item.2).frame(width: 10, height: 10)
                    Text(verbatim: item.0)
                    Text(verbatim: item.1).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }
}
