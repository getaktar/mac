import SwiftUI

/// Views, Downloads and First viewed in an upload's details, for a
/// destination with Aktar Edge (docs/aktar-edge.md, E1). Nothing without it.
struct EdgeStatsSection: View {
    let record: UploadRecord

    @Environment(AppState.self) private var appState

    var body: some View {
        let destination = appState.destinationStore.destination(for: record)
        if let entry = EdgeStatsCache.shared.entry(for: record, destination: destination) {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "Aktar Edge").font(.subheadline.bold()).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    switch entry {
                    case .loading:
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Loading counts\u{2026}").font(.callout).foregroundStyle(.secondary)
                        }
                    case .counted(let stats):
                        DetailRow(label: "Views", value: stats.views.formatted())
                        DetailRow(label: "Downloads", value: stats.downloads.formatted())
                        DetailRow(label: "First viewed", value: stats.firstViewedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "Not yet"))
                        Text("Includes your own visits.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let edge = destination?.edge, !EdgeStatsCache.isCounted(record, edge: edge) {
                            Text("Only Edge links and share pages are counted. This file\u{2019}s own link goes straight to the bucket.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .task(id: record.id) {
                EdgeStatsCache.shared.request([record], store: appState.destinationStore)
            }
        }
    }
}

/// The Table's Views column: the number, a dash where it couldn't be
/// fetched, empty without Edge.
struct EdgeViewsCell: View {
    let record: UploadRecord

    /// Optional, like `LibraryFillThumbnail`'s: a Table cell may be laid
    /// out without the window's environment; then the cell stays empty.
    @Environment(AppState.self) private var appState: AppState?

    var body: some View {
        let destination = appState?.destinationStore.destination(for: record)
        Group {
            switch appState == nil ? nil : EdgeStatsCache.shared.entry(for: record, destination: destination) {
            case .counted(let stats)?:
                Text(stats.views.formatted())
            case .failed?:
                Text(verbatim: "-").foregroundStyle(.tertiary)
            case .loading?:
                Text(verbatim: "")
                    .task(id: record.id) { if let appState { EdgeStatsCache.shared.request([record], store: appState.destinationStore) } }
            case nil:
                Text(verbatim: "")
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}
