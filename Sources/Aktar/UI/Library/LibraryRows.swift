import Foundation
import Observation

/// An upload the way the Library's lists read it: the values they filter,
/// count, group and search by, copied out of the store. Reading a property
/// of a SwiftData record takes about a microsecond, and the lists go over
/// the whole history many times for one update.
struct LibraryRow: Identifiable, LibraryDated {
    let id: UUID
    let record: UploadRecord
    let createdAt: Date
    let filename: String
    let mimeType: String
    let byteSize: Int
    let destinationID: UUID
    let destinationName: String
    let isStarred: Bool
    let hasNote: Bool
    let isRemoteDeleted: Bool
    let watchedFolderID: UUID?
    let watchedFolderName: String?
    /// What its search words are looked for in.
    let text: LibrarySearchText

    init(_ record: UploadRecord) {
        self.record = record
        let note = record.note
        id = record.id
        createdAt = record.createdAt
        filename = record.localFilename
        mimeType = record.mimeType
        byteSize = record.byteSize
        destinationID = record.destinationID
        destinationName = record.destinationName
        isStarred = record.starredAt != nil
        hasNote = !(note?.isEmpty ?? true)
        isRemoteDeleted = record.remoteDeletedAt != nil
        watchedFolderID = record.watchedFolderID
        watchedFolderName = watchedFolderID == nil ? nil : record.watchedFolderName
        text = LibrarySearchText(filename: filename, url: record.publicURLString, objectKey: record.objectKey, note: note)
    }
}

/// Uploads in a list's order, and a number no other list has: what's worked
/// out from the list is kept as long as the number stays the same.
struct LibraryList {
    let rows: [LibraryRow]
    let version: Int

    @MainActor private static var lastVersion = 0

    @MainActor init(_ rows: [LibraryRow]) {
        Self.lastVersion += 1
        version = Self.lastVersion
        self.rows = rows
    }
}

/// The rows of the uploads the window's query returned. Each is read from
/// the store once, and again only when that upload changed.
@MainActor
@Observable
final class LibraryRows {
    /// Goes up when an upload in the list changes, so the views showing it
    /// update.
    private var changes = 0

    @ObservationIgnored private var records: [UploadRecord] = []
    @ObservationIgnored private var current = LibraryList([])
    /// Changed since their row was read.
    @ObservationIgnored private var stale: Set<ObjectIdentifier> = []

    /// Uploads read together share one observation: a change in one reads
    /// all of them again, which takes a millisecond or two. One each would
    /// make the first read much slower.
    private static let batch = 100

    func list(of records: [UploadRecord]) -> LibraryList {
        _ = changes
        guard !stale.isEmpty || !Self.isSame(records, self.records) else { return current }
        var known: [ObjectIdentifier: LibraryRow] = Dictionary(minimumCapacity: current.rows.count)
        for row in current.rows {
            let key = ObjectIdentifier(row.record)
            if !stale.contains(key) { known[key] = row }
        }
        stale = []
        let unread = records.filter { known[ObjectIdentifier($0)] == nil }
        for start in stride(from: 0, to: unread.count, by: Self.batch) {
            for row in read(Array(unread[start..<min(start + Self.batch, unread.count)])) {
                known[ObjectIdentifier(row.record)] = row
            }
        }
        self.records = records
        current = LibraryList(records.compactMap { known[ObjectIdentifier($0)] })
        return current
    }

    private func read(_ records: [UploadRecord]) -> [LibraryRow] {
        let keys = records.map { ObjectIdentifier($0) }
        return withObservationTracking {
            records.map(LibraryRow.init)
        } onChange: { [weak self] in
            // Called just before the value changes; the views read the rows
            // again later, when it has.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.changed(keys) }
            } else {
                Task { @MainActor in self?.changed(keys) }
            }
        }
    }

    private func changed(_ keys: [ObjectIdentifier]) {
        stale.formUnion(keys)
        changes += 1
    }

    /// The same uploads in the same order. A query that ran again without
    /// finding anything new gives another array of the same objects.
    private static func isSame(_ a: [UploadRecord], _ b: [UploadRecord]) -> Bool {
        guard a.count == b.count else { return false }
        return a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                a.baseAddress == b.baseAddress || a.indices.allSatisfy { a[$0] === b[$0] }
            }
        }
    }
}

/// Keeps the last result of something worked out from a whole list, for as
/// long as what it was worked out from (`key`) stays the same. Filled while
/// rendering, so it's a plain class: changing it updates nothing.
@MainActor
final class LibraryMemo<Key: Equatable, Value> {
    private var last: (key: Key, value: Value)?

    func value(for key: Key, _ make: () -> Value) -> Value {
        if let last, last.key == key { return last.value }
        let value = make()
        last = (key, value)
        return value
    }
}

/// The uploads selected in a window. An object rather than the window's own
/// state: only the views that show the selection read it, so a click doesn't
/// work the whole window out again.
@MainActor
@Observable
final class LibrarySelection {
    var ids: Set<UUID> = []
}
