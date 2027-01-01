import Foundation
import SQLite3

/// History sync's local tables (docs/history-sync.md, "Local storage per
/// platform") in their own SQLite file, `Sync.sqlite`, next to the history:
///
/// - `sync_state`: one row per setting (enabled, destination, syncID, epoch,
///   device id, seqs, the hybrid clock's `lastU`, last sync and error).
/// - `sync_seen`: per device and epoch, the highest seq merged here.
/// - `sync_parts`: every part this device knows, with its stamp, raw `v`,
///   a dirty flag and `k`, the hash of the history's own value when the part
///   was last applied or written (what local change detection compares).
/// - `sync_devices`: what `device.aks` files and listings said.
/// - `sync_pending`: entities merged here whose history rows still have to
///   be brought up to date (crash safety between the two stores).
///
/// A separate file rather than SwiftData models: the parts table is large
/// (several rows per upload, plus tombstones kept for good), written in
/// bulk transactions and read as raw JSON, which SQLite does well and
/// SwiftData doesn't; the history's SwiftData schema stays as it is for
/// everyone who never turns sync on; and Turn Off removes it all by
/// deleting one file. The key is never here (it's in the Keychain).
final class SyncDatabase: @unchecked Sendable {
    let url: URL
    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()

    static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Aktar", isDirectory: true).appendingPathComponent("Sync.sqlite")
    }

    init(url: URL = SyncDatabase.defaultURL) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !open() {
            close()
            Self.removeFiles(at: url)
            _ = open()
        }
    }

    deinit { close() }

    static func removeFiles(at url: URL) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
        }
    }

    private func open() -> Bool {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return false }
        let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS sync_state (key TEXT PRIMARY KEY NOT NULL, value TEXT);
        CREATE TABLE IF NOT EXISTS sync_seen (device TEXT NOT NULL, epoch INTEGER NOT NULL, seq INTEGER NOT NULL,
          snapshot INTEGER, PRIMARY KEY (device, epoch));
        CREATE TABLE IF NOT EXISTS sync_parts (type TEXT NOT NULL, id TEXT NOT NULL, part TEXT NOT NULL,
          u INTEGER NOT NULL, d TEXT NOT NULL, v TEXT, dirty INTEGER NOT NULL DEFAULT 0, k TEXT,
          PRIMARY KEY (type, id, part));
        CREATE INDEX IF NOT EXISTS sync_parts_dirty ON sync_parts (dirty) WHERE dirty = 1;
        CREATE TABLE IF NOT EXISTS sync_devices (id TEXT PRIMARY KEY NOT NULL, name TEXT, platform TEXT, app TEXT,
          last_seen INTEGER, left INTEGER NOT NULL DEFAULT 0, removed INTEGER NOT NULL DEFAULT 0, info_at INTEGER);
        CREATE TABLE IF NOT EXISTS sync_pending (type TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY (type, id));
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { return false }
        return scalarInt("SELECT count(*) FROM sync_state") != nil
    }

    private func close() {
        if let db { sqlite3_close_v2(db) }
        db = nil
    }

    /// Everything goes (Turn Off, Reset, removed): an empty database.
    func wipe() {
        transaction {
            for table in ["sync_state", "sync_seen", "sync_parts", "sync_devices", "sync_pending"] { exec("DELETE FROM \(table)") }
        }
    }

    private var depth = 0

    /// Runs `body` in one transaction (nested calls join the outer one).
    /// When it throws, everything it wrote is rolled back.
    func transaction<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        if depth == 0 { exec("BEGIN") }
        depth += 1
        do {
            let result = try body()
            depth -= 1
            if depth == 0 { exec("COMMIT") }
            return result
        } catch {
            depth -= 1
            if depth == 0 { exec("ROLLBACK") }
            throw error
        }
    }

    // MARK: - State

    func string(_ key: String) -> String? {
        withLock { scalarText("SELECT value FROM sync_state WHERE key = ?", [.text(key)]) }
    }

    func int(_ key: String) -> Int64? {
        string(key).flatMap { Int64($0) }
    }

    func set(_ key: String, _ value: String?) {
        withLock {
            if let value {
                run("INSERT INTO sync_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [.text(key), .text(value)])
            } else {
                run("DELETE FROM sync_state WHERE key = ?", [.text(key)])
            }
        }
    }

    func set(_ key: String, _ value: Int64?) {
        set(key, value.map { String($0) })
    }

    // MARK: - Seen

    struct Seen: Equatable {
        var seq: Int
        var snapshot: Int?
    }

    func seen(device: String, epoch: Int) -> Seen? {
        withLock {
            var result: Seen?
            query("SELECT seq, snapshot FROM sync_seen WHERE device = ? AND epoch = ?", [.text(device), .int(Int64(epoch))]) { statement in
                result = Seen(seq: Int(sqlite3_column_int64(statement, 0)),
                              snapshot: sqlite3_column_type(statement, 1) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 1)))
            }
            return result
        }
    }

    func allSeen(epoch: Int) -> [String: Int] {
        withLock {
            var result: [String: Int] = [:]
            query("SELECT device, seq FROM sync_seen WHERE epoch = ?", [.int(Int64(epoch))]) { statement in
                result[Self.text(statement, 0) ?? ""] = Int(sqlite3_column_int64(statement, 1))
            }
            return result
        }
    }

    func setSeen(device: String, epoch: Int, seq: Int, snapshot: Int? = nil) {
        withLock {
            run("""
                INSERT INTO sync_seen (device, epoch, seq, snapshot) VALUES (?, ?, ?, ?)
                ON CONFLICT(device, epoch) DO UPDATE SET seq = max(seq, excluded.seq), snapshot = coalesce(excluded.snapshot, snapshot)
                """, [.text(device), .int(Int64(epoch)), .int(Int64(seq)), snapshot.map { .int(Int64($0)) } ?? .null])
        }
    }

    func clearSeen() {
        withLock { run("DELETE FROM sync_seen", []) }
    }

    // MARK: - Parts

    struct Row: Equatable {
        var part: SyncPart
        var dirty: Bool
        var k: String?
    }

    func rows(type: String, id: String) -> [String: Row] {
        withLock {
            var result: [String: Row] = [:]
            query("SELECT part, u, d, v, dirty, k FROM sync_parts WHERE type = ? AND id = ?", [.text(type), .text(id)]) { statement in
                let (name, row) = Self.row(statement)
                result[name] = row
            }
            return result
        }
    }

    func entity(type: String, id: String) -> SyncEntity? {
        let rows = rows(type: type, id: id)
        guard !rows.isEmpty else { return nil }
        return SyncEntity(type: type, id: id, parts: rows.mapValues(\.part))
    }

    /// For change detection: per id, each part's `k`, `u` and whether the
    /// entity is deleted, without reading the values.
    struct Index {
        var k: [String: String?] = [:]
        var deleted = false
        var deletedStamp: Int64 = 0
    }

    func index(type: String) -> [String: Index] {
        withLock {
            var result: [String: Index] = [:]
            query("SELECT id, part, k, u FROM sync_parts WHERE type = ?", [.text(type)]) { statement in
                let id = Self.text(statement, 0) ?? ""
                let part = Self.text(statement, 1) ?? ""
                var entry = result[id] ?? Index()
                entry.k[part] = Self.text(statement, 2)
                if part == "deleted" {
                    entry.deleted = true
                    entry.deletedStamp = sqlite3_column_int64(statement, 3)
                }
                result[id] = entry
            }
            return result
        }
    }

    /// Every entity (a snapshot of everything this device knows).
    func allEntities() -> [SyncEntity] {
        withLock {
            var byKey: [String: SyncEntity] = [:]
            query("SELECT type, id, part, u, d, v FROM sync_parts ORDER BY type, id", []) { statement in
                let type = Self.text(statement, 0) ?? ""
                let id = Self.text(statement, 1) ?? ""
                let name = Self.text(statement, 2) ?? ""
                let part = SyncPart(u: sqlite3_column_int64(statement, 3), d: Self.text(statement, 4) ?? "",
                                    v: Self.text(statement, 5).flatMap { SyncJSON.parse(Data($0.utf8)) })
                let key = SyncMergeState.key(type, id)
                var entity = byKey[key] ?? SyncEntity(type: type, id: id, parts: [:])
                entity.parts[name] = part
                byKey[key] = entity
            }
            return byKey.keys.sorted().map { byKey[$0]! }
        }
    }

    func entities(type: String) -> [SyncEntity] {
        withLock {
            var byID: [String: SyncEntity] = [:]
            query("SELECT id, part, u, d, v FROM sync_parts WHERE type = ?", [.text(type)]) { statement in
                let id = Self.text(statement, 0) ?? ""
                let name = Self.text(statement, 1) ?? ""
                let part = SyncPart(u: sqlite3_column_int64(statement, 2), d: Self.text(statement, 3) ?? "",
                                    v: Self.text(statement, 4).flatMap { SyncJSON.parse(Data($0.utf8)) })
                var entity = byID[id] ?? SyncEntity(type: type, id: id, parts: [:])
                entity.parts[name] = part
                byID[id] = entity
            }
            return Array(byID.values)
        }
    }

    /// The dirty parts, as entities with only those parts.
    func dirtyEntities() -> [SyncEntity] {
        withLock {
            var byKey: [String: SyncEntity] = [:]
            query("SELECT type, id, part, u, d, v FROM sync_parts WHERE dirty = 1 ORDER BY type, id", []) { statement in
                let type = Self.text(statement, 0) ?? ""
                let id = Self.text(statement, 1) ?? ""
                let name = Self.text(statement, 2) ?? ""
                let part = SyncPart(u: sqlite3_column_int64(statement, 3), d: Self.text(statement, 4) ?? "",
                                    v: Self.text(statement, 5).flatMap { SyncJSON.parse(Data($0.utf8)) })
                let key = SyncMergeState.key(type, id)
                var entity = byKey[key] ?? SyncEntity(type: type, id: id, parts: [:])
                entity.parts[name] = part
                byKey[key] = entity
            }
            return byKey.keys.sorted().map { byKey[$0]! }
        }
    }

    /// Clears the dirty flag of parts still carrying the stamp that was
    /// written; a part edited since stays dirty.
    func clearDirty(_ entities: [SyncEntity]) {
        transaction {
            for entity in entities {
                for (name, part) in entity.parts {
                    run("UPDATE sync_parts SET dirty = 0 WHERE type = ? AND id = ? AND part = ? AND u = ? AND d = ?",
                        [.text(entity.type), .text(entity.id), .text(name), .int(part.u), .text(part.d)])
                }
            }
        }
    }

    func clearAllDirty() {
        withLock { run("UPDATE sync_parts SET dirty = 0 WHERE dirty = 1", []) }
    }

    var dirtyCount: Int {
        withLock { Int(scalarInt("SELECT count(*) FROM sync_parts WHERE dirty = 1") ?? 0) }
    }

    /// Writes a part as it is (a local write, or a remote winner).
    func put(type: String, id: String, name: String, part: SyncPart, dirty: Bool, k: String?) {
        withLock {
            run("""
                INSERT INTO sync_parts (type, id, part, u, d, v, dirty, k) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(type, id, part) DO UPDATE SET u = excluded.u, d = excluded.d, v = excluded.v, dirty = excluded.dirty, k = excluded.k
                """, [.text(type), .text(id), .text(name), .int(part.u), .text(part.d), part.v.map { .text($0.canonicalString) } ?? .null,
                      .int(dirty ? 1 : 0), k.map { .text($0) } ?? .null])
        }
    }

    func setK(type: String, id: String, name: String, k: String?) {
        withLock {
            run("UPDATE sync_parts SET k = ? WHERE type = ? AND id = ? AND part = ?", [k.map { .text($0) } ?? .null, .text(type), .text(id), .text(name)])
        }
    }

    func deleteParts(type: String, id: String, except keep: String? = nil) {
        withLock {
            if let keep {
                run("DELETE FROM sync_parts WHERE type = ? AND id = ? AND part != ?", [.text(type), .text(id), .text(keep)])
            } else {
                run("DELETE FROM sync_parts WHERE type = ? AND id = ?", [.text(type), .text(id)])
            }
        }
    }

    /// Merges entities from a file (or a local change set) in one
    /// transaction, with `then` (advancing `seen`) inside it. Changed
    /// entities are queued in `sync_pending` for the history. Returns them,
    /// and the stamps that won (for the clock).
    @discardableResult
    func merge(_ incoming: [SyncEntity], remote: Bool = true, then: (() -> Void)? = nil) -> (changed: [SyncEntity], stamps: [SyncPart]) {
        transaction {
            var changed: [SyncEntity] = []
            var stamps: [SyncPart] = []
            for entity in incoming {
                let existing = rows(type: entity.type, id: entity.id)
                let before = existing.mapValues(\.part)
                var merged = SyncEntity(type: entity.type, id: entity.id, parts: before)
                merged.merge(entity.parts)
                let names = Set(before.keys).union(merged.parts.keys).filter { before[$0] != merged.parts[$0] }
                if names.isEmpty { continue }
                for name in names {
                    if let part = merged.parts[name] {
                        put(type: entity.type, id: entity.id, name: name, part: part, dirty: !remote, k: nil)
                        stamps.append(part)
                    } else {
                        run("DELETE FROM sync_parts WHERE type = ? AND id = ? AND part = ?", [.text(entity.type), .text(entity.id), .text(name)])
                    }
                }
                if remote {
                    run("INSERT OR IGNORE INTO sync_pending (type, id) VALUES (?, ?)", [.text(entity.type), .text(entity.id)])
                }
                changed.append(merged)
            }
            then?()
            return (changed, stamps)
        }
    }

    // MARK: - Pending

    func pending() -> [(type: String, id: String)] {
        withLock {
            var result: [(String, String)] = []
            query("SELECT type, id FROM sync_pending", []) { statement in
                result.append((Self.text(statement, 0) ?? "", Self.text(statement, 1) ?? ""))
            }
            return result
        }
    }

    func addPending(type: String, id: String) {
        withLock { run("INSERT OR IGNORE INTO sync_pending (type, id) VALUES (?, ?)", [.text(type), .text(id)]) }
    }

    /// The history isn't the one the parts were applied to: none of them
    /// counts as applied (`k`), and all wait to be again. What's dirty
    /// stays dirty.
    func applyAgain() {
        transaction {
            exec("UPDATE sync_parts SET k = NULL WHERE type IN ('record', 'tag', 'collection', 'membership') AND part != 'deleted'")
            exec("INSERT OR IGNORE INTO sync_pending (type, id) SELECT DISTINCT type, id FROM sync_parts WHERE type IN ('record', 'tag', 'collection', 'membership')")
        }
    }

    func removePending(type: String, id: String) {
        withLock { run("DELETE FROM sync_pending WHERE type = ? AND id = ?", [.text(type), .text(id)]) }
    }

    // MARK: - Devices

    struct Device: Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var platform: String
        var app: String
        var lastSeen: Date?
        var left: Bool
        var removed: Bool
        var infoAt: Int64?
    }

    func devices() -> [Device] {
        withLock {
            var result: [Device] = []
            query("SELECT id, name, platform, app, last_seen, left, removed, info_at FROM sync_devices", []) { statement in
                result.append(Device(
                    id: Self.text(statement, 0) ?? "",
                    name: Self.text(statement, 1) ?? "",
                    platform: Self.text(statement, 2) ?? "",
                    app: Self.text(statement, 3) ?? "",
                    lastSeen: sqlite3_column_type(statement, 4) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(statement, 4)) / 1000),
                    left: sqlite3_column_int(statement, 5) != 0,
                    removed: sqlite3_column_int(statement, 6) != 0,
                    infoAt: sqlite3_column_type(statement, 7) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, 7)
                ))
            }
            return result
        }
    }

    func device(_ id: String) -> Device? { devices().first { $0.id == id } }

    func putDevice(_ device: Device) {
        withLock {
            run("""
                INSERT INTO sync_devices (id, name, platform, app, last_seen, left, removed, info_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, platform = excluded.platform, app = excluded.app,
                  last_seen = excluded.last_seen, left = excluded.left, removed = excluded.removed, info_at = excluded.info_at
                """, [.text(device.id), .text(device.name), .text(device.platform), .text(device.app),
                      device.lastSeen.map { .int(Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? .null,
                      .int(device.left ? 1 : 0), .int(device.removed ? 1 : 0), device.infoAt.map { .int($0) } ?? .null])
        }
    }

    func removeDevice(_ id: String) {
        withLock { run("DELETE FROM sync_devices WHERE id = ?", [.text(id)]) }
    }

    // MARK: - SQLite

    enum Value {
        case text(String)
        case int(Int64)
        case null
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func exec(_ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func prepare(_ sql: String, _ values: [Value]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, position, text, -1, Self.transient)
            case .int(let int): sqlite3_bind_int64(statement, position, int)
            case .null: sqlite3_bind_null(statement, position)
            }
        }
        return statement
    }

    @discardableResult
    private func run(_ sql: String, _ values: [Value]) -> Bool {
        guard let statement = prepare(sql, values) else { return false }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_DONE
    }

    private func query(_ sql: String, _ values: [Value], row: (OpaquePointer) -> Void) {
        guard let statement = prepare(sql, values) else { return }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
    }

    /// Goes up with every row written or deleted.
    var changeCount: Int64 { withLock { db.map(sqlite3_total_changes64) ?? 0 } }

    private func scalarInt(_ sql: String) -> Int64? {
        var result: Int64?
        query(sql, []) { result = sqlite3_column_int64($0, 0) }
        return result
    }

    private func scalarText(_ sql: String, _ values: [Value]) -> String? {
        var result: String?
        query(sql, values) { result = Self.text($0, 0) }
        return result
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    private static func row(_ statement: OpaquePointer) -> (String, Row) {
        let name = text(statement, 0) ?? ""
        let part = SyncPart(u: sqlite3_column_int64(statement, 1), d: text(statement, 2) ?? "",
                            v: text(statement, 3).flatMap { SyncJSON.parse(Data($0.utf8)) })
        return (name, Row(part: part, dirty: sqlite3_column_int(statement, 4) != 0, k: text(statement, 5)))
    }
}
