import AppKit
import SwiftUI

/// "Copy Temporary Link" for an upload in history: a fresh presigned link,
/// which works even when the bucket is private or the one copied at upload
/// time has run out. It also shows one as a QR code.
struct RecordTemporaryLinkMenu: View {
    let record: UploadRecord
    /// "Copy New Link" in Broken Links (docs/checks-and-extras.md, part 2).
    var title: LocalizedStringKey = "Copy Temporary Link"
    @Environment(AppState.self) private var appState

    var body: some View {
        // An encrypted upload's file can't be opened on its own, and a
        // limited one's signed link would go around its download limit
        // (docs/aktar-edge.md, E2); its long links answer 404 too.
        if !record.isEncrypted, !record.isEdgeLimited, canSign { menu }
    }

    /// Only where the upload's destination signs links (one that's gone
    /// keeps the menu, which then says so).
    private var canSign: Bool {
        appState.destinationStore.destination(for: record)?.capabilities.temporaryLinks ?? true
    }

    private var menu: some View {
        Menu(title) {
            ForEach(TemporaryLinkDuration.allCases) { duration in
                Button(duration.title) {
                    Task {
                        do {
                            let url = try await appState.uploadManager.temporaryURL(for: record, validFor: duration)
                            ClipboardService.copy(url.absoluteString)
                        } catch {
                            NSSound.beep()
                        }
                    }
                }
            }
            // 30 days, 1 year or a date with Aktar Edge (docs/aktar-edge.md, E3).
            RecordLongLinkMenuItems(record: record)
            Divider()
            Menu("Show QR Code") {
                ForEach(TemporaryLinkDuration.allCases) { duration in
                    Button(duration.title) {
                        QRCodeWindowController.shared.show(for: record, validFor: duration, uploadManager: appState.uploadManager)
                    }
                }
            }
        }
    }
}
