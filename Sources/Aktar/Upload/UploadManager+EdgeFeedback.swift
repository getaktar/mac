import Foundation
import os

private let feedbackLog = Logger(subsystem: "com.getaktar.mac", category: "EdgeFeedback")

/// Comments and reactions (docs/aktar-edge.md, E4) for share pages written
/// by the upload pipeline.
extension UploadManager {
    /// After a new page is written: when the destination's Edge has
    /// "Comments and reactions on new share pages" on, `PUT pages` turns
    /// them on for it. Best effort: a failure is only logged, and the
    /// Library details then show the page as off. Returns whether the page
    /// is meant to have them (for the link that's copied).
    @discardableResult
    func turnOnEdgeFeedback(kind: SharePage.Kind, pageKey: String, destination: DestinationConfig) -> Bool {
        guard EdgeFeedback.turnsOn(kind, pageKey: pageKey, edge: destination.edge), let edge = destination.edge,
              let edgeKey = EdgeKeychain.load(for: destination.id) else { return false }
        Task.detached {
            do {
                try await EdgeClient(base: edge.url, edgeKey: edgeKey).setPage(pageKey, on: true)
            } catch {
                feedbackLog.error("Turning on comments for a page failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        return true
    }

    /// The link to copy for a new page: its Edge link in workers.dev mode
    /// when comments are on for it, else `link` as it is.
    func edgeFeedbackLink(_ link: URL, pageKey: String, destination: DestinationConfig, commentsOn: Bool) -> URL {
        EdgeFeedback.copiedPageLink(edge: destination.edge, pageKey: pageKey, commentsOn: commentsOn) ?? link
    }
}
