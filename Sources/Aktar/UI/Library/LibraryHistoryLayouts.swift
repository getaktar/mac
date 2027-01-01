import SwiftUI
import AppKit

// The layouts that show the History list (or a filter of it) in another
// shape: Grid, Table, Wall, Timeline, Calendar, Viewer and Photos.

// MARK: - Grid

struct LibraryGridLayout: View {
    let context: LibraryAltContext
    let inspector: AnyView
    @Environment(AppState.self) private var appState
    @State private var days = LibraryDays()

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16, alignment: .top)]

    var body: some View {
        let selection = context.selection.wrappedValue
        LibrarySidePanel {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(days.sections(of: context.list)) { section in
                        Text(section.title)
                            .font(.headline)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                            ForEach(section.records) { row in cell(row, selected: selection.contains(row.id)) }
                        }
                    }
                }
                .padding(20)
            }
            .background(Color(nsColor: .controlBackgroundColor))
        } panel: {
            inspector
        }
    }

    private func cell(_ row: LibraryRow, selected: Bool) -> some View {
        let record = row.record
        let tags = appState.repository.library.snapshot.tags(of: record.id)
        return VStack(alignment: .leading, spacing: 4) {
            // The tile takes the column's width and the thumbnail fills it:
            // a wide picture filling on its own would widen the tile past
            // its column and cut the first one off at the left edge.
            Color.clear
                .aspectRatio(4 / 3, contentMode: .fit)
                .overlay { LibraryFillThumbnail(record: record) }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topTrailing) {
                    if record.isStarred {
                        Image(systemName: "star.fill").font(.caption).foregroundStyle(.yellow).padding(7)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 3 : 1)
                }
                .opacity(context.deleting.contains(record.id) ? 0.5 : 1)
            Text(record.localFilename)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 5) {
                Text(verbatim: "\(record.destinationName) \u{00B7} \(LibraryBytes.string(record.byteSize))")
                    .lineLimit(1)
                TagDots(tags: tags)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { context.zoom(record) }
        .onTapGesture { context.click(row) }
        .contextMenu { context.menu(record) }
        .draggable(context.dragPayload(for: row))
    }
}

// MARK: - Table

struct LibraryTableLayout: View {
    let context: LibraryAltContext
    @Environment(AppState.self) private var appState
    @State private var sortOrder = [KeyPathComparator(\LibraryRow.createdAt, order: .reverse)]
    @State private var kind: LibraryViewKind?
    @State private var destination: UUID?
    @State private var dateRange: DateRange = .any
    @State private var tag: UUID?
    @State private var status: Status = .all
    @State private var sorted = LibraryMemo<Shown, [LibraryRow]>()

    enum DateRange: CaseIterable { case any, today, week, month }
    enum Status: CaseIterable { case all, starred, broken }

    /// What the rows depend on: filtering and sorting a long history again
    /// for every click is what makes one slow.
    private struct Shown: Equatable {
        let list: Int
        let sortOrder: [KeyPathComparator<LibraryRow>]
        let kind: LibraryViewKind?
        let destination: UUID?
        let since: Date?
        let tagged: Set<UUID>?
        let starred: Bool
        let broken: Set<UUID>?
    }

    private var rows: [LibraryRow] {
        let now = LibraryDates.thisMinute
        let since: Date? = switch dateRange {
        case .any: nil
        case .today: Calendar.current.startOfDay(for: now)
        case .week: now.addingTimeInterval(-7 * 86_400)
        case .month: now.addingTimeInterval(-30 * 86_400)
        }
        let snapshot = appState.repository.library.snapshot
        let shown = Shown(
            list: context.list.version, sortOrder: sortOrder, kind: kind, destination: destination, since: since,
            tagged: tag.map { Set(snapshot.memberships(.tag, groupID: $0)) },
            starred: status == .starred, broken: status == .broken ? appState.linkHealth.brokenIDs : nil
        )
        return sorted.value(for: shown) {
            context.rows.filter { row in
                if let kind = shown.kind, LibraryViewKind.of(row) != kind { return false }
                if let destination = shown.destination, row.destinationID != destination { return false }
                if let since = shown.since, row.createdAt < since { return false }
                if let tagged = shown.tagged, !tagged.contains(row.id) { return false }
                if shown.starred, !row.isStarred { return false }
                if let broken = shown.broken, !broken.contains(row.id) { return false }
                return true
            }
            .sorted(using: shown.sortOrder)
        }
    }

    var body: some View {
        let rows = rows
        VStack(spacing: 0) {
            filterBar(count: rows.count)
            Divider()
            Table(rows, selection: context.selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.filename) { row in
                    HStack(spacing: 8) {
                        LibraryFillThumbnail(record: row.record, side: 22)
                            .frame(width: 22, height: 22)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                        Text(row.filename).lineLimit(1).truncationMode(.middle)
                        if row.isStarred {
                            Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                        }
                    }
                    .contextMenu { context.menu(row.record) }
                    .draggable(context.dragPayload(for: row))
                    // A cell can be laid out in a host without the window's
                    // environment while rows go away after a delete; its
                    // views and menu read AppState, so it's handed on here.
                    .environment(appState)
                }
                .width(min: 200, ideal: 340)
                TableColumn("Destination", value: \.destinationName) { row in
                    Text(row.destinationName).foregroundStyle(.secondary)
                }
                .width(min: 80, ideal: 110)
                TableColumn("Size", value: \.byteSize) { row in
                    Text(LibraryBytes.string(row.byteSize))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 60, ideal: 80)
                TableColumn("Uploaded", value: \.createdAt) { row in
                    Text(LibraryDates.short(row.createdAt))
                }
                .width(min: 100, ideal: 130)
                TableColumn("Link") { row in
                    linkCell(row.record)
                }
                .width(min: 90, ideal: 120)
                TableColumn("Tags") { row in
                    TagDots(tags: appState.repository.library.snapshot.tags(of: row.id))
                }
                .width(min: 40, ideal: 60)
                // Aktar Edge's counts (docs/aktar-edge.md, E1); empty
                // for destinations without it.
                TableColumn("Views") { row in
                    EdgeViewsCell(record: row.record)
                        .environment(appState)
                }
                .width(min: 44, ideal: 60)
            }
            .tableStyle(.inset)
            .overlay {
                if rows.isEmpty {
                    LibraryAltEmptyView(title: "No uploads match", message: "Change or clear the filters above.", actionTitle: "Clear Filters") { clearFilters() }
                }
            }
            .overlay(alignment: .bottom) {
                if !context.selection.wrappedValue.isEmpty {
                    LibrarySelectionBar(context: context)
                }
            }
        }
    }

    private func linkCell(_ record: UploadRecord) -> some View {
        let health = appState.linkHealth.entry(for: record.id)
        // A limited upload whose own link is known to be used up says so,
        // like the details, and offers nothing to copy (docs/aktar-edge.md, E2).
        let usedUp = EdgeOwnLimitState.shared.isUsedUp(record)
        return HStack(spacing: 6) {
            if usedUp {
                Circle().fill(Color.secondary).frame(width: 6, height: 6)
                Text("Used up").foregroundStyle(.secondary)
            } else if let health, health.isBroken {
                Label(LinkHealth.label(health.state, reason: health.reason), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .lineLimit(1)
            } else {
                Circle().fill(AktarColor.successIcon).frame(width: 6, height: 6)
                Text("Public")
            }
            Spacer(minLength: 4)
            if !usedUp {
                Button {
                    context.copy(record)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy Link")
            }
        }
    }

    private func clearFilters() {
        kind = nil; destination = nil; dateRange = .any; tag = nil; status = .all
    }

    private func filterBar(count: Int) -> some View {
        let snapshot = appState.repository.library.snapshot
        let destinations = Dictionary(context.rows.map { ($0.destinationID, $0.destinationName) }, uniquingKeysWith: { first, _ in first })
            .sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        return HStack(spacing: 8) {
            chip(kind == nil ? String(localized: "Type: All") : String(localized: "Type: \(kind!.titleString)"), active: kind != nil) {
                Button("All") { kind = nil }
                Divider()
                ForEach(LibraryViewKind.allCases) { option in Button(option.title) { kind = option } }
            }
            chip(destination.flatMap { id in destinations.first { $0.key == id }?.value }.map { String(localized: "Destination: \($0)") } ?? String(localized: "Destination: All"), active: destination != nil) {
                Button("All Destinations") { destination = nil }
                Divider()
                ForEach(destinations, id: \.key) { entry in Button(entry.value) { destination = entry.key } }
            }
            chip(dateTitle, active: dateRange != .any) {
                Button("Any Date") { dateRange = .any }
                Button("Today") { dateRange = .today }
                Button("Last 7 days") { dateRange = .week }
                Button("Last 30 days") { dateRange = .month }
            }
            chip(tag.flatMap { snapshot.tag($0)?.name } ?? String(localized: "Tag"), active: tag != nil) {
                Button("Any Tag") { tag = nil }
                Divider()
                ForEach(snapshot.tags, id: \.id) { item in Button(item.name) { tag = item.id } }
            }
            chip(statusTitle, active: status != .all) {
                Button("All") { status = .all }
                Button("Starred") { status = .starred }
                Button("Broken Links") { status = .broken }
            }
            Spacer()
            Text("\(count) of \(context.rows.count)")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var dateTitle: String {
        switch dateRange {
        case .any: String(localized: "Date: Any")
        case .today: String(localized: "Date: Today")
        case .week: String(localized: "Date: Last 7 days")
        case .month: String(localized: "Date: Last 30 days")
        }
    }

    private var statusTitle: String {
        switch status {
        case .all: String(localized: "Status")
        case .starred: String(localized: "Starred")
        case .broken: String(localized: "Broken Links")
        }
    }

    private func chip<Content: View>(_ title: String, active: Bool, @ViewBuilder content: () -> Content) -> some View {
        Menu {
            content()
        } label: {
            Text(verbatim: title)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(active ? .accentColor : nil)
        .fixedSize()
    }
}

// MARK: - Wall

struct LibraryWallLayout: View {
    let context: LibraryAltContext
    @State private var tab: Tab = .all
    @State private var filtered = LibraryMemo<Shown, [LibraryRow]>()
    @State private var placed = LibraryMemo<Placed, [[Tile]]>()
    /// Goes up once the shapes of the pictures further down are known.
    @State private var shapesRead = 0

    enum Tab: CaseIterable { case all, images, videos, docs, starred }

    private struct Shown: Equatable {
        let list: Int
        let tab: Tab
    }

    private struct Placed: Equatable {
        let shown: Shown
        let columns: Int
        let thumbnails: Int
        let shapesRead: Int
    }

    private struct Tile: Identifiable {
        let row: LibraryRow
        let aspect: CGFloat
        var id: UUID { row.id }
    }

    /// The first screens' shapes are read right away; the rest a moment
    /// later, which moves nothing above them (`columns`).
    private static let readAtOnce = 120

    private var shown: Shown { Shown(list: context.list.version, tab: tab) }

    private var rows: [LibraryRow] {
        filtered.value(for: shown) {
            context.rows.filter { row in
                switch tab {
                case .all: true
                case .images: LibraryViewKind.of(row) == .image
                case .videos: LibraryViewKind.of(row) == .video
                case .docs: LibraryViewKind.of(row) == .document
                case .starred: row.isStarred
                }
            }
        }
    }

    var body: some View {
        let rows = rows
        let selection = context.selection.wrappedValue
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) {
                Text("All").tag(Tab.all)
                Text("Images").tag(Tab.images)
                Text("Videos").tag(Tab.videos)
                Text("Docs").tag(Tab.docs)
                Text("Starred").tag(Tab.starred)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, 10)
            GeometryReader { proxy in
                let count = max(2, min(6, Int(proxy.size.width / 230)))
                ScrollView {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(columns(count).enumerated()), id: \.offset) { _, column in
                            LazyVStack(spacing: 14) {
                                ForEach(column) { tile in
                                    LibraryWallTile(context: context, row: tile.row, aspect: tile.aspect, selected: selection.contains(tile.id))
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                LibraryAltEmptyView(title: "Nothing here", message: "No uploads of this kind in the list.")
            }
        }
        .task(id: [context.list.version, ThumbnailStore.shared.revision]) {
            if await ThumbnailStore.shared.readAspects(of: context.rows.map(\.id)) { shapesRead += 1 }
        }
    }

    /// Fills the shortest column first, keeping each picture's shape.
    private func columns(_ count: Int) -> [[Tile]] {
        let store = ThumbnailStore.shared
        return placed.value(for: Placed(shown: shown, columns: count, thumbnails: store.revision, shapesRead: shapesRead)) {
            var result = Array(repeating: [Tile](), count: count)
            var heights = Array(repeating: CGFloat(0), count: count)
            for (position, row) in rows.enumerated() {
                let index = heights.indices.min { heights[$0] < heights[$1] } ?? 0
                let aspect = store.aspect(for: row.id, readingFile: position < Self.readAtOnce).map { max(0.45, min($0, 2.2)) }
                    ?? (LibraryViewKind.of(row) == .video ? 16 / 10 : 1.4)
                result[index].append(Tile(row: row, aspect: aspect))
                heights[index] += 1 / aspect + 0.08
            }
            return result
        }
    }
}

/// A picture on the wall. A view of its own, so pointing at one updates it
/// and not the whole wall.
private struct LibraryWallTile: View {
    let context: LibraryAltContext
    let row: LibraryRow
    let aspect: CGFloat
    let selected: Bool
    @State private var isHovered = false

    var body: some View {
        let record = row.record
        // The cell keeps the clamped shape at the column's width and the
        // thumbnail fills it: a picture wider than the clamp filling on its
        // own would push the cell past its column.
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay { LibraryFillThumbnail(record: record) }
            .clipped()
            .overlay(alignment: .bottom) {
                Text(record.localFilename)
                    .font(.callout)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .topTrailing) {
                if isHovered || selected {
                    Button {
                        context.copy(record)
                    } label: {
                        Label("Copy link", systemImage: "doc.on.doc")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 3 : 1)
            }
            .onHover { isHovered = $0 }
            .onTapGesture(count: 2) { context.zoom(record) }
            .onTapGesture { context.click(row) }
            .contextMenu { context.menu(record) }
            .draggable(context.dragPayload(for: row))
    }
}

// MARK: - Timeline

struct LibraryTimelineLayout: View {
    let context: LibraryAltContext
    @Environment(AppState.self) private var appState
    @State private var days = LibraryDays()

    var body: some View {
        let sections = days.sections(of: context.list)
        let selection = context.selection.wrappedValue
        ScrollView {
            // Lazy: a history of thousands of uploads has as many rows.
            LazyVStack(alignment: .leading, spacing: 18) {
                LibraryTimelineActivity(list: context.list, days: sections, today: Calendar.current.startOfDay(for: .now))
                    .equatable()
                let failed = appState.uploadManager.failedJobs
                if !failed.isEmpty {
                    sectionTitle(String(localized: "Needs attention"))
                    ForEach(failed) { job in failedRow(job) }
                }
                ForEach(sections) { section in
                    sectionTitle(sectionHeading(section.date))
                    ForEach(section.records) { row in self.row(row, selected: selection.contains(row.id)) }
                }
            }
            .padding(20)
        }
    }

    private func sectionHeading(_ day: Date) -> String {
        let calendar = Calendar.current
        let full = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        if calendar.isDateInToday(day) { return String(localized: "Today \u{00B7} \(full)") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday \u{00B7} \(full)") }
        return full
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(verbatim: text.uppercased(with: .current))
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 76)
            .padding(.top, 4)
    }

    private func row(_ row: LibraryRow, selected: Bool) -> some View {
        let record = row.record
        return HStack(alignment: .center, spacing: 12) {
            Text(row.createdAt.formatted(date: .omitted, time: .shortened))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
            Circle().fill(AktarColor.signal).frame(width: 8, height: 8)
            HStack(spacing: 12) {
                LibraryFillThumbnail(record: record, side: 72)
                    .frame(width: 72, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.localFilename).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: record.shareURLString.replacingOccurrences(of: "https://", with: ""))
                        .font(AktarFont.mono)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") { context.copy(record) }
            }
            .padding(10)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { context.zoom(record) }
            .onTapGesture { context.click(row) }
            .contextMenu { context.menu(record) }
            .draggable(context.dragPayload(for: row))
        }
    }

    private func failedRow(_ job: UploadJob) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "").frame(width: 48)
            Circle().fill(Color.red).frame(width: 8, height: 8)
            HStack(spacing: 12) {
                KindTile(filename: job.displayName)
                    .frame(width: 72, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.displayName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text("Upload failed \u{00B7} \(job.failureMessage ?? "")")
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
                Spacer()
                Button("Retry", systemImage: "arrow.clockwise") { appState.uploadManager.retry(job) }
            }
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.red.opacity(0.3)))
        }
    }
}

/// The last 26 weeks, a square per day, and this week in numbers.
private struct LibraryTimelineActivity: View, Equatable {
    let list: LibraryList
    let days: [LibraryDaySection<LibraryRow>]
    let today: Date

    nonisolated static func == (a: LibraryTimelineActivity, b: LibraryTimelineActivity) -> Bool {
        a.list.version == b.list.version && a.today == b.today
    }

    var body: some View {
        let calendar = Calendar.current
        let counts = Dictionary(days.map { ($0.date, $0.records.count) }, uniquingKeysWith: +)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let first = calendar.date(byAdding: .weekOfYear, value: -25, to: weekStart) ?? weekStart
        let maxCount = max(1, counts.values.max() ?? 1)
        let thisWeek = list.rows.filter { $0.createdAt >= weekStart }
        let destinations = Set(thisWeek.map(\.destinationID)).count
        HStack(alignment: .center, spacing: 28) {
            HStack(spacing: 3) {
                ForEach(0..<26, id: \.self) { week in
                    VStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { weekday in
                            let day = calendar.date(byAdding: .day, value: week * 7 + weekday, to: first) ?? first
                            let count = counts[day] ?? 0
                            RoundedRectangle(cornerRadius: 2)
                                .fill(day > today ? Color.clear : count == 0 ? Color.secondary.opacity(0.15) : AktarColor.signal.opacity(0.35 + 0.65 * Double(count) / Double(maxCount)))
                                .frame(width: 11, height: 11)
                                .help(day > today ? "" : "\(day.formatted(date: .abbreviated, time: .omitted)): \(count)")
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "\(thisWeek.count)").font(.system(size: 28, weight: .bold))
                Text("uploads this week")
                Text(verbatim: "\(LibraryBytes.string(thisWeek.reduce(0) { $0 + $1.byteSize })) \u{00B7} \(String(localized: "\(destinations) destinations"))")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.08)))
    }
}

// MARK: - Calendar

struct LibraryCalendarLayout: View {
    let context: LibraryAltContext
    @State private var month = Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now
    @State private var day = Calendar.current.startOfDay(for: .now)

    @State private var days = LibraryDays()

    private var calendar: Calendar { Calendar.current }

    private var byDay: [Date: [LibraryRow]] {
        Dictionary(days.sections(of: context.list).map { ($0.date, $0.records) }, uniquingKeysWith: +)
    }

    var body: some View {
        let byDay = byDay
        LibrarySidePanel(width: 300, mainMinimum: 460) {
            VStack(alignment: .leading, spacing: 10) {
                header(byDay)
                weekdayRow
                Divider()
                monthGrid(byDay)
            }
            .padding(20)
        } panel: {
            dayPanel(byDay[day] ?? [])
                .background(Color(nsColor: .underPageBackgroundColor).opacity(0.4))
        }
    }

    private func header(_ byDay: [Date: [LibraryRow]]) -> some View {
        let count = byDay.reduce(0) { $0 + (calendar.isDate($1.key, equalTo: month, toGranularity: .month) ? $1.value.count : 0) }
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(month.formatted(.dateTime.month(.wide).year())).font(.title2.weight(.semibold))
                Text("\(count) uploads this month").foregroundStyle(.secondary)
            }
            Spacer()
            ControlGroup {
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                    .help("Previous Month")
                Button("Today") {
                    month = calendar.dateInterval(of: .month, for: .now)?.start ?? .now
                    day = calendar.startOfDay(for: .now)
                }
                Button { shift(1) } label: { Image(systemName: "chevron.right") }
                    .help("Next Month")
            }
            .fixedSize()
        }
    }

    private func shift(_ months: Int) {
        month = calendar.date(byAdding: .month, value: months, to: month) ?? month
    }

    private var weekdayRow: some View {
        let symbols = calendar.shortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        let ordered = Array(symbols[first...] + symbols[..<first])
        return HStack(spacing: 0) {
            ForEach(ordered, id: \.self) { symbol in
                Text(verbatim: symbol).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 6)
            }
        }
    }

    private func monthGrid(_ byDay: [Date: [LibraryRow]]) -> some View {
        let start = month
        let offset = (calendar.component(.weekday, from: start) - calendar.firstWeekday + 7) % 7
        let gridStart = calendar.date(byAdding: .day, value: -offset, to: start) ?? start
        let days = (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: gridStart) }
        return Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(0..<6, id: \.self) { week in
                GridRow {
                    ForEach(0..<7, id: \.self) { index in
                        dayCell(days[week * 7 + index], uploads: byDay[days[week * 7 + index]] ?? [])
                    }
                }
                Divider()
            }
        }
    }

    private func dayCell(_ date: Date, uploads: [LibraryRow]) -> some View {
        let inMonth = calendar.isDate(date, equalTo: month, toGranularity: .month)
        let isToday = calendar.isDateInToday(date)
        let selected = date == day
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: "\(calendar.component(.day, from: date))")
                .font(.callout.weight(isToday ? .bold : .regular))
                .foregroundStyle(isToday ? Color.white : inMonth ? Color.primary : Color.secondary.opacity(0.6))
                .frame(minWidth: 24, minHeight: 24)
                .background(isToday ? Circle().fill(AktarColor.signal) : nil)
            Spacer(minLength: 0)
            if !uploads.isEmpty {
                HStack(spacing: 4) {
                    HStack(spacing: -10) {
                        ForEach(uploads.prefix(3)) { row in
                            LibraryFillThumbnail(record: row.record, side: 26)
                                .frame(width: 26, height: 26)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        }
                    }
                    if uploads.count > 3 {
                        Text(verbatim: "+\(uploads.count - 3)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 74, maxHeight: .infinity, alignment: .topLeading)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { day = date }
    }

    private func dayPanel(_ uploads: [LibraryRow]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(day.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.title3.weight(.semibold))
                Text(verbatim: "\(String(localized: "\(uploads.count) uploads")) \u{00B7} \(LibraryBytes.string(uploads.reduce(0) { $0 + $1.byteSize }))")
                    .foregroundStyle(.secondary)
            }
            Divider()
            if uploads.isEmpty {
                Text("Nothing uploaded on this day.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(uploads) { row in
                            let record = row.record
                            HStack(spacing: 10) {
                                LibraryFillThumbnail(record: record, side: 36)
                                    .frame(width: 36, height: 36)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.localFilename).lineLimit(1).truncationMode(.middle)
                                    Text(verbatim: "\(record.destinationName) \u{00B7} \(record.createdAt.formatted(date: .omitted, time: .shortened))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { context.zoom(record) }
                            .contextMenu { context.menu(record) }
                            .draggable(row.id.uuidString)
                            Divider()
                        }
                    }
                }
                // Side by side where both titles fit, else one under the other.
                ViewThatFits(in: .horizontal) {
                    HStack { dayActions(uploads) }
                    VStack(alignment: .leading) { dayActions(uploads) }
                }
            }
        }
        .padding(20)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func dayActions(_ uploads: [LibraryRow]) -> some View {
        Button {
            context.copyLinks(uploads.map(\.record))
        } label: {
            Label(uploads.count == 1 ? String(localized: "Copy Link") : String(localized: "Copy \(uploads.count) Links"), systemImage: "doc.on.doc")
                .lineLimit(1)
                .fixedSize()
        }
        .buttonStyle(.borderedProminent)
        Button { context.actions.requestGallery(uploads.map(\.id)) } label: {
            Label("Make Gallery", systemImage: "square.grid.2x2").lineLimit(1).fixedSize()
        }
    }
}

// MARK: - Viewer

struct LibraryViewerLayout: View {
    let context: LibraryAltContext
    let inspector: AnyView
    @FocusState private var focused: Bool

    private var index: Int? {
        let selection = context.selection.wrappedValue
        return selection.isEmpty ? nil : context.rows.firstIndex { selection.contains($0.id) }
    }

    var body: some View {
        let shown = index.map { context.rows[$0].record }
        LibrarySidePanel {
            VStack(spacing: 0) {
                ZStack {
                    Color.black.opacity(0.85)
                    if let shown {
                        LibraryViewerPreview(record: shown)
                            .padding(60)
                            .onTapGesture(count: 2) { context.zoom(shown) }
                    }
                    HStack {
                        arrow("chevron.left", by: -1, isOff: shown == nil)
                        Spacer()
                        arrow("chevron.right", by: 1, isOff: shown == nil)
                    }
                    .padding(.horizontal, 20)
                }
                Divider()
                filmstrip
            }
        } panel: {
            VStack(spacing: 0) {
                inspector
                Divider()
                Text("\u{2190} \u{2192} to move \u{00B7} Space for full screen")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            if index == nil, let first = context.rows.first { context.selection.wrappedValue = [first.id] }
        }
        .onKeyPress(.leftArrow) { move(-1); return .handled }
        .onKeyPress(.rightArrow) { move(1); return .handled }
        .onKeyPress(.space) {
            if let index { context.zoom(context.rows[index].record) }
            return .handled
        }
    }

    private func arrow(_ symbol: String, by step: Int, isOff: Bool) -> some View {
        Button {
            move(step)
        } label: {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .disabled(isOff)
        .help(step < 0 ? "Previous" : "Next")
    }

    private func move(_ step: Int) {
        guard !context.rows.isEmpty else { return }
        let current = index ?? 0
        let next = max(0, min(context.rows.count - 1, current + step))
        context.selection.wrappedValue = [context.rows[next].id]
    }

    private var filmstrip: some View {
        let selection = context.selection.wrappedValue
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(context.rows) { row in
                        let selected = selection.contains(row.id)
                        LibraryFillThumbnail(record: row.record, side: 84)
                            .frame(width: 84, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 3))
                            .opacity(selected ? 1 : 0.7)
                            .id(row.id)
                            .onTapGesture { context.selection.wrappedValue = [row.id] }
                            .contextMenu { context.menu(row.record) }
                    }
                }
                .padding(10)
            }
            .frame(height: 78)
            .background(Color.black.opacity(0.9))
            .onChange(of: selection) { _, ids in
                if let id = ids.first { withAnimation(Motion.animation()) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }
}

/// The big picture: the image itself where it can load, the thumbnail
/// otherwise.
private struct LibraryViewerPreview: View {
    let record: UploadRecord

    @Environment(AppState.self) private var appState
    /// With Aktar Edge, the presigned link to the bucket (`EdgeOwnReads`).
    @State private var ownRead: (id: UUID, url: URL?)?

    private var readsBucket: Bool {
        EdgeOwnReads.readsBucket(appState.destinationStore.destination(for: record))
    }

    var body: some View {
        if LibraryViewKind.of(record) == .image, !record.isEncrypted, readsBucket || record.loadableURL != nil {
            let resolved = ownRead?.id == record.id
            RemoteImage(url: readsBucket ? (resolved ? ownRead?.url : nil) : record.loadableURL, pending: readsBucket && !resolved,
                        key: record.previewKey, pixels: PreviewImages.windowPixels) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fit)
                default:
                    LibraryFillThumbnail(record: record, contentMode: .fit)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .id(record.id)
            .task(id: record.id) {
                guard readsBucket else { return }
                ownRead = (record.id, await appState.uploadManager.ownReadURL(for: record))
            }
        } else {
            LibraryFillThumbnail(record: record, contentMode: .fit)
                .aspectRatio(LibraryFillThumbnail.aspect(record) ?? 4 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

// MARK: - Photos

struct LibraryPhotosLayout: View {
    let context: LibraryAltContext
    @State private var scale: Scale = .all
    @State private var tileSize: Double = 150
    @State private var scrollTarget: String?
    @State private var grouped = LibraryMemo<Grouping, [Group]>()

    enum Scale: CaseIterable { case years, months, all }

    private struct Grouping: Equatable {
        let list: Int
        let component: Calendar.Component
    }

    private struct Group: Identifiable {
        let id: String
        let title: String
        let records: [LibraryRow]
    }

    private func groups(by component: Calendar.Component) -> [Group] {
        grouped.value(for: Grouping(list: context.list.version, component: component)) { makeGroups(by: component) }
    }

    private func makeGroups(by component: Calendar.Component) -> [Group] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [LibraryRow]] = [:]
        // Newest first as a rule, so most are of the last one's month.
        var last: DateInterval?
        for row in context.rows {
            let date = row.createdAt
            if let known = last, date < known.start || date >= known.end { last = nil }
            last = last ?? calendar.dateInterval(of: component, for: date)
            let start = last?.start ?? date
            if buckets[start] == nil { order.append(start) }
            buckets[start, default: []].append(row)
        }
        return order.map { start in
            let title = component == .year ? start.formatted(.dateTime.year()) : start.formatted(.dateTime.month(.wide).year())
            return Group(id: "\(component == .year ? "y" : "m")-\(start.ISO8601Format())", title: title, records: buckets[start] ?? [])
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Picker("Show", selection: $scale) {
                    Text("Years").tag(Scale.years)
                    Text("Months").tag(Scale.months)
                    Text("All").tag(Scale.all)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if scale == .all {
                    Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
                    Slider(value: $tileSize, in: 70...260)
                        .frame(width: 120)
                    Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    switch scale {
                    case .years: summary(groups(by: .year))
                    case .months: summary(groups(by: .month))
                    case .all: allGrid(groups(by: .month))
                    }
                }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .overlay(alignment: .bottom) {
            if !context.selection.wrappedValue.isEmpty, scale == .all {
                LibrarySelectionBar(context: context, showsGallery: true, showsTagAndCollection: false)
            }
        }
    }

    private func allGrid(_ groups: [Group]) -> some View {
        let selection = context.selection.wrappedValue
        let columns = [GridItem(.adaptive(minimum: tileSize, maximum: tileSize * 1.6), spacing: 3)]
        return LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(groups) { group in
                Text(verbatim: group.title)
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .id(group.id)
                LazyVGrid(columns: columns, spacing: 3) {
                    ForEach(group.records) { row in square(row, selected: selection.contains(row.id)) }
                }
            }
        }
        .padding(.bottom, 70)
    }

    private func square(_ row: LibraryRow, selected: Bool) -> some View {
        let record = row.record
        return Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { LibraryFillThumbnail(record: record, side: tileSize) }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, AktarColor.signal)
                        .padding(6)
                }
            }
            .overlay { if selected { Color.white.opacity(0.12) } }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { context.zoom(record) }
            .onTapGesture { context.click(row) }
            .contextMenu { context.menu(record) }
            .draggable(context.dragPayload(for: row))
    }

    /// Years and Months: a cover per group; a click opens it in All.
    private func summary(_ groups: [Group]) -> some View {
        let columns = [GridItem(.adaptive(minimum: 220, maximum: 360), spacing: 14)]
        return LazyVGrid(columns: columns, spacing: 14) {
            ForEach(groups) { group in
                Button {
                    let month = groups.first { $0.id == group.id }?.records.first.map {
                        Calendar.current.dateInterval(of: .month, for: $0.createdAt)?.start.ISO8601Format() ?? ""
                    } ?? ""
                    scale = .all
                    scrollTarget = nil
                    DispatchQueue.main.async { scrollTarget = "m-\(month)" }
                } label: {
                    Color.clear
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .overlay {
                            if let cover = group.records.first(where: { LibraryViewKind.of($0) == .image }) ?? group.records.first {
                                LibraryFillThumbnail(record: cover.record)
                            }
                        }
                        .clipped()
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: group.title).font(.title3.weight(.bold))
                                Text("\(group.records.count) uploads").font(.callout)
                            }
                            .foregroundStyle(.white)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
    }
}
