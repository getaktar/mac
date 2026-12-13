import Foundation

/// The App Group the app shares with its Finder Sync and widget extensions
/// (docs/checks-and-extras.md, parts 5 and 6). A team-prefixed group, which
/// a Developer ID build can use without a provisioning profile.
enum AktarAppGroup {
    static let identifier = "Y86FU5TSPQ.com.getaktar.mac"

    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
}

/// What the Finder extension shows (docs/checks-and-extras.md, part 5): the
/// app writes it to the App Group container, the extension reads it.
/// Links are kept so Copy Link and Copy Short Link work without the app;
/// a temporary link is made by the app (`FinderRequest`).
struct FinderIndex: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// Uploaded and still in history: a badge.
        case uploaded
        /// Uploading or waiting in the outbox: a clock.
        case pending
    }

    struct Entry: Codable, Equatable, Sendable {
        var path: String
        var state: State
        /// The record's ID (uploaded only).
        var id: String?
        var link: String?
        var shortLink: String?
        /// Whether the destination makes temporary links.
        var temporaryLinks: Bool?
        var date: Date
    }

    static let fileName = "FinderIndex.json"
    /// Finder Sync needs the folders to watch; at most this many, the
    /// most recent ones.
    static let maxFolders = 500
    /// Entries kept, newest first.
    static let maxEntries = 20_000

    var version = 1
    var updatedAt: Date
    /// Watched folders first, then the folders of the newest entries.
    var folders: [String]
    var entries: [Entry]

    /// The index of `entries` (newest first wins for a path) and `watched`.
    static func make(entries: [Entry], watched: [String], now: Date = .now) -> FinderIndex {
        var seen = Set<String>()
        var kept: [Entry] = []
        // Pending first: a file being uploaded again shows the clock.
        for entry in entries.sorted(by: { ($0.state == .pending ? 1 : 0, $0.date) > ($1.state == .pending ? 1 : 0, $1.date) })
            where seen.insert(entry.path).inserted {
            kept.append(entry)
            if kept.count == maxEntries { break }
        }
        var folders: [String] = []
        var folderSet = Set<String>()
        func add(_ folder: String) {
            guard folders.count < maxFolders, !folder.isEmpty, folderSet.insert(folder).inserted else { return }
            folders.append(folder)
        }
        watched.forEach(add)
        for entry in kept.sorted(by: { $0.date > $1.date }) {
            add((entry.path as NSString).deletingLastPathComponent)
        }
        return FinderIndex(updatedAt: now, folders: folders, entries: kept)
    }

    var byPath: [String: Entry] {
        Dictionary(entries.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
    }

    static var url: URL? { AktarAppGroup.container?.appendingPathComponent(fileName) }

    static func read() -> FinderIndex? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(FinderIndex.self, from: data)
    }

    func data() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }
}

/// What the Finder extension asks the app for, as a distributed
/// notification whose object is `action|id|seconds` (a sandboxed sender
/// can't attach userInfo). The app only acts while Finder is in front.
struct FinderRequest: Equatable, Sendable {
    static let notification = Notification.Name("com.getaktar.mac.finder-request")
    /// Posted by the app when it wrote a new index.
    static let indexChanged = Notification.Name("com.getaktar.mac.finder-index")
    /// Posted by the app to ask whether the extension runs; a running
    /// extension answers with `pong`, and also posts it when Finder starts
    /// it. `FIFinderSyncController.isExtensionEnabled` alone can't be
    /// trusted: on macOS 27 it said no while the extension was on and
    /// running.
    static let ping = Notification.Name("com.getaktar.mac.finder-ping")
    static let pong = Notification.Name("com.getaktar.mac.finder-pong")

    enum Action: String, Sendable {
        case copyTemporaryLink = "temporary-link"
        case show
    }

    var action: Action
    var id: UUID
    var seconds: Int64 = 0

    var string: String { "\(action.rawValue)|\(id.uuidString)|\(seconds)" }

    init(action: Action, id: UUID, seconds: Int64 = 0) {
        self.action = action
        self.id = id
        self.seconds = seconds
    }

    init?(_ string: String) {
        let parts = string.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, let action = Action(rawValue: String(parts[0])), let id = UUID(uuidString: String(parts[1])),
              let seconds = Int64(parts[2]), seconds >= 0 else { return nil }
        self.init(action: action, id: id, seconds: seconds)
    }
}
