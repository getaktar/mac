import Darwin
import Foundation

/// A folder on this Mac as a destination (docs/more-destinations.md,
/// "Local folder"): a folder a web server serves, iCloud Drive, a Dropbox
/// or Google Drive folder, a mounted NAS share. Files are copied in (a
/// clone on APFS) as a part file and renamed over the target, exclusively
/// when "only if new". Links are the Public Base URL + key, or the file's
/// `file://` URL without one.
///
/// The sandbox only lets Aktar into a folder picked in an open panel: the
/// destination keeps its security-scoped bookmark (`folderBookmark`), which
/// every operation resolves.
final class LocalFolderBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    /// Tests use a folder directly, without a bookmark.
    private let fixedRoot: URL?

    /// Told when a stale bookmark was made again, so the destination keeps
    /// the fresh one. Set once by the app at launch.
    nonisolated(unsafe) static var onStaleBookmark: (@Sendable (UUID, String) -> Void)?

    init(config: DestinationConfig, root: URL? = nil) {
        self.config = config
        fixedRoot = root
    }

    static let partSuffix = ".aktar-part"

    // MARK: - The folder

    /// The folder, open for the length of `body`.
    private func withRoot<T>(_ body: (URL) throws -> T) throws -> T {
        let (root, scoped) = try openRoot()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        return try body(root)
    }

    private func openRoot() throws -> (URL, Bool) {
        if let fixedRoot { return (fixedRoot, false) }
        let fileManager = FileManager.default
        if let bookmark = config.folderBookmark.flatMap({ Data(base64Encoded: $0) }) {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) else {
                throw cantOpen
            }
            let scoped = url.startAccessingSecurityScopedResource()
            var isFolder: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                throw cantOpen
            }
            if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                Self.onStaleBookmark?(config.id, fresh.base64EncodedString())
            }
            return (url, scoped)
        }
        // No bookmark (a destination made on another computer): the path
        // as it is, which the sandbox only allows inside Aktar's own folders.
        let url = URL(fileURLWithPath: config.endpoint, isDirectory: true)
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue else { throw cantOpen }
        return (url, false)
    }

    var cantOpen: StorageError {
        .unknown(String(localized: "Aktar can\u{2019}t open \(config.endpoint). Choose the folder again."))
    }

    private func fileURL(_ key: String, in root: URL) throws -> URL {
        guard REST.isSafeKey(key) else { throw REST.unsafeKey }
        return root.appendingPathComponent(key, isDirectory: key.hasSuffix("/"))
    }

    // MARK: - Test Connection

    /// The folder is there and takes a file (`.aktar-test`, written and
    /// removed); with a Public Base URL, the usual test file, link check
    /// and delete.
    func testConnection() async throws -> ConnectionResult {
        try withRoot { root in
            let probe = root.appendingPathComponent(".aktar-test")
            do {
                try Data("aktar".utf8).write(to: probe)
                try? FileManager.default.removeItem(at: probe)
            } catch {
                throw StorageError.unknown(String(localized: "Aktar can\u{2019}t write to this folder."))
            }
        }
        var publicLink: PublicLinkCheck?
        if !config.publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let file = try REST.testPNG()
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let key = "aktar-test-\(UUID().uuidString.prefix(8)).png"
            let result = try await upload(fileURL: file, objectKey: key, contentType: "image/png", onlyIfNew: true, progress: nil)
            publicLink = await REST.probe(result.publicURL)
            try? await delete(objectKey: key)
        }
        return ConnectionResult(bucketReachable: true, writable: true, publicLink: publicLink)
    }

    // MARK: - Writing

    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        guard !objectKey.hasSuffix("/") else { throw REST.unsafeKey }
        await progress?(0)
        let size = try S3Provider.fileSize(of: fileURL)
        let link = try withRoot { root -> URL in
            let target = try self.fileURL(objectKey, in: root)
            try Self.place(target: target, onlyIfNew: onlyIfNew) { part in
                try FileManager.default.copyItem(at: fileURL, to: part)
            }
            return self.link(key: objectKey, root: root)
        }
        await progress?(1)
        return UploadResult(objectKey: objectKey, publicURL: link, byteSize: Int(size))
    }

    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws {
        try withRoot { root in
            let target = try fileURL(objectKey, in: root)
            try Self.place(target: target, onlyIfNew: false) { part in
                try data.write(to: part)
            }
        }
    }

    /// Writes the file next to `target` as `.<name>.aktar-part` with
    /// `write`, then renames it over the target (exclusively for
    /// `onlyIfNew`, which throws `alreadyExists` for a taken name). The
    /// part file is removed when anything fails.
    static func place(target: URL, onlyIfNew: Bool, write: (URL) throws -> Void) throws {
        let fileManager = FileManager.default
        let folder = target.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent("." + target.lastPathComponent + partSuffix)
        try? fileManager.removeItem(at: part)
        do {
            try write(part)
            try rename(part, to: target, exclusive: onlyIfNew)
        } catch {
            try? fileManager.removeItem(at: part)
            throw error
        }
    }

    /// `rename(2)`, or `renamex_np` with `RENAME_EXCL`, which fails with
    /// EEXIST instead of replacing.
    static func rename(_ source: URL, to target: URL, exclusive: Bool) throws {
        let result = source.withUnsafeFileSystemRepresentation { from in
            target.withUnsafeFileSystemRepresentation { to -> Int32 in
                guard let from, let to else { return -1 }
                return exclusive ? renamex_np(from, to, UInt32(RENAME_EXCL)) : Darwin.rename(from, to)
            }
        }
        guard result == 0 else {
            let code = errno
            if code == EEXIST { throw StorageError.alreadyExists }
            throw error(errno: code)
        }
    }

    private static func error(errno code: Int32) -> StorageError {
        switch code {
        case EACCES, EPERM, EROFS: return .writeNotAllowed
        case ENOSPC, EDQUOT: return .outOfSpace
        default: return .unknown(String(cString: strerror(code)))
        }
    }

    // MARK: - Reading

    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        try withRoot { root in
            let url = try fileURL(key, in: root)
            guard let info = Self.info(url), !info.isFolder else { return nil }
            guard info.size <= maxBytes else { throw StorageError.unknown("The object is too large.") }
            return (try Data(contentsOf: url), info.modified)
        }
    }

    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool {
        try withRoot { root in
            let url = try fileURL(key, in: root)
            guard let info = Self.info(url), !info.isFolder else { return false }
            guard info.size <= maxBytes else { throw StorageError.unknown("The object is too large.") }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: url, to: destination)
            return true
        }
    }

    func objectExists(key: String) async throws -> Bool {
        try await objectInfo(key: key) != nil
    }

    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? {
        try withRoot { root in
            guard let info = Self.info(try fileURL(key, in: root)), !info.isFolder else { return nil }
            return (info.size, info.modified)
        }
    }

    private static func info(_ url: URL) -> (isFolder: Bool, size: Int64, modified: Date?)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let isFolder = attributes[.type] as? FileAttributeType == .typeDirectory
        return (isFolder, (attributes[.size] as? NSNumber)?.int64Value ?? 0, attributes[.modificationDate] as? Date)
    }

    func list(prefix: String, continuationToken: String?) async throws -> BucketListing {
        try withRoot { root in
            let folder = WebDAVBackend.folder(of: prefix)
            var folders: [String] = []
            var objects: [BucketObject] = []
            for entry in Self.entries(in: folder.isEmpty ? root : try fileURL(folder, in: root), folderKey: folder) where entry.key.hasPrefix(prefix) && entry.key != prefix {
                if entry.isFolder { folders.append(entry.key) } else { objects.append(BucketObject(key: entry.key, size: entry.size, lastModified: entry.modified)) }
            }
            return BucketListing(prefix: prefix, folders: folders.sorted(), objects: objects.sorted { $0.key < $1.key }, nextContinuationToken: nil)
        }
    }

    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing {
        try withRoot { root in
            var pending = [WebDAVBackend.folder(of: prefix)]
            var folders: [String] = []
            var objects: [BucketObject] = []
            while !pending.isEmpty {
                let folder = pending.removeFirst()
                for entry in Self.entries(in: folder.isEmpty ? root : try fileURL(folder, in: root), folderKey: folder) {
                    if entry.isFolder {
                        if entry.key.hasPrefix(prefix) { folders.append(entry.key) }
                        if entry.key.hasPrefix(prefix) || prefix.hasPrefix(entry.key) { pending.append(entry.key) }
                    } else if entry.key.hasPrefix(prefix) {
                        objects.append(BucketObject(key: entry.key, size: entry.size, lastModified: entry.modified))
                    }
                }
            }
            return BucketListing(prefix: prefix, folders: folders, objects: objects, nextContinuationToken: nil)
        }
    }

    struct Entry: Equatable {
        let key: String
        let isFolder: Bool
        let size: Int64
        let modified: Date?
    }

    /// A folder's entries as keys: dot files and part files left out, an
    /// iCloud placeholder (`.<name>.icloud`) listed as `<name>`.
    static func entries(in url: URL, folderKey: String) -> [Entry] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let contents = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) else { return [] }
        var entries: [Entry] = []
        for item in contents {
            var name = item.lastPathComponent
            let values = try? item.resourceValues(forKeys: Set(keys))
            let isFolder = values?.isDirectory ?? false
            if name.hasPrefix(".") {
                guard !isFolder, name.hasSuffix(".icloud"), name.count > ".icloud".count + 1 else { continue }
                name = String(name.dropFirst().dropLast(".icloud".count))
            }
            if name.hasSuffix(partSuffix) { continue }
            entries.append(Entry(
                key: folderKey + name + (isFolder ? "/" : ""),
                isFolder: isFolder,
                size: isFolder ? 0 : Int64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate
            ))
        }
        return entries.sorted { $0.key < $1.key }
    }

    // MARK: - Changing

    /// A file that's gone counts as deleted; a folder only goes when empty.
    func delete(objectKey: String) async throws {
        try withRoot { root in
            let url = try fileURL(objectKey, in: root)
            if objectKey.hasSuffix("/") {
                guard (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.isEmpty == true else { return }
            }
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                return
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                return
            }
        }
    }

    func delete(objectKeys: [String]) async throws {
        for key in objectKeys { try await delete(objectKey: key) }
    }

    /// A clone or copy, with the part-file rule.
    func copy(from sourceKey: String, to destinationKey: String) async throws {
        try withRoot { root in
            let source = try fileURL(sourceKey, in: root)
            let target = try fileURL(destinationKey, in: root)
            try Self.place(target: target, onlyIfNew: false) { part in
                try FileManager.default.copyItem(at: source, to: part)
            }
        }
    }

    /// A rename (a copy and a delete across volumes, which `moveItem` does).
    func move(from sourceKey: String, to destinationKey: String) async throws {
        try withRoot { root in
            let source = try fileURL(sourceKey, in: root)
            let target = try fileURL(destinationKey, in: root)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: source, to: target)
        }
    }

    func createFolder(prefix: String) async throws {
        try withRoot { root in
            try FileManager.default.createDirectory(at: try fileURL(prefix.hasSuffix("/") ? prefix : prefix + "/", in: root), withIntermediateDirectories: true)
        }
    }

    /// The Public Base URL + key, or the file's own `file://` URL.
    func publicURL(for objectKey: String) -> URL? {
        link(key: objectKey, root: fixedRoot ?? URL(fileURLWithPath: config.endpoint, isDirectory: true))
    }

    private func link(key: String, root: URL) -> URL {
        if !config.publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let url = PublicURLResolver.resolve(baseURL: config.publicBaseURL, objectKey: key) {
            return url
        }
        return root.appendingPathComponent(key)
    }

    // MARK: - Checks

    /// Whether a destination folder is inside a watched folder or holds
    /// one: Aktar would upload its own uploads again.
    static func overlapsWatchedFolder(_ path: String, watched: [String]) -> Bool {
        let folder = standardized(path)
        return watched.contains { other in
            let watchedFolder = standardized(other)
            return folder.hasPrefix(watchedFolder) || watchedFolder.hasPrefix(folder)
        }
    }

    /// The path resolved, with a trailing slash so `/a/b` isn't inside `/a/bc`.
    private static func standardized(_ path: String) -> String {
        let resolved = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        return resolved.hasSuffix("/") ? resolved : resolved + "/"
    }

    /// Whether `path` is in iCloud Drive or another synced folder, for the
    /// form's note.
    static func isSyncedFolder(_ path: String) -> Bool {
        path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
    }
}
