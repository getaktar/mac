import CryptoKit
import Foundation
import SQLite3
import UniformTypeIdentifiers

// N4 (docs/aktar-edge.md, "Import from Zipline, XBackBone and chibisafe"):
// reading another service's listing, the old URLs of its files and short
// links (with the pinned path encoding), the resumable import itself, the
// redirects and counts sent to Aktar Edge, and the three redirect map
// formats. docs/edge/import-vectors.json pins all of it. The requests, the
// downloads and the uploads are the caller's (`ServiceImportService`).

enum ImportService: String, CaseIterable, Identifiable, Sendable {
    case zipline
    case chibisafe
    /// No API: an export folder on disk (Mac and desktop only).
    case xbackbone

    var id: String { rawValue }

    var name: String {
        switch self {
        case .zipline: "Zipline"
        case .chibisafe: "chibisafe"
        case .xbackbone: "XBackBone"
        }
    }
}

/// One file of the service, as the vectors' `expected.items` have it.
struct ImportItem: Equatable, Sendable {
    var sourceId: String
    /// The name it's uploaded with: the original name where the service kept one.
    var fileName: String
    var size: Int64?
    var contentType: String?
    /// Unix seconds; nil when the service's date can't be read (the upload's own date is used then).
    var createdAt: Int64?
    var views: Int?
    /// Where the file is downloaded from (Zipline, chibisafe).
    var download: String?
    /// XBackBone: the file under the export's `storage/`.
    var storagePath: String?
    var published: Bool?
    /// Its links on the old service, path-encoded.
    var oldURLs: [String]
}

/// A Zipline URL that becomes a redirect only.
struct ImportShortLink: Equatable, Sendable {
    var path: String
    var destination: String
    var views: Int
}

enum EdgeImport {
    // MARK: - Addresses and the path encoding

    /// The service's address as typed: https:// added when there's no
    /// scheme, no trailing slash, nothing after a `?` or `#`. Nil when it
    /// isn't an http(s) address with a host.
    static func normalizeBase(_ address: String) -> String? {
        var value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) == nil { value = "https://" + value }
        guard let regex = try? NSRegularExpression(pattern: #"^(https?)://([^/?#\s]+)([^?#\s]*)"#, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let schemeRange = Range(match.range(at: 1), in: value), let hostRange = Range(match.range(at: 2), in: value),
              let pathRange = Range(match.range(at: 3), in: value) else { return nil }
        let hostPart = value[hostRange].lowercased()
        guard host(of: "https://" + hostPart) != nil else { return nil }
        var path = String(value[pathRange])
        while path.hasSuffix("/") { path.removeLast() }
        return value[schemeRange].lowercased() + "://" + hostPart + path
    }

    /// True for an address the token would go to unencrypted.
    static func isCleartext(_ base: String) -> Bool {
        base.lowercased().hasPrefix("http://")
    }

    /// The host of an http(s) URL, lowercased, without a port.
    static func host(of url: String) -> String? {
        guard let components = URLComponents(string: url) ?? URLComponents(string: encodeOldURL(url) ?? ""),
              let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        return host
    }

    private static let encodedCharacters: Set<UInt8> = Set("\"#<>?`{}%".utf8)

    /// A path as browsers send it (the vectors' `pathEncoding`): UTF-8
    /// bytes below 0x21 or above 0x7E and `" # < > ? ` { } %` become %XX
    /// (uppercase hex); everything else, `/` included, stays.
    static func encodePath(_ path: String) -> String {
        var out = ""
        for byte in path.utf8 {
            if byte < 0x21 || byte > 0x7E || encodedCharacters.contains(byte) {
                out += String(format: "%%%02X", byte)
            } else {
                out.unicodeScalars.append(Unicode.Scalar(byte))
            }
        }
        return out
    }

    /// A full URL with its path encoded like `encodePath`; nil when it
    /// isn't an http(s) URL.
    static func encodeOldURL(_ url: String) -> String? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"^(https?://[^/?#\s]+)(.*)$"#, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let origin = Range(match.range(at: 1), in: trimmed), let rest = Range(match.range(at: 2), in: trimmed) else { return nil }
        return String(trimmed[origin]) + encodePath(String(trimmed[rest]))
    }

    /// The path of an (encoded) old URL after its host, `/` when it has none.
    static func path(ofOldURL url: String) -> String {
        guard let schemeEnd = url.range(of: "://") else { return "/" }
        let afterScheme = url[schemeEnd.upperBound...]
        guard let slash = afterScheme.firstIndex(of: "/") else { return "/" }
        return String(afterScheme[slash...])
    }

    /// Unix seconds from an ISO date, or XBackBone's "YYYY-MM-DD HH:MM:SS" (UTC).
    static func parseDate(_ value: Any?) -> Int64? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text) {
            return Int64(date.timeIntervalSince1970.rounded(.down))
        }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss"] {
            plain.dateFormat = format
            if let date = plain.date(from: text) { return Int64(date.timeIntervalSince1970) }
        }
        return nil
    }

    /// Whether files can be imported to `destination`: not one that
    /// encrypts (a redirect can't carry the key), nor an S3 one without a
    /// Public Base URL (the source of a finished move): every upload to it
    /// would stop.
    static func isTarget(_ destination: DestinationConfig) -> Bool {
        guard destination.encryption == nil else { return false }
        if destination.kind == .s3 {
            return !destination.publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    /// Whether an upload may hand out an existing upload's link for the
    /// same bytes (Reuse Links for Duplicate Files). Never for an imported
    /// file: it's always uploaded and gets its own record, with its own
    /// name, date, redirects and counts.
    static func reusesDuplicate(setting: Bool, imported: Bool) -> Bool {
        setting && !imported
    }

    /// A file name safe to write in the download folder: no folders, never
    /// empty. The upload keeps the name as it is otherwise.
    static func safeFileName(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.allSatisfy({ $0 == "." }) { cleaned = "" }
        return cleaned.isEmpty ? "file" : String(cleaned.prefix(200))
    }

    // MARK: - Requests

    /// The header the service takes its token in.
    static func authHeader(_ service: ImportService) -> String? {
        switch service {
        case .zipline: "Authorization"
        case .chibisafe: "x-api-key"
        case .xbackbone: nil
        }
    }

    /// The listing page `page` (from 1), relative to the address.
    static func filesPath(_ service: ImportService, page: Int) -> String {
        service == .zipline ? "/api/user/files?page=\(page)&perpage=100" : "/api/files?page=\(page)&limit=50"
    }

    static let ziplineURLsPath = "/api/user/urls"

    /// chibisafe v7's listing (`GET /api/v1/files`), by offset. Tried
    /// first; a 404 there means v6 (`filesPath`).
    static func chibisafeV7Path(offset: Int) -> String {
        "/api/v1/files?limit=50&offset=\(offset)"
    }

    /// A 404 from the service: for chibisafe's v7 listing, the sign of v6.
    struct NotFound: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// Whether a download goes to the service itself, so it gets the token:
    /// a chibisafe file's `url` may be on another host (a CDN), which
    /// mustn't see it.
    static func sendsToken(base: String, to url: String) -> Bool {
        func origin(_ value: String) -> String? {
            guard let components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
                  let host = components.host?.lowercased(), !host.isEmpty else { return nil }
            return scheme + "://" + host + (components.port.map { ":\($0)" } ?? "")
        }
        guard let mine = origin(base) else { return false }
        return mine == origin(url)
    }

    // MARK: - Listings

    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String, !string.isEmpty else { return nil }
        return string
    }

    private static func count(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double >= 0 else { return nil }
        return Int(double.rounded(.down))
    }

    private static func id(_ value: Any?) -> String? {
        if let string = text(value) { return string }
        if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { return number.stringValue }
        return nil
    }

    /// One page of Zipline's `GET /api/user/files`: its files, and how many pages there are.
    static func ziplinePage(_ json: Any?, base: String) -> (items: [ImportItem], pages: Int) {
        let body = json as? [String: Any] ?? [:]
        let items = (body["page"] as? [Any] ?? []).compactMap { entry -> ImportItem? in
            guard let file = entry as? [String: Any], let sourceId = id(file["id"]), let name = text(file["name"]) else { return nil }
            return ImportItem(
                sourceId: sourceId,
                fileName: text(file["originalName"]) ?? name,
                size: count(file["size"]).map(Int64.init),
                contentType: text(file["type"]),
                createdAt: parseDate(file["createdAt"]),
                views: count(file["views"]) ?? 0,
                download: base + "/api/user/files/" + EdgeJSON.encodeURIComponent(sourceId) + "/raw",
                oldURLs: [base + encodePath("/u/" + name), base + encodePath("/raw/" + name)]
            )
        }
        return (items, count(body["pages"]) ?? 1)
    }

    /// One page of chibisafe v7's `GET /api/v1/files`: its files and how
    /// many there are in all. There's no `url`: a file's link is
    /// `<base>/<filename>`; its name `fileMetadata.originalFilename`, else
    /// `filename`.
    static func chibisafeV7Page(_ json: Any?, base: String) -> (items: [ImportItem], count: Int) {
        let body = json as? [String: Any] ?? [:]
        let items = (body["results"] as? [Any] ?? []).compactMap { entry -> ImportItem? in
            guard let file = entry as? [String: Any], let sourceId = id(file["uuid"]), let name = text(file["filename"]) else { return nil }
            let metadata = file["fileMetadata"] as? [String: Any] ?? [:]
            let url = base + encodePath("/" + name)
            return ImportItem(
                sourceId: sourceId,
                fileName: text(metadata["originalFilename"]) ?? name,
                size: count(metadata["size"]).map(Int64.init),
                contentType: text(metadata["mimeType"]),
                createdAt: parseDate(file["createdAt"]),
                views: nil,
                download: url,
                oldURLs: [url]
            )
        }
        return (items, count(body["count"]) ?? items.count)
    }

    /// A v6 file's `url`, encoded. One on an internal address (a host
    /// that's a single label without a dot, other than localhost, such as
    /// `http://chibisafe_server:8000/x.png` from the bundled Caddy setup)
    /// is read from the service's own address instead: `<base>/<path>`.
    static func chibisafeURL(_ url: String, base: String) -> String? {
        guard let encoded = encodeOldURL(url) else { return nil }
        guard isInternalHost(url) else { return encoded }
        return base + path(ofOldURL: encoded)
    }

    /// A host that's one label without a dot (not localhost, not an IPv6
    /// address): only reachable inside the service's own network.
    static func isInternalHost(_ url: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: #"^[A-Za-z][A-Za-z0-9+.-]*://(?:[^/?#@\s]*@)?([^/?#:\s\[\]]+)(?::\d*)?(?:[/?#]|$)"#),
              let match = regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
              let range = Range(match.range(at: 1), in: url) else { return false }
        let host = url[range].lowercased()
        return !host.contains(".") && host != "localhost"
    }

    /// One page of chibisafe's `GET /api/files`: its files, and how many there are in all.
    static func chibisafePage(_ json: Any?, base: String) -> (items: [ImportItem], count: Int) {
        let body = json as? [String: Any] ?? [:]
        let items = (body["files"] as? [Any] ?? []).compactMap { entry -> ImportItem? in
            guard let file = entry as? [String: Any], let sourceId = id(file["uuid"]), let name = text(file["name"]) else { return nil }
            let url = text(file["url"]).flatMap { chibisafeURL($0, base: base) } ?? base + encodePath("/" + name)
            return ImportItem(
                sourceId: sourceId,
                fileName: text(file["original"]) ?? name,
                size: count(file["size"]).map(Int64.init),
                contentType: text(file["type"]),
                createdAt: parseDate(file["createdAt"]),
                views: nil,
                download: url,
                oldURLs: [url]
            )
        }
        return (items, count(body["count"]) ?? items.count)
    }

    /// Zipline's `GET /api/user/urls`: short links with an https
    /// destination, and the paths of the ones skipped, before any is
    /// matched to an imported file (the import itself uses
    /// `ziplineAllShortLinks` and `redirects`, which match first).
    static func ziplineShortLinks(_ json: Any?) -> (shortLinks: [ImportShortLink], skipped: [String]) {
        let all = ziplineAllShortLinks(json)
        return (all.filter { isHTTPS($0.destination) }, all.filter { !isHTTPS($0.destination) }.map(\.path))
    }

    /// Every short link of `GET /api/user/urls`, whatever its destination.
    static func ziplineAllShortLinks(_ json: Any?) -> [ImportShortLink] {
        let list = json as? [Any] ?? (json as? [String: Any])?["urls"] as? [Any] ?? []
        return list.compactMap { entry in
            guard let url = entry as? [String: Any], let code = text(url["vanity"]) ?? text(url["code"]),
                  let destination = text(url["destination"]) else { return nil }
            return ImportShortLink(path: encodePath("/go/" + code), destination: destination, views: count(url["views"]) ?? 0)
        }
    }

    private static func isHTTPS(_ url: String) -> Bool {
        url.lowercased().hasPrefix("https://")
    }

    /// XBackBone uploads from the vectors' query.
    static func xbackboneItems(_ rows: [[String: Any]], base: String) -> [ImportItem] {
        rows.compactMap { row in
            guard let code = id(row["code"]), let user = id(row["user_code"]), let fileName = text(row["filename"]),
                  let storagePath = text(row["storage_path"]) else { return nil }
            let path = "/" + user + "/" + code
            let ext = (fileName as NSString).pathExtension
            var paths = [path]
            if !ext.isEmpty { paths.append(path + "." + ext) }
            paths.append(path + "/raw")
            let published: Bool = switch row["published"] {
            case let number as NSNumber: number.intValue != 0
            case let string as String: string == "1" || string.lowercased() == "true"
            default: false
            }
            return ImportItem(
                sourceId: code,
                fileName: fileName,
                createdAt: parseDate(row["created_at"]),
                views: nil,
                storagePath: storagePath,
                published: published,
                oldURLs: paths.map { base + encodePath($0) }
            )
        }
    }

    /// Asks for a path under the service's address (with its token) and
    /// gives back the parsed JSON.
    typealias GetJSON = @Sendable (String) async throws -> Any?

    /// Stops a listing that never ends.
    static let maxPages = 10_000

    /// Every file of the service, page by page as the vectors' requests
    /// have it. `onPage` gets how many so far.
    @MainActor
    static func listItems(_ service: ImportService, base: String, get: GetJSON, onPage: (Int) -> Void = { _ in }) async throws -> [ImportItem] {
        if service == .chibisafe, let items = try await chibisafeV7Items(base: base, get: get, onPage: onPage) {
            return items
        }
        var items: [ImportItem] = []
        var seen = Set<String>()
        var page = 1
        while page <= maxPages {
            try Task.checkCancellation()
            let json = try await get(filesPath(service, page: page))
            let parsed: [ImportItem]
            let last: Bool
            if service == .zipline {
                let zipline = ziplinePage(json, base: base)
                parsed = zipline.items
                last = page >= zipline.pages
            } else {
                let chibisafe = chibisafePage(json, base: base)
                parsed = chibisafe.items
                last = items.count + parsed.filter { !seen.contains($0.sourceId) }.count >= chibisafe.count
            }
            for item in parsed where seen.insert(item.sourceId).inserted { items.append(item) }
            onPage(items.count)
            if last || parsed.isEmpty { break }
            page += 1
        }
        return items
    }

    /// chibisafe v7's files, by offset until `count`; nil when its first
    /// request answers 404 (a v6 server).
    @MainActor
    private static func chibisafeV7Items(base: String, get: GetJSON, onPage: (Int) -> Void) async throws -> [ImportItem]? {
        var items: [ImportItem] = []
        var seen = Set<String>()
        var offset = 0
        for request in 0..<maxPages {
            try Task.checkCancellation()
            let json: Any?
            do {
                json = try await get(chibisafeV7Path(offset: offset))
            } catch is NotFound where request == 0 {
                return nil
            }
            let page = chibisafeV7Page(json, base: base)
            for item in page.items where seen.insert(item.sourceId).inserted { items.append(item) }
            onPage(items.count)
            let returned = (json as? [String: Any])?["results"] as? [Any] ?? []
            offset += returned.count
            if returned.isEmpty || offset >= page.count { break }
        }
        return items
    }

    // MARK: - XBackBone's export

    static let xbackboneDatabase = "resources/database/xbackbone.db"
    static let xbackboneStorage = "storage"
    static let xbackboneQuery = "SELECT uploads.code, uploads.filename, uploads.storage_path, uploads.published, uploads.created_at, users.user_code FROM uploads JOIN users ON users.id = uploads.user_id ORDER BY uploads.id"

    struct XBackBoneError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }

        static var notExport: XBackBoneError {
            XBackBoneError(message: String(localized: "Pick XBackBone\u{2019}s folder: the one with storage and resources/database/xbackbone.db in it."))
        }
    }

    /// The rows of the vectors' query from the export's SQLite file, opened
    /// read only.
    static func xbackboneRows(database: URL) throws -> [[String: Any]] {
        var db: OpaquePointer?
        let uri = "file:" + (database.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? database.path) + "?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw XBackBoneError.notExport
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, xbackboneQuery, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw XBackBoneError.notExport
        }
        defer { sqlite3_finalize(statement) }
        let names = ["code", "filename", "storage_path", "published", "created_at", "user_code"]
        var rows: [[String: Any]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw XBackBoneError.notExport }
            var row: [String: Any] = [:]
            for (index, name) in names.enumerated() {
                let column = Int32(index)
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row[name] = NSNumber(value: sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row[name] = NSNumber(value: sqlite3_column_double(statement, column))
                case SQLITE_NULL: break
                default:
                    if let pointer = sqlite3_column_text(statement, column) { row[name] = String(cString: pointer) }
                }
            }
            rows.append(row)
        }
        return rows
    }

    /// Every upload of an XBackBone export folder.
    static func xbackboneItems(folder: URL, base: String) throws -> [ImportItem] {
        let database = folder.appendingPathComponent(xbackboneDatabase)
        guard FileManager.default.fileExists(atPath: database.path) else { throw XBackBoneError.notExport }
        return xbackboneItems(try xbackboneRows(database: database), base: base)
    }

    /// The file of an XBackBone upload in the export, nil when its path
    /// would leave `storage/`.
    static func xbackboneFile(_ item: ImportItem, folder: URL) -> URL? {
        guard let path = item.storagePath, !path.isEmpty else { return nil }
        let storage = folder.appendingPathComponent(xbackboneStorage, isDirectory: true).standardizedFileURL
        let file = storage.appendingPathComponent(path).standardizedFileURL
        guard file.path.hasPrefix(storage.path + "/") else { return nil }
        return file
    }

    // MARK: - The import

    /// This run's files only (docs/aktar-edge.md, N4 "Progress"): the ones
    /// an earlier run imported are counted apart, not in `total`.
    struct Progress: Equatable, Sendable {
        /// Imported by this run.
        var imported = 0
        var failed = 0
        /// The files this run works on.
        var total = 0
        /// Files an earlier run imported that are still in history on the
        /// target (skipped this run).
        var alreadyImported = 0
    }

    /// A failure worded for the sheet.
    struct ImportError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    struct Failure: Equatable, Sendable {
        let sourceId: String
        let fileName: String
        let message: String
    }

    struct RunResult: Equatable, Sendable {
        var progress: Progress
        var failures: [Failure]
        var cancelled: Bool
        var state: ImportState
    }

    /// What uploading one file gave: its new (permanent) link and object key.
    struct Uploaded: Equatable, Sendable {
        let link: String
        let key: String
    }

    static let failuresKept = 20

    /// Every file not done yet: `transfer` downloads it and uploads it to
    /// the target, and its new link and key go into the state, saved after
    /// each file. A done id is skipped while `inHistory` says the target's
    /// history still has a record with its key; when that record was
    /// deleted, its entries are dropped and the file is imported again. A
    /// failure is counted and the import goes on; Cancel (the task's, or
    /// `isCancelled`) stops before the next file. Progress counts only the
    /// files this run works on, and with none there's no report at all (no
    /// "0 of 0" line: the caller goes on to the summary).
    @MainActor
    static func run(
        items: [ImportItem],
        state: ImportState,
        inHistory: (String) -> Bool = { _ in true },
        transfer: (ImportItem) async throws -> Uploaded,
        saveState: (ImportState) -> Void,
        report: (Progress) -> Void = { _ in },
        isCancelled: () -> Bool = { false }
    ) async -> RunResult {
        var state = state
        var failures: [Failure] = []
        var failed = 0
        var already = 0
        var seen = Set<String>()
        for item in items where seen.insert(item.sourceId).inserted && state.done[item.sourceId] != nil {
            // A done id without a key (none is written that way) is kept: there's nothing to look up.
            if let key = state.keys[item.sourceId], !inHistory(key) {
                state.done[item.sourceId] = nil
                state.keys[item.sourceId] = nil
            } else {
                already += 1
            }
        }
        var queued = Set<String>()
        let toDo = items.filter { state.done[$0.sourceId] == nil && queued.insert($0.sourceId).inserted }
        var imported = 0
        func progress() -> Progress {
            Progress(imported: imported, failed: failed, total: toDo.count, alreadyImported: already)
        }
        if !toDo.isEmpty { report(progress()) }
        var cancelled = false
        for item in toDo {
            if isCancelled() || Task.isCancelled {
                cancelled = true
                break
            }
            do {
                let uploaded = try await transfer(item)
                state.done[item.sourceId] = uploaded.link
                state.keys[item.sourceId] = uploaded.key
                imported += 1
                saveState(state)
            } catch {
                // A file cut short by Cancel isn't a failure of the file.
                if isCancelled() || Task.isCancelled || error is CancellationError {
                    cancelled = true
                    break
                }
                failed += 1
                if failures.count < failuresKept {
                    failures.append(Failure(sourceId: item.sourceId, fileName: item.fileName,
                                            message: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
                }
            }
            report(progress())
        }
        return RunResult(progress: progress(), failures: failures, cancelled: cancelled, state: state)
    }

    // MARK: - Old links

    /// One line of the redirect map: an old URL and where it goes now.
    struct RedirectEntry: Equatable, Sendable {
        let old: String
        let new: String
    }

    /// Every old URL of an imported file to its new link, then each short
    /// link from `/go/<code>` on the service's address: to the new link
    /// when its destination is an imported file's old URL, else to the
    /// destination. Unpublished XBackBone files are imported but get no
    /// redirects: their old links were open to their owner only.
    static func redirectEntries(base: String, items: [ImportItem], done: [String: String], shortLinks: [ImportShortLink]) -> [RedirectEntry] {
        redirects(base: base, items: items, done: done, shortLinks: shortLinks).entries
    }

    /// `redirectEntries`, with the short links whose target still isn't an
    /// https address once matched (the Worker takes https only) left out
    /// and counted. A short link to an imported file's old URL is matched
    /// first, also when it's written with `http://` and the file's old URL
    /// with `https://`, so it gets the file's new https link.
    static func redirects(base: String, items: [ImportItem], done: [String: String],
                          shortLinks: [ImportShortLink]) -> (entries: [RedirectEntry], shortLinks: Int, skippedShortLinks: Int) {
        var entries: [RedirectEntry] = []
        var byOldURL: [String: String] = [:]
        for item in items where item.published != false {
            guard let link = done[item.sourceId] else { continue }
            for old in item.oldURLs {
                entries.append(RedirectEntry(old: old, new: link))
                byOldURL[old] = link
            }
        }
        func imported(_ url: String) -> String? {
            byOldURL[url] ?? encodeOldURL(url).flatMap { byOldURL[$0] }
        }
        var made = 0
        var skipped = 0
        for short in shortLinks {
            var target = imported(short.destination)
            if target == nil, short.destination.lowercased().hasPrefix("http://") {
                target = imported("https://" + short.destination.dropFirst("http://".count))
            }
            let resolved = target ?? short.destination
            guard isHTTPS(resolved) else {
                skipped += 1
                continue
            }
            entries.append(RedirectEntry(old: base + short.path, new: resolved))
            made += 1
        }
        return (entries, made, skipped)
    }

    /// The old hosts the redirects are for (lowercased, in order of first use).
    static func oldHosts(_ entries: [RedirectEntry]) -> [String] {
        var seen = Set<String>()
        return entries.compactMap { host(of: $0.old) }.filter { seen.insert($0).inserted }
    }

    /// A redirect as `PUT admin/redirects` takes it.
    struct EdgeRedirect: Equatable, Sendable {
        let host: String
        let path: String
        let target: String
        let source: String

        var json: [String: Any] { ["host": host, "path": path, "target": target, "source": source] }
    }

    /// The entries the Worker takes: an old host and path, and an https
    /// target (it refuses the whole batch otherwise).
    static func edgeRedirects(_ entries: [RedirectEntry], source: ImportService) -> [EdgeRedirect] {
        entries.compactMap { entry in
            let path = path(ofOldURL: entry.old)
            guard let host = host(of: entry.old), path != "/", entry.new.lowercased().hasPrefix("https://") else { return nil }
            return EdgeRedirect(host: host, path: path, target: entry.new, source: source.rawValue)
        }
    }

    /// One file's old views for `POST stats/import`.
    struct StatItem: Equatable, Sendable {
        let sourceId: String
        let key: String
        let views: Int

        var json: [String: Any] { ["key": key, "views": views, "downloads": 0] }
    }

    /// The old views of each imported file that has some and wasn't counted
    /// yet, by its new key.
    static func statItems(_ items: [ImportItem], state: ImportState) -> [StatItem] {
        let counted = Set(state.counted)
        return items.compactMap { item in
            guard let key = state.keys[item.sourceId], let views = item.views, views > 0, !counted.contains(item.sourceId) else { return nil }
            return StatItem(sourceId: item.sourceId, key: key, views: views)
        }
    }

    static let redirectBatch = 1000
    static let statsBatch = 5000

    static func batches<T>(_ list: [T], size: Int) -> [[T]] {
        stride(from: 0, to: list.count, by: size).map { Array(list[$0..<min($0 + size, list.count)]) }
    }

    /// Sends the redirects (batches of 1000, every run: the Worker replaces
    /// them by host and path) and the views not sent yet (batches of 5000,
    /// once per file: the Worker adds them up), marking those counted in
    /// the state.
    @MainActor
    static func sendToEdge(
        entries: [RedirectEntry],
        items: [ImportItem],
        state: ImportState,
        putRedirects: ([EdgeRedirect]) async throws -> Void,
        importStats: ([StatItem]) async throws -> Void,
        saveState: (ImportState) -> Void
    ) async throws -> (redirects: Int, counted: Int, state: ImportState) {
        var state = state
        let redirects = edgeRedirects(entries, source: state.service)
        for batch in batches(redirects, size: redirectBatch) { try await putRedirects(batch) }
        let stats = statItems(items, state: state)
        for batch in batches(stats, size: statsBatch) {
            try await importStats(batch)
            state.counted += batch.map(\.sourceId)
            saveState(state)
        }
        return (redirects.count, stats.count, state)
    }

    // MARK: - Redirect maps

    enum MapFormat: String, CaseIterable, Identifiable, Sendable {
        case csv
        case redirects
        case nginx

        var id: String { rawValue }

        var fileName: String {
            switch self {
            case .csv: "redirects.csv"
            case .redirects: "_redirects"
            case .nginx: "redirects.nginx.conf"
            }
        }

        /// The save panel's file types. None for `_redirects` and the nginx
        /// file: a plain text type made the panel add ".txt", and Pages and
        /// Netlify read only a file named exactly `_redirects`.
        var savePanelTypes: [UTType] {
            switch self {
            case .csv: [.commaSeparatedText]
            case .redirects, .nginx: []
            }
        }

        var title: String {
            switch self {
            case .csv: String(localized: "CSV (old URL, new URL)")
            case .redirects: String(localized: "Cloudflare or Netlify _redirects")
            case .nginx: String(localized: "nginx map")
            }
        }
    }

    private static func csvField(_ value: String) -> String {
        value.contains(where: { $0 == "\"" || $0 == "," || $0 == "\r" || $0 == "\n" })
            ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    private static func nginxString(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func redirectMap(_ entries: [RedirectEntry], format: MapFormat) -> String {
        switch format {
        case .csv:
            return (["old URL,new URL"] + entries.map { csvField($0.old) + "," + csvField($0.new) }).joined(separator: "\n") + "\n"
        case .redirects:
            return entries.map { path(ofOldURL: $0.old) + " " + $0.new + " 301\n" }.joined()
        case .nginx:
            return ([
                "# Aktar redirect map. Inside the old host's server block add:",
                "#   if ($aktar_redirect) { return 301 $aktar_redirect; }",
                "map $request_uri $aktar_redirect {",
                "    default \"\";",
            ] + entries.map { "    " + nginxString(path(ofOldURL: $0.old)) + " " + nginxString($0.new) + ";" } + ["}", ""]).joined(separator: "\n")
        }
    }

    // MARK: - Copy

    /// "Imported 1,204 of 3,310 files", with ", 3 failed" when some did.
    static func progressText(_ progress: Progress) -> String {
        let line = String(localized: "Imported \(progress.imported) of \(progress.total) files")
        guard progress.failed > 0 else { return line }
        return line + ", " + String(localized: "\(progress.failed) failed")
    }

    /// The heading over the import's progress: "Importing to X…" while it
    /// runs, then whether it was stopped (Cancel, an error) or finished.
    static func progressHeading(target: String, running: Bool, stopped: Bool) -> String {
        if running { return String(localized: "Importing to \(target)\u{2026}") }
        return stopped ? String(localized: "Import to \(target) stopped") : String(localized: "Import to \(target) finished")
    }

    /// "Imported 120 files, 3 failed, 14 short links."; without short
    /// links (nil: chibisafe and XBackBone have none) "Imported 120 files,
    /// 3 failed."; then "5 were already imported." when an earlier run
    /// imported some that are still in history.
    static func summaryText(imported: Int, failed: Int, shortLinks: Int?, alreadyImported: Int = 0) -> String {
        // Each count picks its own singular or plural (String Catalog
        // substitutions): "1 file", "1 short link".
        let line = shortLinks.map { String(localized: "Imported \(imported) files, \(failed) failed, \($0) short links.") }
            ?? String(localized: "Imported \(imported) files, \(failed) failed.")
        guard alreadyImported > 0 else { return line }
        return line + " " + String(localized: "\(alreadyImported) were already imported.")
    }

    /// The summary of a run: the files it imported itself, and the ones an
    /// earlier run had.
    static func summaryText(_ progress: Progress, shortLinks: Int?) -> String {
        summaryText(imported: progress.imported, failed: progress.failed, shortLinks: shortLinks,
                    alreadyImported: progress.alreadyImported)
    }

    /// Whether the service has short links to import (Zipline).
    static func hasShortLinks(_ service: ImportService) -> Bool {
        service == .zipline
    }

    static func pointHostNote(_ host: String) -> String {
        String(localized: "Point \(host) at Cloudflare and add it to Edge to keep the old links working.")
    }
}

/// `import-<service>-<hash of the address and target>.json` next to the
/// app's data: the done source ids with their new links and keys, and the
/// ids whose views Edge has. One state per address and target, so
/// importing the same address into A, then B, then A again skips what A
/// already has. It's kept after an import finishes.
struct ImportState: Equatable, Sendable {
    var service: ImportService
    var base: String
    var targetId: String
    /// Source id -> the file's new link.
    var done: [String: String] = [:]
    /// Source id -> the new object key, for the counts.
    var keys: [String: String] = [:]
    /// Source ids whose views were sent (the Worker adds them up).
    var counted: [String] = []
    /// The last run ended complete. The state is kept after that (so
    /// importing the address again skips files still in history), but
    /// the sheet doesn't call it an import that stopped. Written only when
    /// true.
    var finished = false

    /// The first 16 hex characters of the SHA-256 of the normalized
    /// address, lowercased, + "\n" + the target's id.
    static func fileName(service: ImportService, base: String, targetId: String) -> String {
        let digest = SHA256.hash(data: Data((base.lowercased() + "\n" + targetId).utf8)).map { String(format: "%02x", $0) }.joined()
        return "import-\(service.rawValue)-\(digest.prefix(16)).json"
    }

    /// Leniently: anything unusable is no state.
    static func decode(_ data: Data) -> ImportState? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let service = (object["service"] as? String).flatMap(ImportService.init(rawValue:)),
              let base = object["base"] as? String, let targetId = object["targetId"] as? String else { return nil }
        func strings(_ value: Any?) -> [String: String] {
            (value as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        }
        return ImportState(service: service, base: base, targetId: targetId, done: strings(object["done"]), keys: strings(object["keys"]),
                           counted: (object["counted"] as? [Any] ?? []).compactMap { $0 as? String }, finished: object["finished"] as? Bool ?? false)
    }

    func encoded() -> Data {
        var object: [String: Any] = ["service": service.rawValue, "base": base, "targetId": targetId, "done": done, "keys": keys, "counted": counted]
        if finished { object["finished"] = true }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])) ?? Data()
    }

    /// The saved state when it's for the same import into the same
    /// destination; a new one otherwise.
    static func resume(_ saved: ImportState?, service: ImportService, base: String, targetId: String) -> ImportState {
        if let saved, saved.service == service, saved.base == base, saved.targetId == targetId { return saved }
        return ImportState(service: service, base: base, targetId: targetId)
    }
}

/// The state files in Aktar's Application Support folder.
struct ImportStateStore: Sendable {
    let folder: URL

    static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aktar", isDirectory: true)
    }

    init(folder: URL = ImportStateStore.defaultFolder) {
        self.folder = folder
    }

    private func url(_ service: ImportService, _ base: String, _ targetId: String) -> URL {
        folder.appendingPathComponent(ImportState.fileName(service: service, base: base, targetId: targetId))
    }

    /// The state of importing this address into this target.
    func load(service: ImportService, base: String, targetId: String) -> ImportState? {
        (try? Data(contentsOf: url(service, base, targetId))).flatMap(ImportState.decode)
    }

    /// Whether an earlier import of this address into this target stopped
    /// with files to go (the state of one that finished is kept, but it
    /// isn't unfinished).
    func hasUnfinished(service: ImportService, base: String, targetId: String) -> Bool {
        guard let saved = load(service: service, base: base, targetId: targetId) else { return false }
        return saved.targetId == targetId && !saved.done.isEmpty && !saved.finished
    }

    func save(_ state: ImportState) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? state.encoded().write(to: url(state.service, state.base, state.targetId), options: .atomic)
    }

    func clear(service: ImportService, base: String, targetId: String) {
        try? FileManager.default.removeItem(at: url(service, base, targetId))
    }
}

/// The service's API with its token: GETs of JSON under its address, and
/// downloads (with the token only when they go to that address).
struct ServiceClient: Sendable {
    let service: ImportService
    let base: String
    let token: String
    var session: URLSession = ServiceClient.defaultSession

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 6 * 60 * 60
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    private func request(_ url: URL, json: Bool) -> URLRequest {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if json { request.setValue("application/json", forHTTPHeaderField: "Accept") }
        if let header = EdgeImport.authHeader(service), EdgeImport.sendsToken(base: base, to: url.absoluteString) {
            request.setValue(token.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: header)
        }
        return request
    }

    private func check(_ response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 || status == 403 {
            throw EdgeImport.ImportError(message: String(localized: "\(service.name) refused the API token."))
        }
        if status == 404 {
            throw EdgeImport.NotFound(message: String(localized: "\(service.name) answered with HTTP \(status)."))
        }
        guard (200..<300).contains(status) else {
            throw EdgeImport.ImportError(message: String(localized: "\(service.name) answered with HTTP \(status)."))
        }
    }

    func json(_ path: String) async throws -> Any? {
        guard let url = URL(string: base + path) else { throw EdgeImport.ImportError(message: unreachable("")) }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request(url, json: true))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw EdgeImport.ImportError(message: unreachable(error.localizedDescription))
        }
        try check(response)
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            throw EdgeImport.ImportError(message: String(localized: "This address doesn\u{2019}t answer like \(service.name)."))
        }
        return object
    }

    /// Streams the file to `destination`.
    func download(_ address: String, to destination: URL) async throws {
        guard let url = URL(string: address) ?? URL(string: EdgeImport.encodeOldURL(address) ?? "") else {
            throw EdgeImport.ImportError(message: unreachable(""))
        }
        let file: URL
        let response: URLResponse
        do {
            (file, response) = try await session.download(for: request(url, json: false))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw EdgeImport.ImportError(message: unreachable(error.localizedDescription))
        }
        defer { try? FileManager.default.removeItem(at: file) }
        try check(response)
        try FileManager.default.moveItem(at: file, to: destination)
    }

    private func unreachable(_ detail: String) -> String {
        String(localized: "\(service.name) couldn\u{2019}t be reached. \(detail)").trimmingCharacters(in: .whitespaces)
    }
}

extension EdgeClient {
    /// `PUT redirects` (N4): old paths on an old host to new links.
    func putRedirects(_ items: [EdgeImport.EdgeRedirect]) async throws {
        _ = try await send("PUT", "_aktar/v1/admin/redirects", body: ["items": items.map(\.json)])
    }

    /// `POST stats/import` (N4): views from another service, added to each key's counts.
    func importStats(_ items: [EdgeImport.StatItem]) async throws {
        _ = try await send("POST", "_aktar/v1/admin/stats/import", body: ["items": items.map(\.json)])
    }
}

extension EdgeInstaller {
    /// Add <old host> to Edge (N4, route mode only): the Workers route
    /// `<host>/*` for the destination's Worker on the account's zone for
    /// the host, so another service's old links reach the Worker's
    /// redirects. Gives back the route for `edge.hosts` (saving it is the
    /// caller's); no zone for the host is an error saying to put it on
    /// Cloudflare first.
    func addHost(_ host: String, edge: EdgeSettings) async throws -> EdgeHost {
        let host = host.lowercased()
        let plan = try await plan(publicBaseURL: "https://" + host, account: edge.accountId)
        guard plan.mode == .route, let zone = plan.zone else {
            throw CloudflareAPI.Failure(status: 0, message: EdgeImport.pointHostNote(host))
        }
        let routeId = try await route(host: host, zone: zone, worker: edge.worker)
        return EdgeHost(host: host, zoneId: zone.id, routeId: routeId)
    }
}
