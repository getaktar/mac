import Compression
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Sensitive info in PDFs, text files, ZIPs and folders
/// (docs/checks-and-extras.md, part 1): the rules of
/// docs/sensitive-files-vectors.json on top of `SensitiveInfo`'s patterns.
/// `SensitiveCheck` decides which uploads are read and asks; this only
/// reads files and says what's in them.
enum SensitiveFiles {
    static let pdfMaxBytes = 50_000_000
    static let pdfMaxPages = 200
    static let textMaxBytes = 1_000_000
    static let textSniffBytes = 8192
    static let zipMaxBytes = 500_000_000
    static let zipMaxEntries = 2000
    static let zipEntryTextMaxBytes = 1_000_000
    static let zipTextTotalBytes = 10_000_000
    /// Images are read by text recognition up to this many pixels
    /// (docs/capture-editor.md, "Sensitive info").
    static let maxImagePixels = 50_000_000

    enum Target: Sendable {
        case image
        case text
        /// docs/checks-and-extras.md, part 1.
        case pdf
        case zip
        /// A folder Aktar zips (or uploads file by file): read like a ZIP,
        /// and its files can be left out.
        case folder

        var isSlow: Bool {
            switch self {
            case .pdf, .zip, .folder: true
            case .image, .text: false
            }
        }
    }

    /// Images up to 50 megapixels; PDFs up to 50 MB, ZIPs up to 500 MB,
    /// folders (not packages); any other file of up to 1 MB whose first
    /// 8 KB read as UTF-8 text (docs/checks-and-extras.md, part 1).
    static func target(for url: URL) -> Target? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentTypeKey]) else { return nil }
        if values.isDirectory == true {
            return values.isPackage == true ? nil : .folder
        }
        guard values.isRegularFile == true else { return nil }
        let type = values.contentType ?? UTType(filenameExtension: url.pathExtension)
        let size = values.fileSize ?? .max
        if let type, type.conforms(to: .pdf) {
            return size <= SensitiveFiles.pdfMaxBytes ? .pdf : nil
        }
        if let type, type.conforms(to: .zip) || url.pathExtension.lowercased() == "zip" {
            return size <= SensitiveFiles.zipMaxBytes ? .zip : nil
        }
        if let type, type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width * height <= SensitiveFiles.maxImagePixels else { return nil }
            return .image
        }
        // Media and other binaries aren't read even when small.
        if let type, type.conforms(to: .audiovisualContent) || type.conforms(to: .archive) || type.conforms(to: .executable) {
            return nil
        }
        guard size <= SensitiveFiles.textMaxBytes, SensitiveFiles.looksLikeText(url) else { return nil }
        return .text
    }

    /// Where something was found.
    enum Location: Hashable, Sendable {
        /// A PDF page, 1-based.
        case page(Int)
        /// A ZIP entry or a folder's file, by its path inside.
        case entry(String)
        /// A field of a PDF's document info ("Author", "Subject", ...) or
        /// its XMP ("dc:creator").
        case metadata(String)
    }

    struct Item: Equatable, Sendable {
        let location: Location
        /// A secret by its name alone (`.env`, `id_rsa`): its text isn't
        /// read.
        var byName = false
        var kinds: [SensitiveInfo.Kind] = []
        /// The author's name, for the "author-name" kind.
        var authorName: String? = nil

        var categories: [SensitiveInfo.Category] {
            authorName != nil ? [.authorName] : kinds.map(\.category)
        }
    }

    // MARK: - Entry names

    private static let placeholderEnvNames: Set<String> = [".env.example", ".env.sample", ".env.template", ".env.dist"]
    private static let secretNames: Set<String> = ["id_rsa", "id_ed25519", ".npmrc", ".netrc", ".git-credentials", "credentials.json"]
    private static let secretExtensions = [".pem", ".p12", ".pfx", ".key", ".kdbx"]

    /// Whether a ZIP entry or a folder's file is a secret by its name: its
    /// last path component, lowercased (ASCII).
    static func isSecretName(_ path: String) -> Bool {
        let name = String(path.split(separator: "/", omittingEmptySubsequences: true).last ?? "").lowercased()
        guard !name.isEmpty else { return false }
        if name == ".env" { return true }
        if name.hasPrefix(".env.") { return !placeholderEnvNames.contains(name) }
        if secretNames.contains(name) { return true }
        return secretExtensions.contains { name.hasSuffix($0) && name.count > $0.count }
    }

    // MARK: - Text

    /// Whether bytes read from the start of a file are text: no NUL, and
    /// UTF-8 (a character cut off at the end of what was read is fine
    /// when `isWhole` is false).
    static func isText(_ prefix: Data, isWhole: Bool) -> Bool {
        if prefix.contains(0) { return false }
        var bytes = [UInt8](prefix)
        if !isWhole {
            // Drop an incomplete sequence at the end: the last lead byte in
            // the last 3 bytes, when it needs more bytes than are there.
            var index = bytes.count - 1
            var steps = 0
            while index >= 0, steps < 3, bytes[index] & 0xC0 == 0x80 {
                index -= 1
                steps += 1
            }
            if index >= 0 {
                let lead = bytes[index]
                let needed = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
                if needed > bytes.count - index { bytes.removeSubrange(index...) }
            }
        }
        return String(bytes: bytes, encoding: .utf8) != nil || bytes.isEmpty
    }

    /// A file's text when it is a text file of at most `maxBytes`: nil
    /// otherwise.
    static func textFile(_ url: URL, maxBytes: Int = textMaxBytes) -> String? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxBytes,
              let data = try? Data(contentsOf: url) else { return nil }
        return text(of: data)
    }

    /// The bytes as text, when they pass the text rule.
    static func text(of data: Data) -> String? {
        let isWhole = data.count <= textSniffBytes
        guard isText(data.prefix(textSniffBytes), isWhole: isWhole) else { return nil }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// Whether the file's first bytes pass the text rule (for deciding
    /// what an upload is without reading all of it).
    static func looksLikeText(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: textSniffBytes + 1)) ?? Data()
        return isText(prefix.prefix(textSniffBytes), isWhole: prefix.count <= textSniffBytes)
    }

    // MARK: - PDF

    /// Document info fields that go through the patterns.
    static let patternFields = ["Title", "Subject", "Keywords", "Creator", "Producer"]

    /// What the document info and XMP say: `fields` are "Author",
    /// "dc:creator" and the `patternFields`.
    static func metadataItems(_ fields: [String: String]) -> [Item] {
        var items: [Item] = []
        let author = fields["Author"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let creator = fields["dc:creator"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !author.isEmpty { items.append(Item(location: .metadata("Author"), authorName: author)) }
        if !creator.isEmpty, creator != author { items.append(Item(location: .metadata("dc:creator"), authorName: creator)) }
        for field in patternFields {
            guard let value = fields[field], !value.isEmpty else { continue }
            let kinds = SensitiveInfo.matches(in: value).map(\.kind)
            if !kinds.isEmpty { items.append(Item(location: .metadata(field), kinds: kinds)) }
        }
        return items
    }

    /// The text of each page (up to 200) and the metadata of a PDF of up to
    /// 50 MB, through the patterns. Nil when it can't be read.
    static func scanPDF(_ url: URL) -> [Item]? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= pdfMaxBytes,
              let document = PDFDocument(url: url) else { return nil }
        var items: [Item] = []
        for index in 0..<min(document.pageCount, pdfMaxPages) {
            guard let text = document.page(at: index)?.string, !text.isEmpty else { continue }
            let kinds = SensitiveInfo.matches(in: text).map(\.kind)
            if !kinds.isEmpty { items.append(Item(location: .page(index + 1), kinds: kinds)) }
        }
        var fields: [String: String] = [:]
        let attributes = document.documentAttributes ?? [:]
        let keys: [(PDFDocumentAttribute, String)] = [
            (.authorAttribute, "Author"), (.titleAttribute, "Title"), (.subjectAttribute, "Subject"),
            (.creatorAttribute, "Creator"), (.producerAttribute, "Producer"),
        ]
        for (key, name) in keys {
            if let value = attributes[key] as? String { fields[name] = value }
        }
        if let keywords = attributes[PDFDocumentAttribute.keywordsAttribute] {
            fields["Keywords"] = (keywords as? [String])?.joined(separator: ", ") ?? (keywords as? String)
        }
        if let creator = xmpCreator(url) { fields["dc:creator"] = creator }
        return items + metadataItems(fields)
    }

    /// The `dc:creator` names of the PDF's XMP packet, joined.
    static func xmpCreator(_ url: URL) -> String? {
        guard let document = CGPDFDocument(url as CFURL), let catalog = document.catalog else { return nil }
        var stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(catalog, "Metadata", &stream), let stream else { return nil }
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format) as Data?,
              let xml = String(data: data, encoding: .utf8) else { return nil }
        return xmpCreator(in: xml)
    }

    static func xmpCreator(in xml: String) -> String? {
        guard let open = xml.range(of: "<dc:creator"), let close = xml.range(of: "</dc:creator>", range: open.upperBound..<xml.endIndex) else { return nil }
        let block = String(xml[open.upperBound..<close.lowerBound])
        guard let expression = try? NSRegularExpression(pattern: #"<rdf:li[^>]*>([\s\S]*?)</rdf:li>"#) else { return nil }
        let names = expression.matches(in: block, range: NSRange(block.startIndex..., in: block)).compactMap { match in
            Range(match.range(at: 1), in: block).map { String(block[$0]).trimmingCharacters(in: .whitespacesAndNewlines) }
        }.filter { !$0.isEmpty }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    // MARK: - ZIP and folders

    /// What's in a ZIP of up to 500 MB (the first 2,000 entries). Nil when
    /// it isn't a ZIP that can be read.
    static func scanZIP(_ url: URL) -> [Item]? {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= zipMaxBytes,
              let reader = ZipArchiveReader(url: url) else { return nil }
        var items: [Item] = []
        var textBudget = zipTextTotalBytes
        for entry in reader.entries.prefix(zipMaxEntries) where !entry.isDirectory {
            if isSecretName(entry.name) {
                items.append(Item(location: .entry(entry.name), byName: true))
                continue
            }
            guard !entry.isEncrypted, entry.uncompressedSize <= zipEntryTextMaxBytes,
                  entry.uncompressedSize <= textBudget, !isArchiveName(entry.name) else { continue }
            guard let data = reader.data(of: entry) else { continue }
            textBudget -= data.count
            guard let text = text(of: data) else { continue }
            let kinds = SensitiveInfo.matches(in: text).map(\.kind)
            if !kinds.isEmpty { items.append(Item(location: .entry(entry.name), kinds: kinds)) }
        }
        return items
    }

    /// A folder Aktar is about to zip (or upload file by file): its files
    /// as `FolderUpload` lists them, by the same rules as a ZIP's entries.
    static func scanFolder(_ url: URL) -> [Item]? {
        guard let entries = try? FolderUpload.files(in: url, limit: zipMaxEntries) else { return nil }
        var items: [Item] = []
        var textBudget = zipTextTotalBytes
        for entry in entries {
            if isSecretName(entry.relativePath) {
                items.append(Item(location: .entry(entry.relativePath), byName: true))
                continue
            }
            guard !isArchiveName(entry.relativePath),
                  let size = (try? entry.fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])),
                  size.isRegularFile == true, let bytes = size.fileSize,
                  bytes <= zipEntryTextMaxBytes, bytes <= textBudget,
                  let data = try? Data(contentsOf: entry.fileURL) else { continue }
            textBudget -= data.count
            guard let text = text(of: data) else { continue }
            let kinds = SensitiveInfo.matches(in: text).map(\.kind)
            if !kinds.isEmpty { items.append(Item(location: .entry(entry.relativePath), kinds: kinds)) }
        }
        return items
    }

    /// Nested archives aren't opened (or read as text).
    private static func isArchiveName(_ path: String) -> Bool {
        let lower = path.lowercased()
        return [".zip", ".jar", ".apk", ".ipa", ".docx", ".xlsx", ".pptx", ".gz", ".7z", ".rar", ".tar"].contains { lower.hasSuffix($0) }
    }

    /// The entries **Leave Out These Files** takes out.
    static func leftOutPaths(_ items: [Item]) -> Set<String> {
        Set(items.compactMap { item in
            if case .entry(let path) = item.location { return path }
            return nil
        })
    }

    // MARK: - Summary

    /// The sheet's sentence: "report.pdf has 1 API key on page 3",
    /// "build.zip has .env and 2 API keys in config/app.yml".
    /// `locale` sets the list format (the tests use English); nil is the
    /// app's.
    static func summary(filename: String, items: [Item], locale: Locale? = nil) -> String {
        String(localized: "\(filename) has \(contents(items, locale: locale))")
    }

    static func list(_ parts: [String], locale: Locale? = nil) -> String {
        guard let locale else { return ListFormatter.localizedString(byJoining: parts) }
        let formatter = ListFormatter()
        formatter.locale = locale
        return formatter.string(from: parts) ?? parts.joined(separator: ", ")
    }

    /// What `summary` says after the file's name.
    static func contents(_ items: [Item], locale: Locale? = nil) -> String {
        var parts: [String] = []
        // Names first.
        let names = items.filter(\.byName).compactMap { item -> String? in
            if case .entry(let path) = item.location { return (path as NSString).lastPathComponent }
            return nil
        }
        if !names.isEmpty {
            if names.count > 3 {
                parts.append(contentsOf: names.prefix(3))
                parts.append(String(localized: "\(names.count - 3) more files"))
            } else {
                parts.append(contentsOf: names)
            }
        }
        // Pages.
        let pageItems = items.filter { if case .page = $0.location { true } else { false } }
        for (category, count) in counts(pageItems) {
            let pages = pageItems.filter { $0.categories.contains(category) }.compactMap { item -> Int? in
                if case .page(let page) = item.location { return page }
                return nil
            }
            parts.append(category.counted(count) + " " + pagesPhrase(pages, locale: locale))
        }
        // Entries read as text.
        let entryItems = items.filter { item in
            if case .entry = item.location { return !item.byName }
            return false
        }
        if !entryItems.isEmpty {
            let found = list(counts(entryItems).map { $0.0.counted($0.1) }, locale: locale)
            if entryItems.count == 1, case .entry(let path) = entryItems[0].location {
                parts.append(String(localized: "\(found) in \(path)"))
            } else {
                parts.append(String(localized: "\(found) in \(entryItems.count) files"))
            }
        }
        // Document info.
        let metadataItems = items.filter { if case .metadata = $0.location { true } else { false } }
        if !metadataItems.isEmpty {
            let found = list(counts(metadataItems).map { $0.0.counted($0.1) }, locale: locale)
            parts.append(String(localized: "\(found) in the document info"))
        }
        return list(parts, locale: locale)
    }

    /// "on page 3", "on pages 2 and 3", "on pages 1, 2, 3 and 4 more".
    static func pagesPhrase(_ pages: [Int], locale: Locale? = nil) -> String {
        let sorted = Array(Set(pages)).sorted()
        if sorted.count == 1 { return String(localized: "on page \(sorted[0])") }
        var shown = sorted.prefix(3).map { String($0) }
        if sorted.count > 3 { shown.append(String(localized: "\(sorted.count - 3) more pages")) }
        return String(localized: "on pages \(list(shown, locale: locale))")
    }

    static func counts(_ items: [Item]) -> [(SensitiveInfo.Category, Int)] {
        var counts: [SensitiveInfo.Category: Int] = [:]
        for item in items {
            for category in item.categories { counts[category, default: 0] += 1 }
        }
        return counts.keys.sorted().map { ($0, counts[$0] ?? 0) }
    }
}

/// Reads a ZIP's central directory and its stored or deflated entries,
/// enough for the sensitive info check (Zip64 sizes and offsets included;
/// no encryption, no multi-disk archives).
struct ZipArchiveReader {
    struct Entry {
        let name: String
        let method: UInt16
        let flags: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int

        var isDirectory: Bool { name.hasSuffix("/") }
        var isEncrypted: Bool { flags & 1 != 0 }
    }

    let data: Data
    let entries: [Entry]

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    init?(data: Data) {
        self.data = data
        guard let entries = Self.centralDirectory(data) else { return nil }
        self.entries = entries
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let base = data.startIndex + offset
        return UInt16(data[base]) | UInt16(data[base + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard let low = u16(data, offset), let high = u16(data, offset + 2) else { return nil }
        return UInt32(low) | UInt32(high) << 16
    }

    private static func u64(_ data: Data, _ offset: Int) -> UInt64? {
        guard let low = u32(data, offset), let high = u32(data, offset + 4) else { return nil }
        return UInt64(low) | UInt64(high) << 32
    }

    private static func centralDirectory(_ data: Data) -> [Entry]? {
        // The end of central directory record: within the last 64 KB + 22.
        let lowest = max(0, data.count - 65_557)
        var eocd = data.count - 22
        while eocd >= lowest, u32(data, eocd) != 0x0605_4B50 { eocd -= 1 }
        guard eocd >= lowest, var count = u16(data, eocd + 10).map(Int.init),
              var size = u32(data, eocd + 12).map(Int.init), var offset = u32(data, eocd + 16).map(Int.init) else { return nil }
        // Zip64: the locator sits right before the record.
        if count == 0xFFFF || size == 0xFFFF_FFFF || offset == 0xFFFF_FFFF,
           u32(data, eocd - 20) == 0x0706_4B50, let record = u64(data, eocd - 12).map(Int.init),
           u32(data, record) == 0x0606_4B50 {
            count = u64(data, record + 32).map(Int.init) ?? count
            size = u64(data, record + 40).map(Int.init) ?? size
            offset = u64(data, record + 48).map(Int.init) ?? offset
        }
        guard offset + size <= data.count else { return nil }
        var entries: [Entry] = []
        var cursor = offset
        for _ in 0..<min(count, SensitiveFiles.zipMaxEntries) {
            guard u32(data, cursor) == 0x0201_4B50,
                  let flags = u16(data, cursor + 8), let method = u16(data, cursor + 10),
                  var compressed = u32(data, cursor + 20).map(Int.init),
                  var uncompressed = u32(data, cursor + 24).map(Int.init),
                  let nameLength = u16(data, cursor + 28).map(Int.init),
                  let extraLength = u16(data, cursor + 30).map(Int.init),
                  let commentLength = u16(data, cursor + 32).map(Int.init),
                  var local = u32(data, cursor + 42).map(Int.init),
                  cursor + 46 + nameLength <= data.count else { return entries.isEmpty ? nil : entries }
            let nameStart = data.startIndex + cursor + 46
            let nameBytes = data[nameStart..<nameStart + nameLength]
            let name = String(data: nameBytes, encoding: .utf8) ?? String(decoding: nameBytes, as: UTF8.self)
            // Zip64 extra field: the sizes and offset that didn't fit.
            var extra = cursor + 46 + nameLength
            let extraEnd = extra + extraLength
            while extra + 4 <= extraEnd, let id = u16(data, extra), let length = u16(data, extra + 2).map(Int.init) {
                if id == 0x0001 {
                    var field = extra + 4
                    if uncompressed == 0xFFFF_FFFF, let value = u64(data, field) { uncompressed = Int(value); field += 8 }
                    if compressed == 0xFFFF_FFFF, let value = u64(data, field) { compressed = Int(value); field += 8 }
                    if local == 0xFFFF_FFFF, let value = u64(data, field) { local = Int(value) }
                }
                extra += 4 + length
            }
            entries.append(Entry(name: name, method: method, flags: flags, compressedSize: compressed,
                                 uncompressedSize: uncompressed, localHeaderOffset: local))
            cursor += 46 + nameLength + extraLength + commentLength
        }
        return entries
    }

    /// The entry's bytes, stored or deflated; nil for other methods or a
    /// damaged entry.
    func data(of entry: Entry) -> Data? {
        let local = entry.localHeaderOffset
        guard Self.u32(data, local) == 0x0403_4B50,
              let nameLength = Self.u16(data, local + 26).map(Int.init),
              let extraLength = Self.u16(data, local + 28).map(Int.init) else { return nil }
        let start = local + 30 + nameLength + extraLength
        guard start + entry.compressedSize <= data.count else { return nil }
        let compressed = data[(data.startIndex + start)..<(data.startIndex + start + entry.compressedSize)]
        switch entry.method {
        case 0:
            return Data(compressed)
        case 8:
            guard entry.uncompressedSize > 0 else { return Data() }
            var output = Data(count: entry.uncompressedSize)
            let written = output.withUnsafeMutableBytes { target in
                compressed.withUnsafeBytes { source in
                    compression_decode_buffer(
                        target.bindMemory(to: UInt8.self).baseAddress!, entry.uncompressedSize,
                        source.bindMemory(to: UInt8.self).baseAddress!, entry.compressedSize,
                        nil, COMPRESSION_ZLIB
                    )
                }
            }
            guard written == entry.uncompressedSize else { return nil }
            return output
        default:
            return nil
        }
    }
}
