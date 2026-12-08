import AppKit
import SwiftUI

/// The "Copies" row of an upload's details (docs/mirror-destinations.md,
/// "Library"): each mirror with the copy's state and link, and Retry
/// Copies when one failed.
struct MirrorCopiesRow: View {
    @Environment(AppState.self) private var appState
    let record: UploadRecord

    var body: some View {
        let copies = record.mirrorCopies
        let failed = copies.filter { $0.status == .failed }.count
        HStack(alignment: .firstTextBaseline) {
            Text("Copies")
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(copies) { copy in
                    row(copy)
                }
                if failed > 0 {
                    HStack {
                        Text(UploadManager.copiesFailedText(failed))
                            .foregroundStyle(.orange)
                        Button("Retry Copies") { appState.uploadManager.retryCopies(record) }
                            .controlSize(.small)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
    }

    private func row(_ copy: MirrorCopy) -> some View {
        HStack(spacing: 6) {
            switch copy.status {
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .pending:
                ProgressView().controlSize(.mini)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Text(verbatim: copy.destinationName)
                .help(copy.error ?? copy.objectKey ?? "")
            if copy.status == .done, let url = copy.url.flatMap(URL.init(string:)) {
                Button("Copy") { ClipboardService.copy(url.absoluteString) }
                    .buttonStyle(.link)
                Button("Open") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.link)
            } else if copy.status == .pending {
                Text("Copying\u{2026}").foregroundStyle(.secondary)
            } else if let error = copy.error {
                Text(verbatim: error)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(error)
            }
        }
    }
}

/// Asks whether deleting uploads takes their copies on mirror
/// destinations too (docs/mirror-destinations.md, "Delete, Trash,
/// Replace"). Nil when nothing has copies or the user cancelled; `true`
/// deletes them, the default.
@MainActor
enum MirrorCopiesPrompt {
    enum Answer {
        case deleteCopies
        case keepCopies
        case cancel
    }

    /// The mirror names of `records`' done copies, in order, once each.
    static func names(_ records: [UploadRecord]) -> [String] {
        var names: [String] = []
        for record in records {
            for copy in record.doneMirrorCopies where !names.contains(copy.destinationName) {
                names.append(copy.destinationName)
            }
        }
        return names
    }

    /// Asks only when there are copies; otherwise `.keepCopies` (there is
    /// nothing to delete).
    static func ask(for records: [UploadRecord]) -> Answer {
        let names = names(records)
        guard !names.isEmpty else { return .keepCopies }
        let alert = NSAlert()
        alert.messageText = String(localized: "Also delete the copies on \(ListFormatter.localizedString(byJoining: names))?")
        alert.informativeText = String(localized: "Keep them if they\u{2019}re your backup.")
        alert.addButton(withTitle: String(localized: "Delete Copies Too"))
        alert.addButton(withTitle: String(localized: "Keep Copies"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .deleteCopies
        case .alertSecondButtonReturn: return .keepCopies
        default: return .cancel
        }
    }
}
