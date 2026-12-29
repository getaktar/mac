import Foundation

/// Bulk actions on many uploads (docs/library.md, part 3): which of the
/// selection an action can do, why not for the rest, and the plans that
/// don't need the network (new keys for a move, Delete After's mode).
/// Kept free of the app around it, so it's tested on its own.
enum BulkAction: Hashable, Sendable {
    case copyTemporaryLinks
    case downloadZip
    case shareGallery
    case move
    /// Days, 0 for Never.
    case deleteAfter(Int)
    case deleteRemote
    /// Copy or move to another destination (the Board's drag between
    /// columns, the Storage map's Move to): the file is read back, so the
    /// same rules as Download as ZIP.
    case copyTo

    /// Up to 1,000 uploads per remote action.
    static let maxRemoteItems = 1_000
    /// A gallery holds at most 200 files.
    static let maxGalleryItems = 200
}

/// Why an upload can't be part of an action.
enum BulkReason: String, Hashable, Sendable, CaseIterable {
    case trashed
    case deletedRemotely
    case destinationGone
    case notS3
    case encrypted
    /// A limited key (docs/aktar-edge.md, E2): a temporary link would go
    /// around its download limit.
    case downloadLimit
    case hasSharePage
    case hasShortLink
    case customUploader
    case cantMove
    case cantDelete
    case noDeletionLink
    case noLink
    case unchanged

    /// "<n> <reason>", read after "can't be moved:".
    func phrase(count: Int) -> String {
        switch self {
        case .trashed: String(localized: "\(count) in the trash")
        case .deletedRemotely: String(localized: "\(count) already deleted")
        case .destinationGone: String(localized: "\(count) whose destination was removed")
        case .notS3: String(localized: "\(count) not on S3 storage")
        case .encrypted: String(localized: "\(count) encrypted")
        case .downloadLimit: String(localized: "\(String(localized: "Download limit")) (\(count))")
        case .hasSharePage: String(localized: "\(count) with a share page")
        case .hasShortLink: String(localized: "\(count) with a short link")
        case .customUploader: String(localized: "\(count) on a custom uploader")
        case .cantMove: String(localized: "\(count) on storage that can\u{2019}t move files")
        case .cantDelete: String(localized: "\(count) on storage Aktar can\u{2019}t delete from")
        case .noDeletionLink: String(localized: "\(count) on a custom uploader without a deletion link")
        case .noLink: String(localized: "\(count) without a link to fetch")
        case .unchanged: String(localized: "\(count) already set that way")
        }
    }

    /// The menu item's help when nothing in the selection is eligible.
    var help: String {
        switch self {
        case .trashed: String(localized: "These uploads are in the trash.")
        case .deletedRemotely: String(localized: "These files were already deleted.")
        case .destinationGone: String(localized: "These uploads\u{2019} destination was removed.")
        case .notS3: String(localized: "Temporary links need S3 storage.")
        case .encrypted: String(localized: "Encrypted uploads can only be opened through their page.")
        case .downloadLimit: String(localized: "Download limit")
        case .hasSharePage: String(localized: "Uploads with a share page keep their link where it is.")
        case .hasShortLink: String(localized: "Uploads with a short link keep their link where it is.")
        case .customUploader: String(localized: "A custom uploader\u{2019}s files can\u{2019}t be moved.")
        case .cantMove: String(localized: "This kind of storage can\u{2019}t move files.")
        case .cantDelete: String(localized: "Aktar can\u{2019}t delete files from this storage.")
        case .noDeletionLink: String(localized: "The custom uploader gave no deletion link.")
        case .noLink: String(localized: "There\u{2019}s no link to fetch these files from.")
        case .unchanged: String(localized: "Nothing to change.")
        }
    }
}

/// What a destination can do, as bulk actions need it.
struct BulkDestination: Equatable, Sendable {
    var id: UUID
    var name: String
    var kind: StorageKind
    var capabilities: StorageCapabilities
    /// `ExpiryRuleStore.durations`: the Delete after rules in its bucket.
    var expiryDurations: [Int]

    init(id: UUID, name: String, kind: StorageKind, capabilities: StorageCapabilities, expiryDurations: [Int]) {
        self.id = id
        self.name = name
        self.kind = kind
        self.capabilities = capabilities
        self.expiryDurations = expiryDurations
    }

    init(config: DestinationConfig, expiryDurations: [Int]) {
        self.init(id: config.id, name: config.name, kind: config.kind, capabilities: config.capabilities, expiryDurations: expiryDurations)
    }
}

/// One upload, as bulk actions need it.
struct BulkItem: Equatable, Sendable, Identifiable {
    var id: UUID
    var filename: String
    var objectKey: String
    var byteSize: Int64
    var destinationID: UUID
    /// Nil when the destination is gone.
    var destination: BulkDestination?
    var isEncrypted = false
    var isTrashed = false
    var isRemoteDeleted = false
    /// `sharePageKey`: a share page or a gallery made at upload.
    var hasSharePage = false
    var hasActiveShortLink = false
    var hasDeletionURL = false
    /// Immich-style ids that deleting needs.
    var hasRemoteIDs = false
    var hasPublicURL = true
    var expiresAt: Date?
    var expiryByApp = false
}

struct BulkSplit<Item> {
    var eligible: [Item] = []
    var ineligible: [(item: Item, reason: BulkReason)] = []

    var reasonCounts: [(reason: BulkReason, count: Int)] {
        var counts: [BulkReason: Int] = [:]
        for entry in ineligible { counts[entry.reason, default: 0] += 1 }
        return BulkReason.allCases.compactMap { reason in counts[reason].map { (reason, $0) } }
    }

    /// The most common reason, for a disabled menu item's help.
    var mainReason: BulkReason? {
        reasonCounts.max { $0.count < $1.count }?.reason
    }

    /// "2 with a share page, 1 on a custom uploader"
    var reasonsText: String {
        reasonCounts.map { $0.reason.phrase(count: $0.count) }.formatted(.list(type: .and))
    }
}

enum BulkEligibility {
    static func split(_ items: [BulkItem], for action: BulkAction) -> BulkSplit<BulkItem> {
        var split = BulkSplit<BulkItem>()
        for item in items {
            if let reason = reason(item, for: action) {
                split.ineligible.append((item, reason))
            } else {
                split.eligible.append(item)
            }
        }
        return split
    }

    /// Whether any of `items` can be part of `action`, and when none can,
    /// the most common reason: what a menu item shows. `split` without the
    /// lists, for a menu that asks about every action at once.
    static func availability(_ items: some Sequence<BulkItem>, for action: BulkAction) -> (isAvailable: Bool, mainReason: BulkReason?) {
        var reasons = BulkSplit<Void>()
        for item in items {
            guard let reason = reason(item, for: action) else { return (true, nil) }
            reasons.ineligible.append(((), reason))
        }
        return (false, reasons.mainReason)
    }

    /// Why `item` can't be part of `action`, or nil when it can.
    static func reason(_ item: BulkItem, for action: BulkAction) -> BulkReason? {
        // Never eligible for a remote action (they can still be tagged and
        // starred, which aren't checked here).
        if item.isTrashed { return .trashed }
        if item.isRemoteDeleted { return .deletedRemotely }
        guard let destination = item.destination else { return .destinationGone }
        let capabilities = destination.capabilities
        switch action {
        case .copyTemporaryLinks:
            guard capabilities.temporaryLinks else { return .notS3 }
            // The file is noise; its link is the page.
            if item.isEncrypted { return .encrypted }
            if EdgeLimits.isLimited(item.objectKey) { return .downloadLimit }
            return nil
        case .downloadZip, .copyTo:
            if item.isEncrypted { return .encrypted }
            if capabilities.keys { return nil }
            return item.hasPublicURL ? nil : .noLink
        case .shareGallery:
            if item.isEncrypted { return .encrypted }
            // A gallery page would show the file to every visitor
            // (docs/aktar-edge.md, E2).
            if EdgeLimits.isLimited(item.objectKey) { return .downloadLimit }
            return item.hasPublicURL || capabilities.keyLinks ? nil : .noLink
        case .move:
            return moveReason(item, destination: destination)
        case .deleteAfter(let days):
            switch DeleteAfterPlanner.mode(for: item, days: days) {
            case .rule, .app, .clear: return nil
            case .notPossible(let reason): return reason
            }
        case .deleteRemote:
            guard capabilities.delete else { return .cantDelete }
            if destination.kind == .http { return item.hasDeletionURL ? nil : .noDeletionLink }
            if destination.kind == .immich { return item.hasRemoteIDs ? nil : .cantDelete }
            return capabilities.keys ? nil : .cantDelete
        }
    }

    /// Move to Folder (3.5): `keys` and `copy`, and not an upload whose
    /// link something else points at (a share page, a gallery made at
    /// upload, an encrypted one's page, an active short link).
    static func moveReason(_ item: BulkItem, destination: BulkDestination) -> BulkReason? {
        guard destination.capabilities.keys else { return .customUploader }
        guard destination.capabilities.copy || destination.capabilities.rename else { return .cantMove }
        if item.isEncrypted { return .encrypted }
        if item.hasSharePage { return .hasSharePage }
        if item.hasActiveShortLink { return .hasShortLink }
        return nil
    }

    /// Copy or move to `target`: the ones already there are left out (not
    /// listed as ineligible, there's nothing to do for them), the rest
    /// split by whether their file can be read back.
    static func copySplit(_ items: [BulkItem], to target: UUID) -> BulkSplit<BulkItem> {
        split(items.filter { $0.destinationID != target }, for: .copyTo)
    }

    /// Share as Gallery's host: the destinations of the eligible files that
    /// can hold a page, the one with the most files first. Empty when none
    /// can (all on custom uploaders).
    static func galleryHosts(_ items: [BulkItem]) -> [BulkDestination] {
        var counts: [UUID: (destination: BulkDestination, count: Int, first: Int)] = [:]
        for (index, item) in items.enumerated() {
            guard let destination = item.destination, destination.capabilities.sharePages else { continue }
            if let existing = counts[destination.id] {
                counts[destination.id] = (existing.destination, existing.count + 1, existing.first)
            } else {
                counts[destination.id] = (destination, 1, index)
            }
        }
        return counts.values
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.first < $1.first }
            .map(\.destination)
    }
}

/// Keys for Move to Folder and Delete After.
enum BulkKeys {
    /// A folder typed in the sheet, normalized like the bucket browser's
    /// New Folder: no leading or trailing slashes, empty segments and
    /// spaces around them dropped. Empty is the root.
    static func normalizedFolder(_ raw: String) -> String {
        raw.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
            .joined(separator: "/")
    }

    /// `<tmp/{N}d/ if the key had it><folder>/<file name>`, so expiry is
    /// kept.
    static func movedKey(_ key: String, toFolder folder: String) -> String {
        let name = key.split(separator: "/").last.map(String.init) ?? key
        let expiring = UploadExpiry.days(forKey: key).map(UploadExpiry.prefix(days:)) ?? ""
        let folder = normalizedFolder(folder)
        return expiring + (folder.isEmpty ? "" : folder + "/") + name
    }

    /// The key without a `tmp/{N}d/` prefix.
    static func withoutExpiry(_ key: String) -> String {
        guard let days = UploadExpiry.days(forKey: key) else { return key }
        return String(key.dropFirst(UploadExpiry.prefix(days: days).count))
    }

    /// The key moved into `tmp/{days}d/` (or out of it for 0).
    static func expiringKey(_ key: String, days: Int) -> String {
        let bare = withoutExpiry(key)
        return days == 0 ? bare : UploadExpiry.prefix(days: days) + bare
    }

    /// The first of `key`, `<base>-2.<ext>`, `<base>-3.<ext>`, ... that
    /// `isTaken` says is free (as trash restore does); nil after 1,000.
    static func freeKey(_ key: String, isTaken: @Sendable (String) async throws -> Bool) async rethrows -> String? {
        if try await !isTaken(key) { return key }
        for number in 2...1000 {
            let candidate = Trash.candidate(key, number: number)
            if try await !isTaken(candidate) { return candidate }
        }
        return nil
    }
}

/// Delete After (3.6): how each upload's expiry is set.
enum DeleteAfterPlanner {
    enum Mode: Equatable {
        /// Moved into `tmp/{N}d/` (or out of it for Never) on a bucket with
        /// that rule; `newKey` is where it goes.
        case rule(newKey: String)
        /// The key stays; Aktar deletes it itself at `expiresAt`.
        case app
        /// Never on an app-mode upload: `expiresAt` and `expiryByApp` go.
        case clear
        case notPossible(BulkReason)
    }

    static func mode(for item: BulkItem, days: Int) -> Mode {
        if item.isTrashed { return .notPossible(.trashed) }
        if item.isRemoteDeleted { return .notPossible(.deletedRemotely) }
        guard let destination = item.destination else { return .notPossible(.destinationGone) }
        let canMove = BulkEligibility.moveReason(item, destination: destination) == nil
        let currentDays = UploadExpiry.days(forKey: item.objectKey)
        if days == 0 {
            if item.expiryByApp { return .clear }
            guard currentDays != nil else { return .notPossible(.unchanged) }
            guard canMove, destination.capabilities.expiryRules || destination.capabilities.keys else {
                return .notPossible(BulkEligibility.moveReason(item, destination: destination) ?? .cantMove)
            }
            return .rule(newKey: BulkKeys.expiringKey(item.objectKey, days: 0))
        }
        if destination.capabilities.expiryRules, destination.expiryDurations.contains(days), canMove {
            if currentDays == days, !item.expiryByApp { return .notPossible(.unchanged) }
            return .rule(newKey: BulkKeys.expiringKey(item.objectKey, days: days))
        }
        // App mode: keyed kinds, a custom uploader with a deletion link,
        // a service deleted through the ids it gave.
        guard destination.capabilities.delete else { return .notPossible(.cantDelete) }
        switch destination.kind {
        case .http:
            return item.hasDeletionURL ? .app : .notPossible(.noDeletionLink)
        case .immich:
            return item.hasRemoteIDs ? .app : .notPossible(.cantDelete)
        default:
            return destination.capabilities.keys ? .app : .notPossible(.cantDelete)
        }
    }
}

/// What the expiry sweep does with an app-mode upload that's due.
enum AppExpirySweep {
    enum Plan: Equatable {
        /// Nothing to delete from (the destination or its keys are gone, or
        /// the storage can't delete): the record goes.
        case forgetRecord
        /// A custom uploader: through its deletion link.
        case deletionLink
        /// Through the ids the upload kept (no keys).
        case remoteIDs
        /// By key, after checking it wasn't uploaded again.
        case byKey
    }

    static func plan(destination: BulkDestination?, hasDeletionURL: Bool, hasRemoteIDs: Bool) -> Plan {
        guard let destination, destination.capabilities.delete else { return .forgetRecord }
        if destination.kind == .http { return hasDeletionURL ? .deletionLink : .forgetRecord }
        if !destination.capabilities.keys || !destination.capabilities.exists {
            return hasRemoteIDs ? .remoteIDs : .forgetRecord
        }
        return .byKey
    }

    /// Whether the object's last write is newer than the upload: anything
    /// more than a minute after it was written is a later upload to the
    /// same key, which stays.
    static func uploadedAgain(recordWrittenAt: Date, objectWrittenAt: Date) -> Bool {
        objectWrittenAt > recordWrittenAt.addingTimeInterval(60)
    }
}

/// The result of a remote bulk action, for the notice or the result sheet.
struct BulkReport: Identifiable {
    struct Failure: Identifiable {
        let id: UUID
        let filename: String
        let reason: String
    }

    let id = UUID()
    let title: String
    var done: [UUID] = []
    var failed: [Failure] = []
    /// Cancelled before they started.
    var notStarted: [Failure] = []

    var isClean: Bool { failed.isEmpty && notStarted.isEmpty }

    /// Copy Report: file name and reason per line.
    var plainText: String {
        (failed + notStarted).map { "\($0.filename)\t\($0.reason)" }.joined(separator: "\n")
    }

    /// The backend's error message, shortened to one line.
    static func shortReason(_ error: Error) -> String {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let line = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? message
        return line.count > 160 ? String(line.prefix(159)) + "\u{2026}" : line
    }
}
