import Foundation

/// A gallery's page read back from the bucket, for taking files off it and
/// putting them back (docs/share-pages.md, "When a file of a gallery is
/// deleted"). It keeps the page's data as it was written, keys in order, so
/// whatever this version doesn't know stays.
struct GalleryPage {
    /// One `files[]` entry.
    struct Entry {
        private var fields: [JSJSON.Field]

        init?(_ value: JSJSON) {
            guard case .fields(let fields) = value else { return nil }
            self.fields = fields
        }

        init?(json: String) {
            guard let value = JSJSON.parse(json) else { return nil }
            self.init(value)
        }

        var value: JSJSON { .fields(fields) }
        var json: String { value.serialized }

        /// A field in place; a new one goes last, nil takes it out.
        subscript(key: String) -> JSJSON? {
            get { fields.first { $0.key == key }?.value }
            set {
                let index = fields.firstIndex { $0.key == key }
                switch (index, newValue) {
                case (let index?, let value?): fields[index] = JSJSON.Field(key: key, value: value)
                case (let index?, nil): fields.remove(at: index)
                case (nil, let value?): fields.append(JSJSON.Field(key: key, value: value))
                case (nil, nil): break
                }
            }
        }

        func string(_ key: String) -> String? {
            if case .string(let value)? = self[key] { return value }
            return nil
        }

        /// The other's fields that this one doesn't have, after its own.
        fileprivate mutating func addMissing(from other: Entry, except: Set<String> = []) {
            let missing = other.fields.filter { self[$0.key] == nil && !except.contains($0.key) }
            fields += missing
        }

        /// See `GalleryPage.address`.
        var address: String? { string("url").flatMap(GalleryPage.address) }

        /// What the head needs of it.
        fileprivate var file: SharePage.File {
            var size: Int64 = 0
            if case .int(let value)? = self["size"] { size = value }
            let url = string("url") ?? "", type = string("type") ?? "", thumb = string("thumb")
            return SharePage.File(name: string("name") ?? "", url: url, size: size, type: type, thumb: thumb,
                                  ogImage: SharePages.ogImage(type: type, size: size, url: url, thumb: thumb))
        }
    }

    private var data: Entry
    var entries: [Entry]

    /// Nil when the HTML isn't a gallery Aktar wrote, or its data is of a
    /// later version.
    init?(html: String) {
        guard let data = Self.data(in: html) else { return nil }
        self.init(data: data)
    }

    /// A new gallery.
    init?(_ page: SharePage) {
        guard let data = Entry(json: SharePages.dataJSON(page)) else { return nil }
        self.init(data: data)
    }

    private init?(data: Entry) {
        guard data["v"] == .int(1), data.string("kind") == SharePage.Kind.gallery.rawValue, case .array(let files)? = data["files"] else { return nil }
        self.data = data
        entries = files.compactMap(Entry.init)
        guard entries.count == files.count else { return nil }
    }

    /// What a page Aktar wrote says about itself.
    private static func data(in html: String) -> Entry? {
        guard let start = html.range(of: #"<script id="aktar-data" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else { return nil }
        return Entry(json: String(html[start.upperBound..<end.lowerBound]))
    }

    /// Edit Gallery makes the page again from its uploads. What only the old
    /// one knows stays: a guide's title, numbers and captions (part 8), the
    /// subtitles and chapters another device gave a video, and whatever this
    /// version doesn't know. Not its look: a page gets the one its
    /// destination has when it's written. `addresses`: what the old page may
    /// link each file by.
    mutating func keepRest(of old: GalleryPage, addresses: [Set<String>]) {
        data.addMissing(from: old.data, except: ["brand", "theme"])
        var left = old.entries
        for (index, links) in zip(entries.indices, addresses) {
            guard let match = left.firstIndex(where: { $0.address.map(links.contains) == true }) else { continue }
            entries[index].addMissing(from: left.remove(at: match))
        }
    }

    var created: Date? { data.string("created").flatMap(SharePages.parseISODate) }
    var expires: Date? { data.string("expires").flatMap(SharePages.parseISODate) }

    /// Past its `expires`: the page already says so instead of its files.
    func isExpired(now: Date = .now) -> Bool { expires.map { $0 <= now } ?? false }

    /// The page again, its head made for the files it has now.
    func html(template: String) -> String {
        var page = SharePage(kind: .gallery, lang: data.string("lang") ?? "en", created: .now, files: entries.map(\.file))
        page.title = data.string("title")
        var data = data
        data["files"] = .array(entries.map(\.value))
        return SharePages.build(page, dataJSON: data.json, template: template)
    }

    /// "<first> +N", or the only file's name.
    var filesTitle: String { SharePages.galleryTitle(entries.map { $0.string("name") ?? "" }) }

    /// What two links to one file have in common: the host (with a port of
    /// its own), the path, and a query that tells files apart (a custom
    /// uploader's `?id=1`), but not a temporary link's signature.
    static func address(_ link: String) -> String? {
        guard let components = URLComponents(string: link), let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        let port = components.port.flatMap { $0 == 443 || $0 == 80 ? nil : ":\($0)" } ?? ""
        let query = components.percentEncodedQuery.flatMap { $0.contains("X-Amz-Signature=") ? nil : "?" + $0 } ?? ""
        return host + port + components.path + query
    }
}

// MARK: - Reading one to write it again

extension GalleryPage {
    /// Far more than a gallery of 200 files takes.
    static let maxBytes = 4 * 1024 * 1024

    typealias Visit = @Sendable (URL) async throws -> (Data, URLResponse)

    /// A gallery's page, nil when there's none, and whether its link is
    /// closed, which keeps the page aside. `isClosed` is what this device
    /// knows: another one may have closed or reopened the link since.
    static func current(_ pageKey: String, isClosed: Bool, provider: any StorageBackend, visit: Visit = Self.visit) async throws -> (page: GalleryPage?, isClosed: Bool) {
        let asideKey = SharePages.closedKey(of: pageKey)
        if isClosed, case .gallery(let page) = try await find(asideKey, provider: provider, visit: visit) { return (page, true) }
        switch try await find(pageKey, provider: provider, visit: visit) {
        case .gallery(let page): return (page, false)
        case .nothing: return (nil, isClosed)
        case .closed:
            if !isClosed, case .gallery(let page) = try await find(asideKey, provider: provider, visit: visit) { return (page, true) }
            return (nil, true)
        }
    }

    /// What a key holds.
    private enum Found {
        case nothing
        /// The page Close Link leaves at the link.
        case closed
        case gallery(GalleryPage)

        /// Nil for a page this version can't write again.
        init?(html: String) {
            guard let data = GalleryPage.data(in: html) else { return nil }
            if data["v"] == .int(1), data.string("kind") == SharePage.Kind.closed.rawValue {
                self = .closed
            } else if let page = GalleryPage(data: data) {
                self = .gallery(page)
            } else {
                return nil
            }
        }
    }

    enum ReadError: LocalizedError {
        /// Neither the key nor the link opens the page.
        case refused(name: String)
        /// A page is there, but not one this version knows.
        case unknown

        var errorDescription: String? {
            switch self {
            case .refused(let name): String(localized: "Couldn\u{2019}t check: the key can\u{2019}t read \(name).")
            case .unknown: String(localized: "This was shared from a newer version of Aktar. Update Aktar and try again.")
            }
        }
    }

    /// Written over, a page loses what only it knows, so an answer that
    /// doesn't tell whether there is one is an error. A key that may only
    /// upload can't read it: its link shows it then, as to a visitor.
    private static func find(_ key: String, provider: any StorageBackend, visit: Visit) async throws -> Found {
        do {
            if let object = try await provider.getObject(key: key, maxBytes: maxBytes) {
                guard let found = Found(html: String(decoding: object.data, as: UTF8.self)) else { throw ReadError.unknown }
                return found
            }
            // FTP answers for a file it may not read as for one that isn't there.
            guard (try? await provider.objectExists(key: key)) == true else { return .nothing }
        } catch StorageError.accessDenied, StorageError.writeNotAllowed {}

        let refused = ReadError.refused(name: (key as NSString).lastPathComponent)
        guard let link = provider.publicURL(for: key), let (data, response) = try? await visit(link) else { throw refused }
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 404 || status == 410 { return .nothing }
        // Not a sign-in page.
        guard let found = Found(html: String(decoding: data, as: UTF8.self)) else { throw refused }
        return found
    }

    /// As it is now, not as it was a moment ago.
    static let visit: Visit = { link in
        try await URLSession.shared.data(for: URLRequest(url: link, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
    }
}

/// A gallery's files in their order, the ones in the trash included. Those
/// keep their place, so files restored in any order end up where they were.
struct GalleryFiles {
    struct Item {
        var entry: GalleryPage.Entry
        /// The history entry of a file that is or was in the trash.
        var record: UUID?
        /// In the trash: the page doesn't show it.
        var isAway = false
    }

    /// A file in the trash and the place it had.
    struct Away {
        let entry: GalleryPage.Entry
        let record: UUID
        let place: Int
    }

    private(set) var items: [Item]

    init(shown: [GalleryPage.Entry], away: [Away]) {
        items = shown.map { Item(entry: $0) }
        for file in away.sorted(by: { $0.place < $1.place }) {
            items.insert(Item(entry: file.entry, record: file.record, isAway: true), at: min(max(0, file.place), items.count))
        }
    }

    /// What the page shows.
    var shown: [GalleryPage.Entry] { items.filter { !$0.isAway }.map(\.entry) }

    func shows(_ addresses: Set<String>) -> Bool { items.contains { $0.isShown(at: addresses) } }

    /// The entry of a file in the trash.
    func entry(away record: UUID) -> GalleryPage.Entry? { items.first { $0.record == record && $0.isAway }?.entry }

    /// Takes the file with these addresses off the page: for good, or into
    /// the trash, where `record` keeps its place.
    mutating func take(_ addresses: Set<String>, into record: UUID?) {
        guard shows(addresses) else { return }
        if let record {
            forget(record)
            if let first = items.firstIndex(where: { $0.isShown(at: addresses) }) {
                items[first].record = record
                items[first].isAway = true
            }
        }
        items.removeAll { $0.isShown(at: addresses) }
    }

    /// Shows a file from the trash again, where it was.
    mutating func putBack(_ record: UUID, as entry: GalleryPage.Entry) {
        guard let index = items.firstIndex(where: { $0.record == record && $0.isAway }) else { return }
        items[index].entry = entry
        items[index].isAway = false
    }

    mutating func forget(_ record: UUID) { items.removeAll { $0.record == record && $0.isAway } }

    mutating func append(_ entry: GalleryPage.Entry, record: UUID) { items.append(Item(entry: entry, record: record)) }
}

private extension GalleryFiles.Item {
    func isShown(at addresses: Set<String>) -> Bool {
        !isAway && entry.address.map(addresses.contains) == true
    }
}
