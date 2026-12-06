import SwiftUI

/// Settings > General > Search Text in Images (docs/library.md, part 5).
struct TextSearchSettingsSection: View {
    @Environment(AppState.self) private var appState
    @State private var olderCount: (count: Int, bytes: Int64)?
    @State private var isConfirmingOlder = false
    @State private var isConfirmingClear = false

    var body: some View {
        @Bindable var queue = appState.textIndex
        SettingsSection(title: "Search") {
            SettingsCard {
                SettingsToggleRow(
                    title: "Search Text in Images",
                    subtitle: "Reads the text in images you upload, on this device, so search finds them. The text never leaves this device.",
                    isOn: $queue.isEnabled
                )
                SettingsCardDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("\(queue.indexedCount) images indexed")
                        if queue.pendingCount > 0 {
                            Text("\u{00B7} \(queue.pendingCount) waiting").foregroundStyle(.secondary)
                        }
                        if queue.isRunning { ProgressView().controlSize(.small) }
                    }
                    if let reason = queue.pausedReason, reason != .off, queue.pendingCount > 0 {
                        Text(reason.label).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Index Older Uploads\u{2026}") {
                            let candidates = queue.olderCandidates()
                            olderCount = (candidates.count, candidates.reduce(0) { $0 + Int64($1.byteSize) })
                            isConfirmingOlder = true
                        }
                        .disabled(!queue.isEnabled)
                        Button("Rebuild Index") { queue.rebuild() }
                            .disabled(!queue.isEnabled)
                        Button("Clear Index") { isConfirmingClear = true }
                    }
                }
                .padding(12)
            }
        }
        .alert(olderTitle, isPresented: $isConfirmingOlder) {
            Button("Cancel", role: .cancel) {}
            if (olderCount?.count ?? 0) > 0 {
                Button("Index") { queue.indexOlder(queue.olderCandidates()) }
            }
        } message: {
            Text("Each one is downloaded through its destination, read on this Mac and dropped.")
        }
        .alert("Clear the index?", isPresented: $isConfirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Index", role: .destructive) { queue.clear() }
        } message: {
            Text("The text read from your images is deleted from this Mac. Search no longer finds it until you rebuild the index.")
        }
    }

    private var olderTitle: String {
        guard let olderCount, olderCount.count > 0 else { return String(localized: "Every image is already indexed.") }
        let size = ByteCountFormatter.string(fromByteCount: olderCount.bytes, countStyle: .file)
        return String(localized: "\(olderCount.count) images, about \(size) to download")
    }
}
