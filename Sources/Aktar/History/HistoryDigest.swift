import Foundation
import SwiftData

/// What the Finder extension's index and the widgets show, read from the
/// complete history. Both are made again after every change, and reading
/// 5,000 uploads takes a fifth of a second each time, so it happens in the
/// background, in a context of its own. A model can't leave its context:
/// what comes back are plain values.
enum HistoryDigest {
    /// Runs `body` in the background, on what has been saved so far.
    static func read<T: Sendable>(_ container: ModelContainer, _ body: @escaping @Sendable (ModelContext) -> T) async -> T {
        await Task.detached(priority: .utility) { body(ModelContext(container)) }.value
    }

    // MARK: - The Finder index

    /// An upload made from a file the user has on this Mac.
    struct LocalFile: Equatable, Sendable {
        var entry: FinderIndex.Entry
        /// Where it's stored, to ask whether temporary links can be made
        /// there; nil for an upload that never gets one.
        var destinationID: UUID?
    }

    struct LocalFiles: Equatable, Sendable {
        var files: [LocalFile] = []
        /// Asked for, and not in the history (any more).
        var missing: Set<UUID> = []
    }

    /// The uploads in `paths` (a record's id to the file it was made from)
    /// whose file is still there to link to.
    static func localFiles(_ paths: [UUID: String], in context: ModelContext, now: Date = .now) -> LocalFiles {
        guard !paths.isEmpty else { return LocalFiles() }
        var found = LocalFiles()
        found.missing = Set(paths.keys)
        // By upload: looking through all of them for each took seconds for
        // a thousand uploads with a short link each.
        let active = ShortLinkStatus.active.rawValue
        let links = (try? context.fetch(FetchDescriptor<ShortLink>(predicate: #Predicate { $0.statusRaw == active }))) ?? []
        let linksByUpload = Dictionary(grouping: links, by: \.uploadID)
        for record in context.uploads(ids: Array(paths.keys)) {
            let id = record.id
            found.missing.remove(id)
            guard let path = paths[id], record.remoteDeletedAt == nil, record.trashedAt == nil else { continue }
            if let expires = record.expiresAt, expires < now { continue }
            let short = linksByUpload[id].flatMap { ShortLinkRules.active($0, now: now) }
            let entry = FinderIndex.Entry(path: path, state: .uploaded, id: id.uuidString,
                                          link: record.shareURLString, shortLink: short?.shortUrl,
                                          temporaryLinks: false, date: record.writtenAt)
            // A limited key never gets one (docs/aktar-edge.md, E2).
            found.files.append(LocalFile(entry: entry, destinationID: record.isEncrypted || record.isEdgeLimited ? nil : record.destinationID))
        }
        return found
    }

    // MARK: - The widgets

    struct RecentUpload: Equatable, Sendable {
        var id: UUID
        var name: String
        var link: String
        var date: Date
        var destination: String
    }

    /// A destination's uploads this month, and what it stores now.
    struct Totals: Equatable, Sendable {
        var files = 0
        var bytes: Int64 = 0
        var stored: Int64 = 0
    }

    /// The newest uploads that are still there.
    static func recentUploads(_ count: Int, in context: ModelContext) -> [RecentUpload] {
        var descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.remoteDeletedAt == nil && $0.trashedAt == nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = count
        return ((try? context.fetch(descriptor)) ?? []).map { record in
            RecentUpload(id: record.id, name: record.localFilename, link: record.shareURLString,
                         date: record.createdAt, destination: record.destinationName)
        }
    }

    static func totals(in context: ModelContext, now: Date = .now, calendar: Calendar = .current) -> [UUID: Totals] {
        let start = calendar.dateInterval(of: .month, for: now)?.start ?? now
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.remoteDeletedAt == nil && $0.trashedAt == nil })
        var totals: [UUID: Totals] = [:]
        for record in (try? context.fetch(descriptor)) ?? [] {
            let bytes = Int64(record.byteSize)
            var total = totals[record.destinationID] ?? Totals()
            if record.expiresAt.map({ $0 > now }) ?? true { total.stored += bytes }
            if record.createdAt >= start {
                total.files += 1
                total.bytes += bytes
            }
            totals[record.destinationID] = total
        }
        return totals
    }
}
