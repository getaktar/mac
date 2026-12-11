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

private struct Thumbnail: View {
    let upload: WidgetSnapshot.Upload
    let size: CGFloat

    var body: some View {
        Group {
            if let name = upload.thumbnail, let url = WidgetSnapshot.thumbnailURL(name), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "doc").font(.system(size: size * 0.45)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.secondary.opacity(0.12))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct RecentUploadsView: View {
    let entry: SnapshotEntry
    @Environment(\.widgetFamily) private var family

    private var limit: Int {
        switch family {
        case .systemSmall: 1
        case .systemMedium: 4
        default: WidgetSnapshot.maxRecent
        }
    }

    var body: some View {
        let uploads = Array((entry.snapshot?.recent ?? []).prefix(limit))
        if uploads.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "arrow.up.circle").font(.title)
                Text("No uploads yet").font(.caption).foregroundStyle(.secondary)
            }
        } else if family == .systemSmall, let upload = uploads.first {
            VStack(alignment: .leading, spacing: 6) {
                Link(destination: WidgetSnapshot.showLink(id: upload.id) ?? URL(string: "aktar://library")!) {
                    Thumbnail(upload: upload, size: 64)
                }
                Text(verbatim: upload.name).font(.caption.bold()).lineLimit(2)
                Text(upload.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(intent: CopyUploadLinkIntent(uploadID: upload.id)) {
                    Label("Copy Link", systemImage: "link").font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recent Uploads").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(uploads) { upload in
                    HStack(spacing: 8) {
                        Link(destination: WidgetSnapshot.showLink(id: upload.id) ?? URL(string: "aktar://library")!) {
                            Thumbnail(upload: upload, size: family == .systemLarge ? 32 : 24)
                        }
                        Button(intent: CopyUploadLinkIntent(uploadID: upload.id)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: upload.name).font(.caption).lineLimit(1)
                                    Text(upload.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "link").font(.caption2).foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Spacer(minLength: 0)
            }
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

    private func button(_ action: WidgetSnapshot.Action, _ title: LocalizedStringKey, _ symbol: String) -> some View {
        Link(destination: entry.snapshot.flatMap { WidgetSnapshot.link(action, token: $0.token) } ?? URL(string: "aktar://library")!) {
            HStack(spacing: 6) {
                Image(systemName: symbol).frame(width: 16)
                Text(title).font(.caption).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            button(.paste, "Paste and Upload", "doc.on.clipboard")
            button(.capture, "Capture", "camera.viewfinder")
            button(.record, "Record Screen", "record.circle")
        }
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
        let rows = Array((entry.snapshot?.storage ?? []).prefix(family == .systemSmall ? 2 : 4))
        VStack(alignment: .leading, spacing: 6) {
            Text("This Month").font(.caption.bold()).foregroundStyle(.secondary)
            if rows.isEmpty {
                Text("No uploads this month").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: row.name).font(.caption.bold()).lineLimit(1)
                    HStack(spacing: 4) {
                        Text("\(row.files) files").font(.caption2)
                        Text(verbatim: "\u{00B7} " + WidgetSnapshot.size(row.bytes)).font(.caption2)
                        if let cost = row.cost {
                            Text(verbatim: "\u{00B7} " + cost).font(.caption2)
                        }
                    }
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
