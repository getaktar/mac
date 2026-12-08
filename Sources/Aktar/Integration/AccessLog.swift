import Foundation

/// One line of `access-log.jsonl` (docs/api-tokens.md, "Access log").
struct AccessLogEntry: Codable, Equatable, Sendable, Identifiable {
    var at: Date
    var tokenId: String?
    var client: String?
    var method: String
    /// Never the query string: queries can hold file names and search terms.
    var path: String
    var status: Int
    var bytes: Int64

    /// Lines have no id of their own; the date and request are close
    /// enough for a list.
    var id: String { "\(at.timeIntervalSince1970)-\(method)-\(path)-\(status)" }

    /// `null` rather than a missing key for a request with no known token,
    /// so every app writes the same shape.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(at, forKey: .at)
        try container.encode(tokenId, forKey: .tokenId)
        try container.encode(client, forKey: .client)
        try container.encode(method, forKey: .method)
        try container.encode(path, forKey: .path)
        try container.encode(status, forKey: .status)
        try container.encode(bytes, forKey: .bytes)
    }
}

/// What each client of the local API did, one JSON object per line,
/// newest last. Written from the server's queue and read by Settings, so
/// every file access is under one lock; lines are small and the file is
/// capped, so doing the work inline is cheaper than another queue.
final class AccessLog: @unchecked Sendable {
    static let maxLines = 2000
    static let maxAge: TimeInterval = 30 * 24 * 60 * 60
    /// The file is trimmed every this many writes as well as on start.
    static let trimEvery = 200

    let fileURL: URL
    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var writesSinceTrim = 0
    private var enabled: Bool

    init(fileURL: URL, isEnabled: Bool = true, now: @escaping @Sendable () -> Date = { Date() }) {
        self.fileURL = fileURL
        self.enabled = isEnabled
        self.now = now
    }

    /// The log in Application Support/Aktar, next to destinations.json.
    static func defaultURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("access-log.jsonl")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    var isEnabled: Bool {
        lock.withLock { enabled }
    }

    /// Turning the log off deletes it: an access log the user said not to
    /// keep shouldn't linger on disk.
    func setEnabled(_ value: Bool) {
        lock.withLock {
            enabled = value
            if !value { try? FileManager.default.removeItem(at: fileURL) }
        }
    }

    /// Adds one line. `path` is cut at the query string here too, so no
    /// caller can write one by mistake.
    func record(tokenId: String?, client: String?, method: String, path: String, status: Int, bytes: Int64) {
        let cleanPath = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        let entry = AccessLogEntry(at: now(), tokenId: tokenId, client: client, method: method, path: cleanPath, status: status, bytes: bytes)
        guard var line = try? Self.encoder.encode(entry) else { return }
        line.append(0x0A)
        lock.withLock {
            guard enabled else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: line)
            } else {
                try? line.write(to: fileURL, options: .atomic)
            }
            writesSinceTrim += 1
            if writesSinceTrim >= Self.trimEvery { trimLocked() }
        }
    }

    /// Drops lines older than 30 days and all but the newest 2000.
    func trim() {
        lock.withLock { trimLocked() }
    }

    private func trimLocked() {
        writesSinceTrim = 0
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let cutoff = now().addingTimeInterval(-Self.maxAge)
        let lines = data.split(separator: 0x0A)
        var kept = lines.filter { line in
            guard let entry = try? Self.decoder.decode(AccessLogEntry.self, from: Data(line)) else { return false }
            return entry.at >= cutoff
        }
        if kept.count > Self.maxLines { kept = Array(kept.suffix(Self.maxLines)) }
        guard kept.count != lines.count else { return }
        var output = Data()
        for line in kept {
            output.append(contentsOf: line)
            output.append(0x0A)
        }
        try? output.write(to: fileURL, options: .atomic)
    }

    /// The newest `limit` entries, newest first.
    func latest(_ limit: Int = 200) -> [AccessLogEntry] {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL) else { return [] }
            return data.split(separator: 0x0A).suffix(limit).reversed().compactMap {
                try? Self.decoder.decode(AccessLogEntry.self, from: Data($0))
            }
        }
    }

    func clear() {
        lock.withLock {
            writesSinceTrim = 0
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    /// The file as it is now, for Export.
    func contents() -> Data {
        lock.withLock { (try? Data(contentsOf: fileURL)) ?? Data() }
    }
}
