import AppKit
import SwiftUI

/// Close Link / Reopen Link for an upload with a share page or a gallery
/// (docs/share-pages.md, "Closing a page's link").
struct PageLinkMenuItem: View {
    let record: UploadRecord
    @Environment(AppState.self) private var appState

    var body: some View {
        if record.sharePageKey != nil {
            if record.sharePageClosed == true {
                Button("Reopen Link") { PageLinkActions.reopen(record, using: appState.uploadManager) }
            } else {
                Button("Close Link\u{2026}") { PageLinkActions.close(record, using: appState.uploadManager) }
            }
        }
    }
}

@MainActor
enum PageLinkActions {
    static func close(_ record: UploadRecord, using manager: UploadManager) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Close this link?")
        alert.informativeText = String(localized: "The page will say it's no longer available. The file itself stays in your bucket and its own link still works.")
        alert.addButton(withTitle: String(localized: "Close Link"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do { try await manager.closePageLink(record) } catch { show(error) }
        }
    }

    static func reopen(_ record: UploadRecord, using manager: UploadManager) {
        Task {
            do { try await manager.reopenPageLink(record) } catch { show(error) }
        }
    }

    private static func show(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The link couldn't be changed")
        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}
