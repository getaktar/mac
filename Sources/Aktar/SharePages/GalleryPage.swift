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
        guard let start = html.range(of: #"<script id="aktar-data" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex) else { return nil }
        self.init(json: String(html[start.upperBound..<end.lowerBound]))
    }

    /// A new page without files yet.
    init?(_ page: SharePage) {
        var page = page
        page.files = []
        self.init(json: SharePages.dataJSON(page))
    }

    private init?(json: String) {
        guard let data = Entry(json: json), data["v"] == .int(1), data.string("kind") == SharePage.Kind.gallery.rawValue,
              case .array(let files)? = data["files"] else { return nil }
        self.data = data
        entries = files.compactMap(Entry.init)
        guard entries.count == files.count else { return nil }
    }

    /// Past its `expires`: the page already says so instead of its files.
    func isExpired(now: Date = .now) -> Bool {
        data.string("expires").flatMap(SharePages.parseISODate).map { $0 <= now } ?? false
    }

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
