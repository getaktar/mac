import Foundation
import Observation

// E2 and E3 (docs/aktar-edge.md): download limits, one-time links and
// private links longer than 7 days. What's here is shared by the upload
// pipeline, the Library and the local API, and needs no UI.

// MARK: - Download limits (E2)

enum EdgeLimits {
    static let prefix = "aktar-limited/"
    /// The Downloads choice: 1 (a one-time link) to 100.
    static let downloads = 1...100
    static let randomLength = 22

    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)

    /// 22 base62 characters from the secure generator. Bytes 248 and up
    /// are thrown away so every character is equally likely.
    static func randomPart(bytes: (Int) -> Data = EdgeKeys.randomBytes) -> String {
        var out: [UInt8] = []
        while out.count < randomLength {
            for byte in bytes(32) where byte < 248 && out.count < randomLength {
                out.append(alphabet[Int(byte) % 62])
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// `aktar-limited/<random>/<file name>`, with `/` in the name made `-`.
    static func key(random: String, filename: String) -> String {
        var name = filename.replacingOccurrences(of: "/", with: "-")
        if name.isEmpty { name = "file" }
        return prefix + random + "/" + name
    }

    static func newKey(filename: String) -> String {
        key(random: randomPart(), filename: filename)
    }

    static func isLimited(_ key: String) -> Bool {
        key.hasPrefix(prefix)
    }

    /// A limited key never gets a temporary (presigned) link: it would go
    /// straight to the bucket, around the download limit.
    static var noTemporaryLink: StorageError { .unknown(String(localized: "Download limit")) }

    /// `edge.url + "/" + the percent-encoded key` (each part between
    /// slashes as `encodeURIComponent` writes it).
    static func link(base: String, key: String) -> String {
        let path = key.split(separator: "/", omittingEmptySubsequences: false).map { EdgeJSON.encodeURIComponent(String($0)) }.joined(separator: "/")
        return EdgeSettings.trimmedBase(base) + "/" + path
    }

    /// A Downloads value from the local API or a prompt, nil when it isn't 1 to 100.
    static func downloads(from text: String?) -> Int? {
        guard let text, let value = Int(text.trimmingCharacters(in: .whitespaces)), downloads.contains(value) else { return nil }
        return value
    }
}

/// `PUT limits` / `GET limits`: how a limited key stands.
struct EdgeLimit: Equatable, Sendable {
    var key: String
    var max: Int
    var used: Int
    var remaining: Int
    var deleteFile: Bool
    var createdAt: Int?
    var doneAt: Int?

    init(key: String, max: Int, used: Int, remaining: Int? = nil, deleteFile: Bool = true, createdAt: Int? = nil, doneAt: Int? = nil) {
        self.key = key
        self.max = max
        self.used = used
        self.remaining = remaining ?? Swift.max(0, max - used)
        self.deleteFile = deleteFile
        self.createdAt = createdAt
        self.doneAt = doneAt
    }

    init?(_ object: [String: Any]) {
        guard let key = object["key"] as? String, let max = (object["max"] as? NSNumber)?.intValue else { return nil }
        let used = (object["used"] as? NSNumber)?.intValue ?? 0
        self.init(
            key: key,
            max: max,
            used: used,
            remaining: (object["remaining"] as? NSNumber)?.intValue,
            deleteFile: object["deleteFile"] as? Bool ?? true,
            createdAt: (object["createdAt"] as? NSNumber)?.intValue,
            doneAt: (object["doneAt"] as? NSNumber)?.intValue
        )
    }
}

extension EdgeClient {
    /// Registers (or changes) a limited key's limit.
    @discardableResult
    func putLimit(key: String, max: Int, deleteFile: Bool = true) async throws -> EdgeLimit {
        let object = try await send("PUT", "_aktar/v1/admin/limits", body: ["key": key, "max": max, "deleteFile": deleteFile])
        guard let object, let limit = EdgeLimit(object) else {
            throw EdgeError.unreachable(String(localized: "This address doesn\u{2019}t answer as Aktar Edge."))
        }
        return limit
    }

    /// The limit, nil when the Worker has none for the key.
    func limit(key: String) async throws -> EdgeLimit? {
        let object = try await send("GET", "_aktar/v1/admin/limits?key=\(Self.queryValue(key))", notFoundIsNil: true)
        return object.flatMap(EdgeLimit.init)
    }

    func deleteLimit(key: String) async throws {
        _ = try await send("DELETE", "_aktar/v1/admin/limits?key=\(Self.queryValue(key))")
    }

    /// `POST forget`: the Worker drops what it keeps about keys whose
    /// files are gone (counts, events, limit, share page settings,
    /// comments and reactions). Empty keys are left out and the rest sent
    /// 100 at a time; a Worker made before `forget` existed answers 404,
    /// which throws like any other failure (callers ignore it).
    func forget(keys: [String]) async throws {
        var seen = Set<String>()
        let keys = keys.filter { !$0.isEmpty && seen.insert($0).inserted }
        for start in stride(from: 0, to: keys.count, by: EdgeForget.batch) {
            let part = Array(keys[start..<min(start + EdgeForget.batch, keys.count)])
            _ = try await send("POST", "_aktar/v1/admin/forget", body: ["keys": part])
        }
    }

    /// `POST links/revoke`: a long private link stops working (410).
    func revokeLink(token: String) async throws {
        _ = try await send("POST", "_aktar/v1/admin/links/revoke", body: ["token": token])
    }

    static func queryValue(_ value: String) -> String {
        EdgeJSON.encodeURIComponent(value)
    }
}

// MARK: - Edge links made on this Mac

/// One entry of edge-links.json: a limited link or a long private link
/// made on this Mac for a history record. Not synced (v1).
struct EdgeLinkEntry: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case limit
        case signed
    }

    var recordId: UUID
    var kind: Kind
    var key: String
    var token: String?
    var url: String
    var max: Int?
    /// Unix seconds.
    var expires: Int?
    var createdAt: Date
    /// So the right Worker is asked even if the record moves.
    var destinationId: UUID?

    var id: String { url }

    init(recordId: UUID, kind: Kind, key: String, token: String? = nil, url: String, max: Int? = nil, expires: Int? = nil, createdAt: Date = .now, destinationId: UUID? = nil) {
        self.recordId = recordId
        self.kind = kind
        self.key = key
        self.token = token
        self.url = url
        self.max = max
        self.expires = expires
        self.createdAt = createdAt
        self.destinationId = destinationId
    }

    var expiresAt: Date? { expires.map { Date(timeIntervalSince1970: TimeInterval($0)) } }

    func isExpired(now: Date = .now) -> Bool {
        guard let expires else { return false }
        return Int(now.timeIntervalSince1970) > expires
    }

    /// Whether its row in the details offers Copy: only while the link
    /// still works, so not for a limited link that's used up or closed
    /// (`limitOpen` false; nil while its state isn't known) or a private
    /// link past its date. The row itself stays.
    func offersCopy(limitOpen: Bool?, now: Date = .now) -> Bool {
        switch kind {
        case .limit: limitOpen ?? true
        case .signed: !isExpired(now: now)
        }
    }
}

/// edge-links.json next to destinations.json. Entries of an unknown kind
/// or shape are skipped, not fatal.
@MainActor
@Observable
final class EdgeLinkStore {
    static let shared = EdgeLinkStore()

    private(set) var entries: [EdgeLinkEntry] = []
    @ObservationIgnored private let fileURL: URL?

    init(fileURL: URL? = EdgeLinkStore.defaultURL) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL) {
            entries = Self.decode(data)
        }
    }

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar", isDirectory: true)
            .appendingPathComponent("edge-links.json")
    }

    static func decode(_ data: Data) -> [EdgeLinkEntry] {
        guard let items = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return items.compactMap { item in
            guard let itemData = try? JSONSerialization.data(withJSONObject: item) else { return nil }
            return try? decoder.decode(EdgeLinkEntry.self, from: itemData)
        }
    }

    static func encode(_ entries: [EdgeLinkEntry]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(entries)
    }

    func links(for recordID: UUID) -> [EdgeLinkEntry] {
        entries.filter { $0.recordId == recordID }.sorted { $0.createdAt > $1.createdAt }
    }

    func add(_ entry: EdgeLinkEntry) {
        entries.removeAll { $0.url == entry.url }
        entries.append(entry)
        save()
    }

    func remove(_ entry: EdgeLinkEntry) {
        entries.removeAll { $0.url == entry.url }
        save()
    }

    func removeAll(recordID: UUID) {
        let before = entries.count
        entries.removeAll { $0.recordId == recordID }
        if entries.count != before { save() }
    }

    /// The record a limited key belongs to (E1 events for a Limited Link copy).
    func recordID(forKey key: String) -> UUID? {
        entries.first { $0.kind == .limit && $0.key == key }?.recordId
    }

    private func save() {
        guard let fileURL, let data = Self.encode(entries) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Making and closing them

/// The steps of E2 and E3 with the storage calls handed in, so the Library,
/// the upload pipeline, the local API and the tests share them.
struct EdgeLinkMaker: Sendable {
    let edge: EdgeSettings
    let edgeKey: String
    var session: URLSession = EdgeClient.defaultSession

    var client: EdgeClient { EdgeClient(base: edge.url, edgeKey: edgeKey, session: session) }

    enum MakerError: LocalizedError, Equatable {
        case noEdge
        case encrypted

        var errorDescription: String? {
            switch self {
            case .noEdge: String(localized: "This destination has no Aktar Edge.")
            case .encrypted: String(localized: "Download limits don\u{2019}t work with encrypted uploads.")
            }
        }
    }

    /// After a file went up to a limited key: `PUT limits`. When that
    /// fails the file is deleted again (`deleteUpload`) and the error
    /// thrown, so a link without a limit is never handed out.
    func register(uploadedKey key: String, max: Int, deleteUpload: @Sendable (String) async throws -> Void) async throws -> String {
        do {
            try await client.putLimit(key: key, max: max, deleteFile: true)
        } catch {
            try? await deleteUpload(key)
            throw error
        }
        return EdgeLimits.link(base: edge.url, key: key)
    }

    /// Limited Link: a server-side copy of `sourceKey` at a new limited
    /// key, registered. A failed registration deletes the copy.
    func limitedCopy(
        of sourceKey: String,
        filename: String,
        max: Int,
        recordID: UUID,
        destinationID: UUID,
        copy: @Sendable (String, String) async throws -> Void,
        delete: @Sendable (String) async throws -> Void
    ) async throws -> EdgeLinkEntry {
        let key = EdgeLimits.newKey(filename: filename)
        try await copy(sourceKey, key)
        let url = try await register(uploadedKey: key, max: max, deleteUpload: delete)
        return EdgeLinkEntry(recordId: recordID, kind: .limit, key: key, url: url, max: max, destinationId: destinationID)
    }

    /// Close: a limit's `DELETE limits` and its copy deleted (not the
    /// record's own file, unless the record is that limited upload:
    /// `deleteFile`), a long link's `POST links/revoke`.
    func close(_ entry: EdgeLinkEntry, deleteFile: Bool, delete: @Sendable (String) async throws -> Void) async throws {
        switch entry.kind {
        case .limit:
            try await client.deleteLimit(key: entry.key)
            if deleteFile, EdgeLimits.isLimited(entry.key) {
                try await delete(entry.key)
                // The copy is gone: the Worker forgets it, best effort.
                try? await client.forget(keys: [entry.key])
            }
        case .signed:
            guard let token = entry.token else { return }
            try await client.revokeLink(token: token)
        }
    }
}

// MARK: - Forgetting a deleted record

/// What the Worker forgets when a record's file is deleted
/// (docs/aktar-edge.md, E2 "In the apps").
enum EdgeForget {
    /// `POST forget` takes at most this many keys.
    static let batch = 100

    /// The record's key, its share page's key (when the page went with
    /// it) and the keys of its Limited Link copies.
    static func keys(recordKey: String, pageKey: String?, copies: [EdgeLinkEntry]) -> [String] {
        var keys = [recordKey]
        if let pageKey, !pageKey.isEmpty { keys.append(pageKey) }
        keys += limitedCopies(copies, recordKey: recordKey).map(\.key)
        return keys
    }

    /// The record's Limited Link copies: limited keys other than its own.
    static func limitedCopies(_ entries: [EdgeLinkEntry], recordKey: String) -> [EdgeLinkEntry] {
        entries.filter { $0.kind == .limit && $0.key != recordKey && EdgeLimits.isLimited($0.key) }
    }
}

extension EdgeLinkMaker {
    /// After a record's file was deleted: its Limited Link copies are
    /// closed (`DELETE limits`, the copy deleted from the bucket) and the
    /// Worker forgets the record's key, its page's and the copies'. Best
    /// effort: nothing here throws, and a 404 from an older Worker is
    /// ignored like any other failure.
    func forgetDeleted(recordKey: String, pageKey: String?, entries: [EdgeLinkEntry], delete: @Sendable (String) async throws -> Void) async {
        for copy in EdgeForget.limitedCopies(entries, recordKey: recordKey) {
            try? await client.deleteLimit(key: copy.key)
            try? await delete(copy.key)
        }
        try? await client.forget(keys: EdgeForget.keys(recordKey: recordKey, pageKey: pageKey, copies: entries))
    }

    /// A record moved to the Trash: its Limited Link copies are closed the
    /// way Close does it (`DELETE limits`, the copy deleted from the bucket,
    /// `forget` for the copy's key), so a file thrown away can't still be
    /// downloaded through one. The record's own key and counts stay (it can
    /// be restored). Best effort: nothing here throws.
    func closeCopies(recordKey: String, entries: [EdgeLinkEntry], delete: @Sendable (String) async throws -> Void) async {
        let copies = EdgeForget.limitedCopies(entries, recordKey: recordKey)
        guard !copies.isEmpty else { return }
        for copy in copies {
            try? await client.deleteLimit(key: copy.key)
            try? await delete(copy.key)
        }
        try? await client.forget(keys: copies.map(\.key))
    }
}

extension EdgeLimit {
    /// Whether a limited key is used up, from its `GET limits` answer: no
    /// limit any more (used up and gone, or closed) or nothing left.
    static func isUsedUp(_ limit: EdgeLimit?) -> Bool {
        guard let limit else { return true }
        return limit.remaining <= 0 || limit.doneAt != nil
    }
}

/// The link row of a record uploaded with a Download Limit (`edgeLimit`):
/// "Used up" without Copy, QR code or Open once its limit is used up, and
/// the usual row while that isn't known (`usedUp` nil).
enum EdgeOwnLimitRow {
    static func showsUsedUp(edgeLimit: Int?, usedUp: Bool?) -> Bool {
        edgeLimit != nil && usedUp == true
    }
}

/// What the details found out from `GET limits` about records uploaded with
/// a Download Limit, so the details (link row, toolbar, more menu, preview),
/// the zoomed preview, the context menu and Command-C agree: once the own
/// link is used up, none of them copy, share, show or open it. Not known
/// (never asked, or no answer) keeps today's actions.
@MainActor
@Observable
final class EdgeOwnLimitState {
    static let shared = EdgeOwnLimitState()

    private(set) var usedUp: [UUID: Bool] = [:]

    func set(_ value: Bool, for id: UUID) {
        usedUp[id] = value
    }

    /// Whether the record's own link is known to be used up.
    func isUsedUp(_ record: UploadRecord) -> Bool {
        EdgeOwnLimitRow.showsUsedUp(edgeLimit: record.edgeLimit, usedUp: usedUp[record.id])
    }

    /// What bulk Copy URLs / Copy Markdown copy: the records whose own link
    /// isn't known to be used up.
    func copyable(_ records: [UploadRecord]) -> [UploadRecord] {
        records.filter { !isUsedUp($0) }
    }
}

extension UploadRecord {
    /// Uploaded with a download limit (E2): its key is a limited key.
    var isEdgeLimited: Bool { edgeLimit != nil || EdgeLimits.isLimited(objectKey) }

    /// The public URL to load the file from inside Aktar (previews,
    /// thumbnails): nil for a limited upload, where each load would use
    /// up one of its downloads.
    var loadableURL: URL? { isEdgeLimited ? nil : publicURL }
}

/// Aktar's own reads of an upload (docs/aktar-edge.md, "The owner's own
/// clicks count too"): previews, the viewer, the transcript player and
/// Combine. With Aktar Edge they never load the public link, which goes
/// through the Worker and would count a view or a download (and make a
/// `first_view` event): they read the bucket directly with a presigned
/// request. Without Edge the public link is used as before.
enum EdgeOwnReads {
    enum Source: Equatable {
        /// A presigned request to the bucket itself.
        case bucket
        /// The upload's own link (nil: nothing to load).
        case link(URL?)
    }

    /// Whether Aktar reads `destination`'s files from the bucket.
    static func readsBucket(_ destination: DestinationConfig?) -> Bool {
        guard let destination else { return false }
        return destination.edge != nil && destination.kind == .s3
    }

    /// Where an upload with `loadableURL` on `destination` is read from.
    /// A limited upload is read from the bucket too: that doesn't use up
    /// one of its downloads.
    static func source(loadableURL: URL?, destination: DestinationConfig?) -> Source {
        readsBucket(destination) ? .bucket : .link(loadableURL)
    }
}

// MARK: - Local API

/// The checks of the local API's E2 routes (docs/aktar-edge.md, "Local
/// API and CLI"), apart from the router so they can be tested.
enum EdgeLocalAPI {
    static let noEdge = "This destination has no Aktar Edge."
    static let badDownloads = "downloads must be a whole number from 1 to 100."
    static let encrypted = "Download limits don't work with encrypted uploads."
    static let combined = "The downloads query parameter can't be combined with expires, prefix or short=1."
    static let limitedKey = "A key with a download limit never gets a temporary link."
    static let noSharePage = "A file with a download limit never gets a share page."

    /// `POST /v1/uploads/{id}/share-page` (and `ensureSharePage`): never
    /// for a limited upload, whose page would show the file to every
    /// visitor.
    static func sharePageProblem(objectKey: String, edgeLimit: Int?) -> String? {
        edgeLimit != nil || EdgeLimits.isLimited(objectKey) ? noSharePage : nil
    }

    /// `POST /v1/destinations/{id}/links`: refused for a limited key, both
    /// presigned and long links (E2: either would go around the limit).
    static func linkProblem(key: String) -> String? {
        EdgeLimits.isLimited(key) ? limitedKey : nil
    }

    enum Check: Equatable {
        /// No `downloads`: a normal upload.
        case none
        case limit(Int)
        case problem(String)
    }

    /// `POST /v1/uploads?downloads=<1-100>`.
    static func uploadLimit(query: [String: String], hasEdge: Bool, encrypts: Bool) -> Check {
        guard let raw = query["downloads"] else { return .none }
        guard let downloads = EdgeLimits.downloads(from: raw) else { return .problem(badDownloads) }
        guard hasEdge else { return .problem(noEdge) }
        guard !encrypts else { return .problem(encrypted) }
        let expires = query["expires"].flatMap { $0.isEmpty ? nil : $0 }
        if (expires != nil && expires != "0") || query["prefix"] != nil || query["short"] == "1" { return .problem(combined) }
        return .limit(downloads)
    }

    /// `POST /v1/uploads/{id}/limited-link {"downloads": n}`; left out is 1.
    static func limitedLinkDownloads(body: Data) -> Int? {
        if body.isEmpty { return 1 }
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
        guard let value = object["downloads"] else { return 1 }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue == number.doubleValue.rounded(), EdgeLimits.downloads.contains(number.intValue) else { return nil }
        return number.intValue
    }
}
