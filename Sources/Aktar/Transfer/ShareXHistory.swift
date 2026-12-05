import Foundation
import SQLite3
import UniformTypeIdentifiers

/// ShareX's upload history on the Mac (docs/custom-uploaders.md, "ShareX
/// history on the Mac", and sharex-import.md, "History"): `History.db`
/// (SQLite, ShareX 18+) or `History.json`, picked or inside a `.sxb`. Only
/// entries whose link belongs to an imported destination become history
/// records; nothing is uploaded or checked online.
enum ShareXHistory {
    struct Entry: Equatable {
        var fileName: String
        var date: Date?
        var url: String
        var thumbnailURL: String?
        var deletionURL: String?
        /// ShareX's name for the uploader, such as "Custom uploader: x".
        var host: String
    }

    struct Match: Equatable {
        var entry: Entry
        var destinationID: UUID
        var key: String
    }

    enum Failure: LocalizedError, Equatable {
        case unreadable

        var errorDescription: String? {
            String(localized: "This isn\u{2019}t ShareX\u{2019}s History.db, History.json or a ShareX backup (.sxb) with a history.")
        }
    }

    /// History.db can be large; a backup with more isn't read.
    static let maxBytes = 512 * 1024 * 1024

    // MARK: - Reading

    /// A picked History.db, History.json or `.sxb`.
    static func read(fileAt url: URL) throws -> [Entry] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {
            if let db = try? ZipReader.file(named: "History.db", in: data, maxBytes: maxBytes) {
                return try sqlite(db, wal: try? ZipReader.file(named: "History.db-wal", in: data, maxBytes: maxBytes))
            }
            if let json = try? ZipReader.file(named: "History.json", in: data, maxBytes: maxBytes) {
                return try self.json(json)
            }
            throw Failure.unreadable
        }
        guard data.count <= maxBytes else { throw Failure.unreadable }
        if data.starts(with: Array("SQLite format 3".utf8)) {
            // ShareX may be running: its -wal holds the newest entries.
            let wal = try? Data(contentsOf: URL(fileURLWithPath: url.path + "-wal"), options: .mappedIfSafe)
            return try sqlite(data, wal: wal)
        }
        return try json(data)
    }

    /// History.json: an array, possibly written without its brackets.
    static func json(_ data: Data) throws -> [Entry] {
        var text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if !text.hasPrefix("[") {
            while text.hasSuffix(",") { text.removeLast() }
            text = "[" + text + "]"
        }
        guard let array = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [[String: Any]] else {
            throw Failure.unreadable
        }
        return array.compactMap { item in
            func value(_ key: String) -> String? {
                (item[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
            }
            guard let url = value("URL") else { return nil }
            return Entry(
                fileName: value("FileName") ?? URL(string: url)?.lastPathComponent ?? "",
                date: value("DateTime").flatMap(parseDate),
                url: url,
                thumbnailURL: value("ThumbnailURL"),
                deletionURL: value("DeletionURL"),
                host: value("Host") ?? ""
            )
        }
    }

    /// History.db, copied (with its -wal) to a temporary folder and opened
    /// read-only there.
    static func sqlite(_ data: Data, wal: Data?) throws -> [Entry] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ShareXHistory-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("History.db")
        try data.write(to: file)
        if let wal { try wal.write(to: folder.appendingPathComponent("History.db-wal")) }

        var db: OpaquePointer?
        // Read-write on the copy, so SQLite can fold the -wal in.
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw Failure.unreadable
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        let sql = "SELECT FileName, DateTime, Host, URL, ThumbnailURL, DeletionURL FROM History"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw Failure.unreadable }
        defer { sqlite3_finalize(statement) }
        func text(_ column: Int32) -> String? {
            guard let pointer = sqlite3_column_text(statement, column) else { return nil }
            let string = String(cString: pointer)
            return string.isEmpty ? nil : string
        }
        var entries: [Entry] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let url = text(3) else { continue }
            entries.append(Entry(
                fileName: text(0) ?? URL(string: url)?.lastPathComponent ?? "",
                date: text(1).flatMap(parseDate),
                url: url,
                thumbnailURL: text(4),
                deletionURL: text(5),
                host: text(2) ?? ""
            ))
        }
        return entries
    }

    /// .NET's round-trip "o" format, with or without fractions and offset.
    static func parseDate(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: string) { return date }
        // Seven fraction digits (.NET) are more than the formatter takes.
        if let dot = string.firstIndex(of: ".") {
            var rest = string[string.index(after: dot)...]
            let digits = rest.prefix { $0.isNumber }
            rest = rest.dropFirst(digits.count)
            let trimmed = String(string[..<dot]) + "." + digits.prefix(3) + rest
            if let date = fractional.date(from: trimmed) { return date }
            let local = DateFormatter()
            local.locale = Locale(identifier: "en_US_POSIX")
            local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
            return local.date(from: String(trimmed.prefix(23)))
        }
        // No offset: this Mac's time zone, as ShareX wrote local time.
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return local.date(from: String(string.prefix(19)))
    }

    // MARK: - Matching

    /// Entries under a destination's public base URL (ShareX's
    /// TryGetObjectKey), or, for a custom uploader, with its link host and
    /// ShareX uploader name. The first matching destination wins.
    static func match(_ entries: [Entry], destinations: [DestinationConfig]) -> (matches: [Match], skipped: Int) {
        var matches: [Match] = []
        var skipped = 0
        for entry in entries {
            guard let url = URLComponents(string: entry.url), url.host != nil else { skipped += 1; continue }
            var found: Match?
            for destination in destinations {
                if destination.kind == .http {
                    if let key = customUploaderKey(entry, url: url, destination: destination) {
                        found = Match(entry: entry, destinationID: destination.id, key: key)
                    }
                } else if let key = objectKey(url, base: destination.publicBaseURL) {
                    found = Match(entry: entry, destinationID: destination.id, key: key)
                }
                if found != nil { break }
            }
            if let found { matches.append(found) } else { skipped += 1 }
        }
        return (matches, skipped)
    }

    /// The rest of the path below `base`, percent-decoded: same scheme,
    /// host and port, and the path starts with the base path + "/".
    static func objectKey(_ url: URLComponents, base: String) -> String? {
        guard let base = URLComponents(string: base), let host = base.host, !host.isEmpty else { return nil }
        guard url.scheme?.lowercased() == base.scheme?.lowercased(),
              url.host?.lowercased() == host.lowercased(),
              url.port == base.port else { return nil }
        var basePath = base.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let path = url.percentEncodedPath
        guard path.hasPrefix(basePath + "/") else { return nil }
        let key = String(path.dropFirst(basePath.count + 1)).removingPercentEncoding ?? ""
        return key.isEmpty ? nil : key
    }

    /// A custom uploader has no base URL: an entry is its own when ShareX
    /// names the uploader as the one imported ("Custom uploader: <name>")
    /// or the link is on the request URL's host. The key is the link path.
    static func customUploaderKey(_ entry: Entry, url: URLComponents, destination: DestinationConfig) -> String? {
        let name = destination.name.hasPrefix("ShareX: ") ? String(destination.name.dropFirst("ShareX: ".count)) : destination.name
        let endpointHost = URLComponents(string: destination.endpoint)?.host?.lowercased()
        let byName = !name.isEmpty && entry.host.lowercased().hasSuffix(": " + name.lowercased())
        let byHost = endpointHost != nil && url.host?.lowercased() == endpointHost
        guard byName || byHost else { return nil }
        let path = (url.percentEncodedPath.removingPercentEncoding ?? url.percentEncodedPath).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return path.isEmpty ? (url.host ?? "") : path
    }
}
