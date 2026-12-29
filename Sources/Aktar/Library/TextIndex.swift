import Foundation
import SQLite3

/// The text found in uploaded images (docs/library.md, part 5), in its own
/// SQLite file through the C API: SwiftData has no full-text search. Keyed
/// by the record's UUID; FTS5 with the `trigram` tokenizer over the folded
/// text (substring matches, also for languages without spaces), as an
/// external-content table kept in step by triggers. Folding is done here,
/// not by the tokenizer (macOS 14's SQLite is older than trigram's
/// `remove_diacritics`).
///
/// It's a cache: a missing or unreadable file is made again, empty. The
/// text never leaves this Mac and is never sync data.
final class TextIndex: @unchecked Sendable {
    enum Status: String, Sendable {
        case pending, done, none, failed, skipped
    }

    struct Row: Equatable, Sendable {
        var uploadID: UUID
        var status: Status
        var text: String?
        var engine: String?
        var indexedAt: Date?
        var attempts: Int
    }

    /// At most this much text is kept per image, cut at a line.
    static let maxTextLength = 32_000

    private var db: OpaquePointer?
    private let lock = NSLock()
    let url: URL

    static var defaultURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Aktar", isDirectory: true).appendingPathComponent("TextIndex.sqlite")
    }

    init(url: URL = TextIndex.defaultURL) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !open() {
            // Unreadable: start over.
            close()
            Self.removeFiles(at: url)
            _ = open()
        }
    }

    deinit { close() }

    private static func removeFiles(at url: URL) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + suffix))
        }
    }

    private func open() -> Bool {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return false }
        let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS texts (upload_id TEXT PRIMARY KEY, status TEXT NOT NULL,
          text TEXT, folded TEXT, engine TEXT, indexed_at INTEGER, attempts INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX IF NOT EXISTS texts_status ON texts (status, engine);
        CREATE VIRTUAL TABLE IF NOT EXISTS texts_fts USING fts5(folded, content='texts', content_rowid='rowid', tokenize='trigram');
        CREATE TRIGGER IF NOT EXISTS texts_ai AFTER INSERT ON texts BEGIN
          INSERT INTO texts_fts(rowid, folded) VALUES (new.rowid, new.folded);
        END;
        CREATE TRIGGER IF NOT EXISTS texts_ad AFTER DELETE ON texts BEGIN
          INSERT INTO texts_fts(texts_fts, rowid, folded) VALUES ('delete', old.rowid, old.folded);
        END;
        CREATE TRIGGER IF NOT EXISTS texts_au AFTER UPDATE ON texts BEGIN
          INSERT INTO texts_fts(texts_fts, rowid, folded) VALUES ('delete', old.rowid, old.folded);
          INSERT INTO texts_fts(rowid, folded) VALUES (new.rowid, new.folded);
        END;
        """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK else { return false }
        // A quick read proves the file is a database.
        return scalarInt("SELECT count(*) FROM texts") != nil
    }

    private func close() {
        if let db { sqlite3_close_v2(db) }
        db = nil
    }

    // MARK: - Writing

    /// Queues uploads to be read (status `pending`). Ones already in the
    /// index are left alone unless `requeue`.
    func enqueue(_ ids: [UUID], requeue: Bool = false) {
        withLock {
            exec("BEGIN")
            let sql = requeue
                ? "INSERT INTO texts (upload_id, status, attempts) VALUES (?, 'pending', 0) ON CONFLICT(upload_id) DO UPDATE SET status='pending', text=NULL, folded=NULL, engine=NULL, indexed_at=NULL, attempts=0"
                : "INSERT INTO texts (upload_id, status, attempts) VALUES (?, 'pending', 0) ON CONFLICT(upload_id) DO NOTHING"
            for id in ids { run(sql, [.text(id.uuidString)]) }
            exec("COMMIT")
        }
    }

    /// The text read from an image (empty: none found).
    func store(_ id: UUID, text: String, engine: String, now: Date = .now) {
        let kept = Self.cut(text)
        let status: Status = kept.isEmpty ? .none : .done
        withLock {
            run("""
                INSERT INTO texts (upload_id, status, text, folded, engine, indexed_at, attempts) VALUES (?, ?, ?, ?, ?, ?, 0)
                ON CONFLICT(upload_id) DO UPDATE SET status=excluded.status, text=excluded.text, folded=excluded.folded,
                  engine=excluded.engine, indexed_at=excluded.indexed_at
                """, [.text(id.uuidString), .text(status.rawValue), kept.isEmpty ? .null : .text(kept),
                      kept.isEmpty ? .null : .text(LibraryFolding.fold(kept)), .text(engine), .int(Int64(now.timeIntervalSince1970))])
        }
    }

    /// A read that failed: retried once (on the next launch), then `failed`.
    func recordFailure(_ id: UUID) {
        withLock {
            run("UPDATE texts SET attempts = attempts + 1, status = CASE WHEN attempts + 1 >= 2 THEN 'failed' ELSE status END WHERE upload_id = ?", [.text(id.uuidString)])
        }
    }

    func setStatus(_ id: UUID, _ status: Status) {
        withLock {
            run("INSERT INTO texts (upload_id, status) VALUES (?, ?) ON CONFLICT(upload_id) DO UPDATE SET status=excluded.status",
                [.text(id.uuidString), .text(status.rawValue)])
        }
    }

    func delete(_ id: UUID) {
        withLock { run("DELETE FROM texts WHERE upload_id = ?", [.text(id.uuidString)]) }
    }

    /// A video's transcript (docs/local-transcripts.md) is kept in the same
    /// table with this engine, so the Library search finds what was said.
    /// The image text controls (counts, Clear Index, Rebuild) leave it.
    static let speechEngine = "speech"

    /// Removes a transcript's text, leaving image text alone.
    func deleteTranscript(_ id: UUID) {
        withLock { run("DELETE FROM texts WHERE upload_id = ? AND engine = ?", [.text(id.uuidString), .text(Self.speechEngine)]) }
    }

    /// Clear Index: the text read from images (transcripts stay; they go
    /// with Remove Captions or their upload).
    func clear() {
        withLock {
            exec("DELETE FROM texts WHERE engine IS NOT '\(Self.speechEngine)'")
            exec("INSERT INTO texts_fts(texts_fts) VALUES ('rebuild')")
        }
    }

    // MARK: - Reading

    func row(_ id: UUID) -> Row? {
        withLock {
            query("SELECT upload_id, status, text, engine, indexed_at, attempts FROM texts WHERE upload_id = ?", [.text(id.uuidString)]).first.flatMap(Self.row)
        }
    }

    /// The queue: pending rows, oldest first.
    func pending(limit: Int = 50) -> [UUID] {
        withLock {
            query("SELECT upload_id FROM texts WHERE status = 'pending' ORDER BY rowid LIMIT ?", [.int(Int64(limit))])
                .compactMap { ($0[0] as? String).flatMap(UUID.init(uuidString:)) }
        }
    }

    func count(_ statuses: [Status]) -> Int {
        let list = statuses.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return withLock { scalarInt("SELECT count(*) FROM texts WHERE status IN (\(list)) AND engine IS NOT '\(Self.speechEngine)'") ?? 0 }
    }

    /// Every id in the index, whatever its status.
    func allIDs() -> Set<UUID> {
        withLock {
            Set(query("SELECT upload_id FROM texts", []).compactMap { ($0[0] as? String).flatMap(UUID.init(uuidString:)) })
        }
    }

    /// Uploads whose image text contains `word` (folded), with FTS5 `MATCH`
    /// for 3 characters or more, `instr` for shorter.
    func search(word raw: String) -> Set<UUID> {
        let word = LibraryFolding.fold(raw)
        guard !word.isEmpty else { return [] }
        return withLock {
            let rows: [[Any?]]
            if word.count >= 3 {
                let match = "\"" + word.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                rows = query("SELECT t.upload_id FROM texts_fts JOIN texts t ON t.rowid = texts_fts.rowid WHERE texts_fts MATCH ?", [.text(match)])
            } else {
                rows = query("SELECT upload_id FROM texts WHERE status = 'done' AND instr(folded, ?) > 0", [.text(word)])
            }
            return Set(rows.compactMap { ($0[0] as? String).flatMap(UUID.init(uuidString:)) })
        }
    }

    /// Per word, the uploads whose text has it, and those with any text:
    /// what the in-memory search merges in.
    func matches(words: [String], needsWithText: Bool) -> LibraryTextMatches {
        var result = LibraryTextMatches()
        for word in Set(words) { result.byWord[word] = search(word: word) }
        if needsWithText {
            result.withText = withLock {
                Set(query("SELECT upload_id FROM texts WHERE status = 'done'", []).compactMap { ($0[0] as? String).flatMap(UUID.init(uuidString:)) })
            }
        }
        return result
    }

    func text(_ id: UUID) -> String? { row(id)?.text }

    // MARK: - Helpers

    /// At most 32,000 characters, cut at a line.
    static func cut(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > maxTextLength else { return text }
        let prefix = text.prefix(maxTextLength)
        if let lastNewline = prefix.lastIndex(of: "\n") { return String(prefix[..<lastNewline]) }
        return String(prefix)
    }

    private enum Value {
        case text(String)
        case int(Int64)
        case null
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func prepare(_ sql: String, _ values: [Value]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .text(let string): sqlite3_bind_text(statement, position, string, -1, Self.transient)
            case .int(let number): sqlite3_bind_int64(statement, position, number)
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

    private func query(_ sql: String, _ values: [Value]) -> [[Any?]] {
        guard let statement = prepare(sql, values) else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [[Any?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [Any?] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.append(sqlite3_column_int64(statement, column))
                case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(statement, column)))
                default: row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }

    private func scalarInt(_ sql: String) -> Int? {
        guard let statement = prepare(sql, []) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private static func row(_ values: [Any?]) -> Row? {
        guard let id = (values[0] as? String).flatMap(UUID.init(uuidString:)),
              let status = (values[1] as? String).flatMap(Status.init(rawValue:)) else { return nil }
        return Row(
            uploadID: id,
            status: status,
            text: values[2] as? String,
            engine: values[3] as? String,
            indexedAt: (values[4] as? Int64).map { Date(timeIntervalSince1970: TimeInterval($0)) },
            attempts: Int(values[5] as? Int64 ?? 0)
        )
    }
}

/// Which uploads the text index reads (docs/library.md, "What is
/// indexed"): images only, at most 40 MB, not encrypted, not in the trash.
enum TextIndexEligibility {
    static let maxBytes: Int64 = 40 * 1024 * 1024

    static let imageTypes: Set<String> = [
        "image/png", "image/jpeg", "image/jpg", "image/heic", "image/heif", "image/webp",
        "image/tiff", "image/bmp", "image/x-ms-bmp", "image/gif", "image/avif",
    ]
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "webp", "tif", "tiff", "bmp", "gif", "avif"]

    static func isImage(mimeType: String, filename: String) -> Bool {
        let type = SharePages.bareType(mimeType).lowercased()
        if imageTypes.contains(type) { return true }
        if type == "application/octet-stream" || type.isEmpty {
            return imageExtensions.contains((filename as NSString).pathExtension.lowercased())
        }
        return false
    }

    static func isIndexable(mimeType: String, filename: String, byteSize: Int64, isEncrypted: Bool, isTrashed: Bool) -> Bool {
        !isEncrypted && !isTrashed && byteSize <= maxBytes && isImage(mimeType: mimeType, filename: filename)
    }
}

/// When the queue waits (docs/library.md, "The queue").
enum TextIndexThrottle {
    enum Reason: Equatable {
        case off, lowPower, thermal, lowBattery

        var label: String {
            switch self {
            case .off: String(localized: "Off")
            case .lowPower: String(localized: "Paused while Low Power Mode is on.")
            case .thermal: String(localized: "Paused while this Mac is hot.")
            case .lowBattery: String(localized: "Paused while the battery is below 20%.")
            }
        }
    }

    static func reason(enabled: Bool, lowPower: Bool, thermal: ProcessInfo.ThermalState, onBattery: Bool, batteryPercent: Int?) -> Reason? {
        if !enabled { return .off }
        if lowPower { return .lowPower }
        if thermal == .serious || thermal == .critical { return .thermal }
        if onBattery, let batteryPercent, batteryPercent < 20 { return .lowBattery }
        return nil
    }
}
