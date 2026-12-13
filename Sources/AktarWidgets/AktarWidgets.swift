import AppIntents
import AppKit
import SwiftUI
import WidgetKit

/// Aktar's widgets (docs/checks-and-extras.md, part 6): Recent uploads,
/// Quick upload and Storage. They read the snapshot the app writes to the
/// App Group (`WidgetSnapshot`) and never use the network.
@main
struct AktarWidgetBundle: WidgetBundle {
    var body: some Widget {
        RecentUploadsWidget()
        QuickUploadWidget()
        StorageWidget()
    }
}

// MARK: - Timeline

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

/// The app reloads the timelines when it writes a new snapshot; this one
/// entry is all a widget needs.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: .now, snapshot: WidgetSnapshot.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let entry = SnapshotEntry(date: .now, snapshot: WidgetSnapshot.read())
        // Relative dates ("5 min ago") are drawn by the system; an hourly
        // refresh is a fallback for a reload the app missed.
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(3600))))
    }
}

// MARK: - Copy Link

/// Tapping a recent upload's row copies its link, in the widget, without
/// opening Aktar.
struct CopyUploadLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Link"
    static let isDiscoverable = false

    @Parameter(title: "Upload")
    var uploadID: String

    init() {}

    init(uploadID: String) {
        self.uploadID = uploadID
    }

    func perform() async throws -> some IntentResult {
        if let upload = WidgetSnapshot.read()?.recent.first(where: { $0.id == uploadID }) {
            await MainActor.run {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(upload.link, forType: .string)
            }
        }
        return .result()
    }
}

// MARK: - Recent uploads

struct RecentUploadsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RecentUploads", provider: SnapshotProvider()) { entry in
            RecentUploadsView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Recent Uploads")
        .description("Your latest uploads. Click one to copy its link.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - Look

/// The app's design tokens, for the widget target (it can't see the app's
/// AktarTheme): the brand blue, the type sizes and radii.
private enum WidgetLook {
    static let blue = Color(red: 0x12 / 255, green: 0x5E / 255, blue: 0xFE / 255)
    static let title = Font.system(size: 12, weight: .semibold)
    static let name = Font.system(size: 12, weight: .medium)
    static let meta = Font.system(size: 11)
    static let thumbnailRadius: CGFloat = 6
    static let controlRadius: CGFloat = 7
    /// The soft fill behind a row's icon or a secondary button.
    static let soft = Color.primary.opacity(0.07)
}

/// The mark, a title and an optional note on the right, as the panel's
/// top row. Every widget starts with it, `spacing` above its content.
private struct WidgetHeader: View {
    static let spacing: CGFloat = 8

    let title: Text
    var note: String?

    var body: some View {
        HStack(spacing: 6) {
            Image("AktarMark")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 14, height: 11)
                .widgetAccentable()
                .accessibilityHidden(true)
            title.font(WidgetLook.title).lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if let note {
                Text(verbatim: note)
                    .font(WidgetLook.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

extension View {
    /// Pins a widget's content to the top of its content margins. Without
    /// `minHeight: 0` the frame grows to fit content taller than the widget
    /// and the system centers it, pushing the header past the top edge;
    /// with it, anything that doesn't fit is cut at the bottom.
    fileprivate func widgetContent() -> some View {
        frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
    }
}

private struct Thumbnail: View {
    let upload: WidgetSnapshot.Upload
    let size: CGFloat

    var body: some View {
        Group {
            if let name = upload.thumbnail, let url = WidgetSnapshot.thumbnailURL(name), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "doc").font(.system(size: size * 0.4)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(WidgetLook.soft)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: WidgetLook.thumbnailRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: WidgetLook.thumbnailRadius, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

private struct EmptyNote: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(.secondary)
            Text(text).font(WidgetLook.meta).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RecentUploadsView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    /// As many as fit under the header: the large widget's rows are 41
    /// points, and seven of them fill its content area.
    private var limit: Int {
        switch family {
        case .systemSmall: 1
        case .systemMedium: 4
        default: min(7, WidgetSnapshot.maxRecent)
        }
    }

    private func showLink(_ upload: WidgetSnapshot.Upload) -> URL {
        WidgetSnapshot.showLink(id: upload.id) ?? URL(string: "aktar://library")!
    }

    var body: some View {
        let uploads = Array((entry.snapshot?.recent ?? []).prefix(limit))
        VStack(alignment: .leading, spacing: WidgetHeader.spacing) {
            WidgetHeader(title: family == .systemSmall ? Text(verbatim: "Aktar") : Text("Recent Uploads"),
                         note: family == .systemSmall ? nil : uploads.first?.destination)
            if uploads.isEmpty {
                EmptyNote(symbol: "arrow.up.circle", text: "No uploads yet")
            } else if family == .systemSmall, let upload = uploads.first {
                small(upload)
            } else if family == .systemMedium {
                medium(uploads)
            } else {
                large(uploads)
            }
        }
        .widgetContent()
    }

    private func small(_ upload: WidgetSnapshot.Upload) -> some View {
        // The thumbnail beside the name keeps the Copy Link button inside
        // the smallest content area (about 126 points high).
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Link(destination: showLink(upload)) {
                    Thumbnail(upload: upload, size: 40)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: upload.name).font(WidgetLook.name).lineLimit(2).truncationMode(.middle)
                    Text(upload.date, style: .relative).font(WidgetLook.meta).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button(intent: CopyUploadLinkIntent(uploadID: upload.id)) {
                Label("Copy Link", systemImage: "link")
                    .font(WidgetLook.meta.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(WidgetLook.blue, in: RoundedRectangle(cornerRadius: WidgetLook.controlRadius, style: .continuous))
                    .widgetAccentable()
            }
            .buttonStyle(.plain)
        }
    }

    /// A row of thumbnails; clicking one copies its link.
    private func medium(_ uploads: [WidgetSnapshot.Upload]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(uploads) { upload in
                    Button(intent: CopyUploadLinkIntent(uploadID: upload.id)) {
                        VStack(alignment: .leading, spacing: 3) {
                            Thumbnail(upload: upload, size: 58)
                            Text(verbatim: upload.name)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(width: 58, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
            Spacer(minLength: 0)
            Text("Click one to copy its link.")
                .font(WidgetLook.meta)
                .foregroundStyle(.secondary)
        }
    }

    private func large(_ uploads: [WidgetSnapshot.Upload]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(uploads.enumerated()), id: \.element.id) { index, upload in
                if index > 0 { Divider().padding(.leading, 40) }
                HStack(spacing: 8) {
                    Link(destination: showLink(upload)) {
                        Thumbnail(upload: upload, size: 32)
                    }
                    Button(intent: CopyUploadLinkIntent(uploadID: upload.id)) {
                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: upload.name).font(WidgetLook.name).lineLimit(1).truncationMode(.middle)
                                HStack(spacing: 3) {
                                    Text(upload.date, style: .relative)
                                    Text(verbatim: "\u{00B7} " + upload.destination)
                                }
                                .font(WidgetLook.meta)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "link")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(WidgetLook.blue)
                                .widgetAccentable()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 4)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Quick upload

struct QuickUploadWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickUpload", provider: SnapshotProvider()) { entry in
            QuickUploadView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Quick Upload")
        .description("Upload the clipboard, capture the screen or record it.")
        .supportedFamilies([.systemSmall])
    }
}

struct QuickUploadView: View {
    let entry: SnapshotEntry

    /// The first action is the primary one, filled like the panel's
    /// Upload button; the others sit on the soft fill.
    private func button(_ action: WidgetSnapshot.Action, _ title: LocalizedStringKey, _ symbol: String, primary: Bool = false) -> some View {
        Link(destination: entry.snapshot.flatMap { WidgetSnapshot.link(action, token: $0.token) } ?? URL(string: "aktar://library")!) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 16)
                Text(title).font(WidgetLook.meta.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .foregroundStyle(primary ? Color.white : Color.primary)
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
            .background(primary ? WidgetLook.blue : WidgetLook.soft,
                        in: RoundedRectangle(cornerRadius: WidgetLook.controlRadius, style: .continuous))
            .widgetAccentable(primary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader(title: Text(verbatim: "Aktar"))
                .padding(.bottom, WidgetHeader.spacing - 6)
            Spacer(minLength: 0)
            button(.paste, "Paste and Upload", "doc.on.clipboard", primary: true)
            button(.capture, "Capture", "camera.viewfinder")
            button(.record, "Record Screen", "record.circle")
        }
        .widgetContent()
    }
}

// MARK: - Storage

struct StorageWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Storage", provider: SnapshotProvider()) { entry in
            StorageView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Storage")
        .description("Files and bytes uploaded this month per destination, with the estimated cost.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct StorageView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let all = entry.snapshot?.storage ?? []
        // Small: two destinations under the title. Medium: four in two
        // columns, with the month's total in the header (the small one has
        // no room for it next to the title).
        let rows = Array(all.prefix(family == .systemSmall ? 2 : 4))
        // Bars are relative to the busiest destination.
        let largest = max(rows.map(\.bytes).max() ?? 0, 1)
        VStack(alignment: .leading, spacing: WidgetHeader.spacing) {
            WidgetHeader(title: Text("This Month"),
                         note: all.isEmpty || family == .systemSmall ? nil : WidgetSnapshot.size(all.reduce(0) { $0 + $1.bytes }))
            if rows.isEmpty {
                EmptyNote(symbol: "externaldrive", text: "No uploads this month")
            } else if family == .systemSmall {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(rows) { StorageRow(row: $0, largest: largest) }
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    ForEach(Array(stride(from: 0, to: rows.count, by: 2)), id: \.self) { index in
                        GridRow {
                            StorageRow(row: rows[index], largest: largest)
                            if index + 1 < rows.count {
                                StorageRow(row: rows[index + 1], largest: largest)
                            } else {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                }
            }
        }
        .widgetContent()
    }
}

/// A destination's month: name and bytes, a bar, files and cost.
private struct StorageRow: View {
    let row: WidgetSnapshot.Storage
    let largest: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(verbatim: row.name).font(WidgetLook.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: WidgetSnapshot.size(row.bytes))
                    .font(WidgetLook.meta.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(WidgetLook.soft)
                    Capsule().fill(WidgetLook.blue)
                        .frame(width: max(4, proxy.size.width * CGFloat(Double(row.bytes) / Double(largest))))
                        .widgetAccentable()
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
            HStack(spacing: 3) {
                Text("\(row.files) files")
                if let cost = row.cost {
                    Text(verbatim: "\u{00B7} " + cost)
                }
            }
            .font(WidgetLook.meta)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
