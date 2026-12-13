import Foundation

/// E1 (docs/aktar-edge.md, "Views, downloads and the first view"): which
/// keys a record is counted under, its numbers, and which Worker events
/// become notifications.
enum EdgeCounting {
    /// The key whose `views` count (the page if there is one, else the
    /// file) and the file key, whose `downloads` count.
    static func keys(fileKey: String, pageKey: String?) -> (views: String, downloads: String) {
        (pageKey.flatMap { $0.isEmpty ? nil : $0 } ?? fileKey, fileKey)
    }

    struct RecordStats: Equatable, Sendable {
        var views: Int
        var downloads: Int
        /// The first counted request of either key.
        var firstViewedAt: Date?
    }

    /// A record's numbers from `POST stats`; keys without any are zero.
    static func stats(fileKey: String, pageKey: String?, from stats: [String: EdgeStats]) -> RecordStats {
        let keys = keys(fileKey: fileKey, pageKey: pageKey)
        let view = stats[keys.views]
        let file = stats[keys.downloads]
        let first = [view?.firstAt, keys.views == keys.downloads ? nil : file?.firstAt].compactMap { $0 }.min()
        return RecordStats(
            views: view?.views ?? 0,
            downloads: file?.downloads ?? 0,
            firstViewedAt: first.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        )
    }

    /// Whether a record's link goes through the Worker. In route mode every
    /// link on the domain does; on workers.dev only links made with Edge
    /// (download limits, links on the Edge host).
    static func isCounted(edge: EdgeSettings, fileKey: String, linkHosts: [String]) -> Bool {
        if edge.mode == .route { return true }
        if fileKey.hasPrefix("aktar-limited/") { return true }
        let host = edge.host.lowercased()
        return linkHosts.contains { $0.lowercased() == host }
    }
}

/// What the app keeps per Edge destination for its events: the last event
/// id seen and the records already announced as first viewed (a page view
/// and its file's download are one record). On this Mac only, never synced.
struct EdgeEventsState: Codable, Equatable, Sendable {
    var last: Int
    var firstViews: [UUID] = []

    static let firstViewsLimit = 2000
}

enum EdgeEventsStore {
    private static func key(_ destinationID: UUID) -> String { "edge.events.\(destinationID.uuidString)" }

    static func load(_ destinationID: UUID, defaults: UserDefaults = .standard) -> EdgeEventsState? {
        guard let data = defaults.data(forKey: key(destinationID)) else { return nil }
        return try? JSONDecoder().decode(EdgeEventsState.self, from: data)
    }

    static func save(_ state: EdgeEventsState, for destinationID: UUID, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: key(destinationID))
    }

    static func forget(_ destinationID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(destinationID))
    }
}

/// Turns pulled events into notifications.
enum EdgeEventPlanner {
    /// The history record an event's key belongs to.
    struct RecordRef: Equatable, Sendable {
        let id: UUID
        let name: String
    }

    struct Note: Equatable, Sendable {
        let kind: EdgeEvent.Kind
        let recordID: UUID
        let title: String
        let body: String
    }

    /// The notifications for `events` (oldest first) and the state to keep.
    /// Events of a kind that's off, of a kind this version doesn't know or
    /// for a key that isn't a history record are skipped.
    static func plan(events: [EdgeEvent], last: Int, state: EdgeEventsState, notify: EdgeSettings.Notify,
                     record: (String) -> RecordRef?) -> (notes: [Note], state: EdgeEventsState) {
        var state = state
        var notes: [Note] = []
        var announced = Set(state.firstViews)
        for event in events where event.id > state.last {
            guard let kind = event.kind, let ref = record(event.key) else { continue }
            if kind == .firstView {
                // Once per record, even if it's switched off now.
                guard announced.insert(ref.id).inserted else { continue }
                state.firstViews.append(ref.id)
            }
            guard notify.allows(kind) else { continue }
            notes.append(note(kind: kind, ref: ref, detail: event.detail))
        }
        if state.firstViews.count > EdgeEventsState.firstViewsLimit {
            state.firstViews.removeFirst(state.firstViews.count - EdgeEventsState.firstViewsLimit)
        }
        state.last = max(state.last, last, events.map(\.id).max() ?? 0)
        return (notes, state)
    }

    static func note(kind: EdgeEvent.Kind, ref: RecordRef, detail: String?) -> Note {
        switch kind {
        case .firstView:
            return Note(kind: kind, recordID: ref.id, title: String(localized: "First view"),
                        body: String(localized: "\(ref.name) was opened for the first time."))
        case .limitReached:
            return Note(kind: kind, recordID: ref.id, title: String(localized: "Download limit reached"),
                        body: detail == "deleted"
                            ? String(localized: "\(ref.name): the last allowed download is done. The file was deleted.")
                            : String(localized: "\(ref.name): the last allowed download is done."))
        case .comment:
            // The comment on one line, cut at 100 characters; the Worker
            // sends up to 140 of it.
            let text = EdgeFeedback.snippet(detail ?? "")
            return Note(kind: kind, recordID: ref.id, title: String(localized: "New comment"), body: text.isEmpty ? ref.name : "\(ref.name): \(text)")
        }
    }
}
