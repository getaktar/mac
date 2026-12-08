import Charts
import SwiftData
import SwiftUI

/// Library > Statistics (docs/library.md, part 4): computed on demand from
/// the history on this Mac, with an estimate of what the storage costs.
struct StatisticsView: View {
    /// Selects a row in History.
    let reveal: (UUID) -> Void

    @Environment(AppState.self) private var appState
    @Query(sort: \UploadRecord.createdAt, order: .reverse) private var records: [UploadRecord]
    @State private var range: LibraryStatistics.Range = .allTime
    @State private var priceEditing: DestinationConfig?
    @State private var counting: (destination: DestinationConfig, progress: BulkProgress)?
    @State private var countError: String?
    /// Bumped when a price or a bucket count changes.
    @State private var refresh = 0

    var body: some View {
        let stats = LibraryStatistics.compute(records.map(item), range: range)
        let rows = destinationRows(stats)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Picker("Range", selection: $range) {
                    Text("All Time").tag(LibraryStatistics.Range.allTime)
                    Text("Last 12 Months").tag(LibraryStatistics.Range.last12Months)
                    Text("Last 30 Days").tag(LibraryStatistics.Range.last30Days)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 420)

                HStack(spacing: 16) {
                    tile("Uploads", value: stats.uploads.count.formatted(), detail: bytes(stats.uploads.bytes))
                    tile("Uploaded", value: bytes(stats.uploads.bytes), detail: nil)
                    tile("Stored now", value: bytes(stats.storedNow.bytes), detail: String(localized: "\(stats.storedNow.count) files"))
                }

                section("Per Destination") { destinationTable(rows) }
                section("By Month") { monthChart(stats) }
                HStack(alignment: .top, spacing: 24) {
                    section("By Type") {
                        breakdown(LibraryFileKind.allCases.compactMap { kind in stats.byKind[kind].map { (kind.label, $0) } })
                    }
                    section("By Source") {
                        breakdown(LibraryStatistics.Source.allCases.compactMap { source in stats.bySource[source].map { (sourceLabel(source), $0) } })
                    }
                }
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
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle("Statistics")
        .id(refresh)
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

    private func item(_ record: UploadRecord) -> LibraryStatistics.Item {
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
                let accessKey = (try? KeychainService.load(for: id))?.accessKeyId ?? ""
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

    private func tile(_ title: LocalizedStringKey, value: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.bold()).monospacedDigit()
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    private func section<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }

    private func destinationTable(_ rows: [DestinationRow]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    Text("Destination")
                    Text("Uploads")
                    Text("Stored now")
                    Text("Monthly cost")
                    Text(verbatim: "")
                }
                .font(.caption).foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        Text(verbatim: row.name).lineLimit(1)
                        Text(row.uploads.count.formatted()).monospacedDigit()
                        VStack(alignment: .leading, spacing: 0) {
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

    private func monthChart(_ stats: LibraryStatistics) -> some View {
        Chart(stats.months) { month in
            BarMark(
                x: .value("Month", month.start, unit: .month),
                y: .value("Uploads", month.totals.count)
            )
            .foregroundStyle(Color.accentColor)
            .annotation(position: .top) {
                if month.totals.bytes > 0 {
                    Text(bytes(month.totals.bytes)).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .month)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated))
            }
        }
        .frame(height: 180)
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
