import CoreData
import Foundation
import SQLite3
import SwiftData

/// Which file the history is in (docs/history-sync.md, "A history that was
/// replaced"): the store's own id, and the highest row number its uploads
/// ever had. `Sync.sqlite` keeps the mark of the history it was compared
/// with. A store that's made anew (the file was missing or empty) has
/// another id, and one put back from an older backup a lower row number;
/// what's missing from either wasn't deleted here.
struct HistoryStoreMark: Equatable, Sendable {
    var id: String
    /// Never goes down in one store, whatever is deleted. Nil when the file
    /// doesn't say.
    var lastRow: Int64?

    /// Whether a store with this mark is the one `earlier` was made of,
    /// with everything it had then.
    func continues(_ earlier: HistoryStoreMark) -> Bool {
        guard id == earlier.id else { return false }
        guard let lastRow, let before = earlier.lastRow else { return true }
        return lastRow >= before
    }

    /// Nil for a history that's only in memory. Throws when the file isn't
    /// there or can't be read.
    static func read(_ container: ModelContainer) throws -> HistoryStoreMark? {
        guard let configuration = container.configurations.first, !configuration.isStoredInMemoryOnly else { return nil }
        let url = configuration.url
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        let metadata = try NSPersistentStoreCoordinator.metadataForPersistentStore(type: .sqlite, at: url)
        guard let id = metadata[NSStoreUUIDKey] as? String else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path]) }
        return HistoryStoreMark(id: id, lastRow: lastRow(at: url))
    }

    private static func lastRow(at url: URL) -> Int64? {
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 1000)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT Z_MAX FROM Z_PRIMARYKEY WHERE Z_NAME = 'UploadRecord'", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(statement, 0)
    }
}
