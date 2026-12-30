import Combine
import Foundation
import Observation
import SwiftData

/// The uploads a window works with, newest first. They're read once; after
/// that, each save is followed by what it says it changed. A `@Query` reads
/// the complete history again after every save: with 5,000 uploads each
/// star, note and finished upload held the app up for a quarter of a second.
@available(macOS 15, *)
@MainActor
@Observable
final class LibraryHistory {
    /// Leaves out what's in the trash (docs/trash.md).
    @ObservationIgnored private let withoutTrash: Bool
    @ObservationIgnored private var context: ModelContext?
    @ObservationIgnored private var saves: AnyCancellable?

    private var records: [UploadRecord] = []
    /// `records` by their identifier; made when a save first asks.
    @ObservationIgnored private var known: [PersistentIdentifier: UploadRecord]?

    /// After more changes than this in one save everything is read again.
    private static let maxChanges = 1000

    init(withoutTrash: Bool) {
        self.withoutTrash = withoutTrash
    }

    /// Reads the history the first time it's asked for.
    func records(in context: ModelContext) -> [UploadRecord] {
        if self.context !== context { start(context) }
        return records
    }

    private func start(_ context: ModelContext) {
        self.context = context
        reload()
        saves = NotificationCenter.default.publisher(for: ModelContext.didSave, object: context).sink { [weak self] notification in
            let change = Change(notification)
            // Only the main context writes (UploadRepository).
            MainActor.assumeIsolated { self?.saved(change) }
        }
    }

    private var descriptor: FetchDescriptor<UploadRecord> {
        let newestFirst = [SortDescriptor(\UploadRecord.createdAt, order: .reverse)]
        guard withoutTrash else { return FetchDescriptor(sortBy: newestFirst) }
        return FetchDescriptor(predicate: #Predicate { $0.trashedAt == nil }, sortBy: newestFirst)
    }

    private func reload() {
        known = nil
        records = (try? context?.fetch(descriptor)) ?? []
    }

    // MARK: - Saves

    /// The uploads a save changed.
    private struct Change: Sendable {
        var inserted: [PersistentIdentifier]
        var updated: [PersistentIdentifier]
        var deleted: [PersistentIdentifier]

        var count: Int { inserted.count + updated.count + deleted.count }

        /// Nil when the notification doesn't say.
        init?(_ notification: Notification) {
            let entity = Schema.entityName(for: UploadRecord.self)
            func uploads(_ key: ModelContext.NotificationKey) -> [PersistentIdentifier]? {
                (notification.userInfo?[key.rawValue] as? [PersistentIdentifier])?.filter { $0.entityName == entity }
            }
            guard let inserted = uploads(.insertedIdentifiers), let updated = uploads(.updatedIdentifiers),
                  let deleted = uploads(.deletedIdentifiers) else { return nil }
            (self.inserted, self.updated, self.deleted) = (inserted, updated, deleted)
        }
    }

    private func saved(_ change: Change?) {
        guard let context, let change, change.count <= Self.maxChanges else { return reload() }
        guard change.count > 0 else { return }
        var list = Draft(records: records, known: known ?? Draft.byIdentifier(records))
        for id in change.deleted { list.remove(id) }
        var stayed: [PersistentIdentifier] = []
        for id in change.updated {
            guard let record = list.known[id] else { continue }
            if shows(record) { stayed.append(id) } else { list.remove(id) }
        }
        // Before anything is added: a place is only found in a list in order.
        list.keepInOrder(stayed)
        for id in change.updated + change.inserted where list.known[id] == nil {
            if let record = upload(id, in: context), shows(record) { list.insert(record, id: id) }
        }
        // Something it didn't say.
        guard list.records.count == (try? context.fetchCount(descriptor)) else { return reload() }
        known = list.known
        if list.changed { records = list.records }
    }

    private func shows(_ record: UploadRecord) -> Bool {
        !withoutTrash || record.trashedAt == nil
    }

    private func upload(_ id: PersistentIdentifier, in context: ModelContext) -> UploadRecord? {
        if let record: UploadRecord = context.registeredModel(for: id) { return record }
        var descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.persistentModelID == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// The history while a save is applied to it.
    private struct Draft {
        var records: [UploadRecord]
        var known: [PersistentIdentifier: UploadRecord]
        var changed = false

        static func byIdentifier(_ records: [UploadRecord]) -> [PersistentIdentifier: UploadRecord] {
            Dictionary(records.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { first, _ in first })
        }

        mutating func remove(_ id: PersistentIdentifier) {
            guard let record = known.removeValue(forKey: id), let index = index(of: record) else { return }
            records.remove(at: index)
            changed = true
        }

        mutating func insert(_ record: UploadRecord, id: PersistentIdentifier) {
            known[id] = record
            let date = record.createdAt
            // The first one that isn't newer.
            var (low, high) = (0, records.count)
            while low < high {
                let middle = (low + high) / 2
                if records[middle].createdAt > date { low = middle + 1 } else { high = middle }
            }
            records.insert(record, at: low)
            changed = true
        }

        /// History sync can change uploads' dates, several in one save. The
        /// records have their new dates already, so when one is out of place
        /// all the changed ones are taken out before any is put back.
        mutating func keepInOrder(_ ids: [PersistentIdentifier]) {
            let changed = ids.compactMap { id in known[id].map { (id, $0) } }
            guard changed.contains(where: { isOutOfPlace($0.1) }) else { return }
            for (id, _) in changed { remove(id) }
            for (id, record) in changed { insert(record, id: id) }
        }

        private func isOutOfPlace(_ record: UploadRecord) -> Bool {
            guard let index = index(of: record) else { return false }
            let date = record.createdAt
            return (index > 0 && records[index - 1].createdAt < date)
                || (index + 1 < records.count && records[index + 1].createdAt > date)
        }

        private func index(of record: UploadRecord) -> Int? {
            records.firstIndex { $0 === record }
        }
    }
}
