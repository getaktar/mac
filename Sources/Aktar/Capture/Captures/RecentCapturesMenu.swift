import AppKit
import SwiftUI

/// Recent Captures in the panel's menu (docs/capture-editor.md, AKT-60):
/// the last 20 captures in the captures folder, with their thumbnail, time
/// and whether they were uploaded, and the quick access card's actions.
struct RecentCapturesMenu: View {
    private var center: CaptureCenter { CaptureCenter.shared }

    var body: some View {
        Menu("Recent Captures") {
            if center.recent.isEmpty {
                Text("No captures yet")
            }
            ForEach(center.recent) { capture in
                RecentCaptureItem(capture: capture)
            }
            if !center.recent.isEmpty {
                Divider()
                if center.recent.filter({ !$0.isRecording }).count >= CombineLayout.minImages, let appState = center.appState {
                    Button("Combine Captures\u{2026}") {
                        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
                        CombineWindowController.showRecentCaptures(appState: appState)
                    }
                }
                Button("Show Captures Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([center.folder.root])
                }
            }
        }
    }
}

private struct RecentCaptureItem: View {
    let capture: CapturesFolder.Capture

    private var record: UploadRecord? { CaptureCenter.shared.uploadedRecord(capture.id) }

    var body: some View {
        let record = record
        Menu {
            if let record, let appState = CaptureCenter.shared.appState {
                Button("Copy Link") { ClipboardService.copy(appState.uploadManager.copyText(for: record)) }
            } else {
                Button("Upload") { CaptureCenter.shared.upload(capture.id) }
            }
            Button("Copy") { CaptureCenter.shared.copy(capture.id) }
            Button("Edit\u{2026}") { close { CaptureCenter.shared.edit(capture.id) } }
            if capture.isRecording {
                Button("Convert to GIF") { close { CaptureCenter.shared.convertToGIF(capture.id) } }
            } else {
                Button("Pin") { close { CaptureCenter.shared.pin(capture.id) } }
            }
            Button("Save\u{2026}") { close { CaptureCenter.shared.saveAs(capture.id) } }
            Button("Show Quick Access") { close { QuickAccessController.shared.show(captureID: capture.id) } }
        } label: {
            if let image = Self.thumbnail(capture) {
                Image(nsImage: image)
            }
            Text(verbatim: label(uploaded: record != nil))
        }
    }

    private func label(uploaded: Bool) -> String {
        var time = capture.createdAt.formatted(date: .abbreviated, time: .shortened)
        if capture.isRecording { time = String(localized: "\(time), screen recording") }
        return uploaded ? String(localized: "\(time), uploaded") : time
    }

    private func close(_ action: @escaping () -> Void) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        action()
    }

    /// Menus show an image at its own size: made 36 x 24 points.
    static func thumbnail(_ capture: CapturesFolder.Capture) -> NSImage? {
        guard let image = CaptureImageIO.thumbnail(capture.currentImageURL, maxPixels: 96) else { return nil }
        let ratio = CGFloat(image.width) / CGFloat(max(image.height, 1))
        let height: CGFloat = 24
        return NSImage(cgImage: image, size: CGSize(width: min(height * ratio, 48), height: height))
    }
}
