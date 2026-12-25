import AppKit
import Foundation
import Observation

/// Live, folder-by-folder view of one destination's bucket. S3 has no real
/// folders, so a "folder" is a key prefix ending in "/", listed one level at
/// a time with a "/" delimiter and paged 1000 keys per request.
@MainActor
@Observable
final class BucketBrowserModel {
    let destination: DestinationConfig
    /// The thumbnail folders in this bucket (see
    /// `ThumbnailKeys.bucketPrefixes`), asked for each time, since another
    /// destination on the same bucket can change them.
    @ObservationIgnored let thumbnailPrefixes: @MainActor () -> [String]

    private(set) var prefix = ""
    private(set) var folders: [String] = []
    private(set) var objects: [BucketObject] = []
    private(set) var nextContinuationToken: String?
    private(set) var isLoading = false
    private(set) var loadError: String?
    private(set) var hasLoaded = false
    private(set) var busyKeys: Set<String> = []

    var selection: Set<String> = []
    var searchText = ""
    var searchScope: SearchScope = .bucket

    enum SearchScope: Hashable {
        case bucket
        case folder
    }

    // Search results. S3 can't search server-side, so a search lists every
    // key in scope page by page and matches names locally; the keys are kept
    // so refining the query doesn't list the bucket again.
    private(set) var searchResults: [BucketObject] = []
    private(set) var searchFolderResults: [String] = []
    private(set) var isSearching = false
    private(set) var searchScannedCount = 0
    private(set) var searchComplete = false
    private(set) var searchError: String?
    /// Bumped when the index is thrown away (Refresh), so a search that's
    /// showing restarts on fresh data.
    private(set) var searchGeneration = 0
    static let maxSearchResults = 2000
    /// An error from an action (delete, rename, new folder), shown as an alert.
    var actionError: String?

    @ObservationIgnored private var provider: (any StorageBackend)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var temporaryURLs: [String: (url: URL, expires: Date)] = [:]
    @ObservationIgnored private var searchIndex: SearchIndex?
    @ObservationIgnored private var appliedQuery = ""
    @ObservationIgnored private var uploadsTask: Task<Void, Never>?

    private struct SearchIndex {
        let prefix: String
        var objects: [BucketObject] = []
        var folders: Set<String> = []
        var nextContinuationToken: String?
        var isComplete = false
    }

    init(destination: DestinationConfig, thumbnailPrefixes: @escaping @MainActor () -> [String] = { [] }) {
        self.destination = destination
        self.thumbnailPrefixes = thumbnailPrefixes
        // Listened to here rather than in the view, so a browser that isn't
        // on screen (History is) still learns about uploads to its bucket
        // and doesn't show an old listing when it's opened again.
        let id = destination.id
        uploadsTask = Task { [weak self] in
            for await notification in NotificationCenter.default.notifications(named: .aktarUploadSucceeded) {
                guard notification.object as? UUID == id,
                      let key = notification.userInfo?["objectKey"] as? String else { continue }
                let byteSize = notification.userInfo?["byteSize"] as? Int64 ?? 0
                guard let self else { return }
                self.uploadFinished(objectKey: key, byteSize: byteSize)
            }
        }
    }

    deinit {
        uploadsTask?.cancel()
    }

    // MARK: - Listing

    var isSearchActive: Bool { !searchQuery.isEmpty }

    private var searchQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Where a search looks: the whole bucket, or the open folder and
    /// everything below it.
    var searchPrefix: String { searchScope == .folder ? prefix : "" }

    var visibleFolders: [String] { isSearchActive ? searchFolderResults : folders }

    var visibleObjects: [BucketObject] { isSearchActive ? searchResults : objects }

    var selectedObjects: [BucketObject] {
        visibleObjects.filter { selection.contains($0.key) }
    }

    func object(forKey key: String) -> BucketObject? {
        visibleObjects.first { $0.key == key } ?? objects.first { $0.key == key }
    }

    /// Breadcrumb entries from the bucket root down to the current folder.
    var breadcrumbs: [(name: String, prefix: String)] {
        var result: [(String, String)] = [(destination.storageRootName, "")]
        var running = ""
        for component in prefix.split(separator: "/") {
            running += component + "/"
            result.append((String(component), running))
        }
        return result
    }

    var parentPrefix: String? {
        guard !prefix.isEmpty else { return nil }
        return Self.parent(ofFolder: prefix)
    }

    func loadIfNeeded() {
        guard !hasLoaded, !isLoading else { return }
        reload()
    }

    func open(_ newPrefix: String) {
        prefix = newPrefix
        selection = []
        searchText = ""
        reload()
    }

    /// Reloads the open folder and forgets what search has listed so far.
    func refresh() {
        searchIndex = nil
        searchGeneration += 1
        reload()
    }

    func reload() {
        loadTask?.cancel()
        folders = []
        objects = []
        nextContinuationToken = nil
        load(continuationToken: nil)
    }

    func loadMore() {
        guard let nextContinuationToken, !isLoading else { return }
        load(continuationToken: nextContinuationToken)
    }

    private func load(continuationToken: String?) {
        isLoading = true
        loadError = nil
        let requestedPrefix = prefix
        loadTask = Task {
            defer {
                if requestedPrefix == prefix { isLoading = false }
            }
            do {
                let listing = try await storage().list(prefix: requestedPrefix, continuationToken: continuationToken)
                guard !Task.isCancelled, requestedPrefix == prefix else { return }
                // History sync's folder is hidden like thumbnail folders.
                let hidden = thumbnailPrefixes() + [SyncLayout.rootPrefix]
                // The trash has a view of its own (docs/trash.md).
                folders += listing.folders.filter { !ThumbnailKeys.isHiddenFolder($0, prefixes: hidden) && $0 != Trash.prefix }
                objects += listing.objects.filter { !ThumbnailKeys.isThumbnail($0.key, prefixes: hidden) && !Trash.isTrashKey($0.key) }
                nextContinuationToken = listing.nextContinuationToken
                hasLoaded = true
            } catch {
                guard !Task.isCancelled, requestedPrefix == prefix else { return }
                loadError = Self.message(for: error)
            }
        }
    }

    /// Reloads the current folder when an upload lands in it, and adds the
    /// new object to the search index.
    func uploadFinished(objectKey: String, byteSize: Int64) {
        addToSearchIndex(BucketObject(key: objectKey, size: byteSize, lastModified: .now))
        guard Self.parent(ofKey: objectKey) == prefix else { return }
        reload()
    }

    // MARK: - Search

    func runSearch() async {
        let query = searchQuery
        guard !query.isEmpty else {
            searchResults = []
            searchFolderResults = []
            isSearching = false
            searchError = nil
            return
        }
        let scopePrefix = searchPrefix
        if searchIndex?.prefix != scopePrefix {
            searchIndex = SearchIndex(prefix: scopePrefix)
        }
        searchError = nil
        applySearch(query)
        guard searchIndex?.isComplete == false else {
            isSearching = false
            return
        }

        isSearching = true
        do {
            while let index = searchIndex, index.prefix == scopePrefix, !index.isComplete {
                let page = try await storage().listRecursively(prefix: scopePrefix, continuationToken: index.nextContinuationToken)
                guard !Task.isCancelled, searchIndex?.prefix == scopePrefix,
                      searchIndex?.nextContinuationToken == index.nextContinuationToken else { return }
                // History sync's folder is hidden like thumbnail folders.
                let hidden = thumbnailPrefixes() + [SyncLayout.rootPrefix]
                let objects = page.objects.filter { !ThumbnailKeys.isThumbnail($0.key, prefixes: hidden) && !Trash.isTrashKey($0.key) }
                searchIndex?.objects += objects
                searchIndex?.folders.formUnion(page.folders.filter { !ThumbnailKeys.isHiddenFolder($0, prefixes: hidden) && !Trash.isTrashKey($0) })
                for object in objects {
                    searchIndex?.folders.formUnion(Self.folders(containing: object.key, under: scopePrefix))
                }
                searchIndex?.nextContinuationToken = page.nextContinuationToken
                searchIndex?.isComplete = page.nextContinuationToken == nil
                applySearch(query, newObjects: objects)
            }
        } catch {
            guard !Task.isCancelled else { return }
            searchError = Self.message(for: error)
        }
        if !Task.isCancelled { isSearching = false }
    }

    /// Matches `query` against the index. With `newObjects`, only that page
    /// is matched and appended, so a long scan doesn't rescan what it has.
    private func applySearch(_ query: String, newObjects: [BucketObject]? = nil) {
        guard let index = searchIndex else { return }
        let matches: (BucketObject) -> Bool = { $0.name.localizedStandardContains(query) }
        if let newObjects, query == appliedQuery {
            let room = Self.maxSearchResults - searchResults.count
            if room > 0 { searchResults += newObjects.lazy.filter(matches).prefix(room) }
        } else {
            searchResults = Array(index.objects.lazy.filter(matches).prefix(Self.maxSearchResults))
        }
        appliedQuery = query
        searchFolderResults = index.folders
            .filter { Self.displayName(ofFolder: $0).localizedStandardContains(query) }
            .sorted()
        searchScannedCount = index.objects.count
        searchComplete = index.isComplete
    }

    private func addToSearchIndex(_ object: BucketObject) {
        guard var index = searchIndex, object.key.hasPrefix(index.prefix) else { return }
        index.objects.removeAll { $0.key == object.key }
        index.objects.append(object)
        index.folders.formUnion(Self.folders(containing: object.key, under: index.prefix))
        searchIndex = index
        if isSearchActive { applySearch(searchQuery) }
    }

    private func removeFromSearchIndex(key: String) {
        searchIndex?.objects.removeAll { $0.key == key }
        searchResults.removeAll { $0.key == key }
        searchScannedCount = searchIndex?.objects.count ?? 0
    }

    /// The folders between `prefix` and `key`, e.g. "a/" and "a/b/" for
    /// "a/b/c.png" under the bucket root.
    private static func folders(containing key: String, under prefix: String) -> [String] {
        guard key.hasPrefix(prefix) else { return [] }
        var result: [String] = []
        var running = prefix
        let components = key.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).dropLast()
        for component in components {
            running += component + "/"
            result.append(running)
        }
        return result
    }

    // MARK: - Links

    /// Nil when the destination's Public Base URL isn't valid.
    func publicURL(for key: String) -> URL? {
        PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: key)
    }

    /// Opens the object's public link, or beeps when there's none.
    func openPublicURL(for key: String) {
        guard destination.capabilities.keyLinks else {
            askForLinks([key]) { urls in if let url = urls.first { NSWorkspace.shared.open(url) } }
            return
        }
        guard let url = publicURL(for: key) else { return NSSound.beep() }
        NSWorkspace.shared.open(url)
    }

    /// Copies one line per key, as `format` makes it from the link, or
    /// beeps when the links can't be made.
    func copyPublicURLs(_ keys: [String], format: @escaping (URL, String) -> String = { url, _ in url.absoluteString }) {
        guard destination.capabilities.keyLinks else {
            askForLinks(keys) { urls in
                ClipboardService.copy(zip(urls, keys).map { format($0, $1) }.joined(separator: "\n"))
            }
            return
        }
        let lines = keys.compactMap { key in publicURL(for: key).map { format($0, key) } }
        guard !lines.isEmpty, lines.count == keys.count else { return NSSound.beep() }
        ClipboardService.copy(lines.joined(separator: "\n"))
    }

    /// Where a link is a request (a Nextcloud share, a pCloud public link):
    /// the rows spin while the service makes them, then `done` gets them in
    /// order. A failure is shown as the action's error.
    private func askForLinks(_ keys: [String], done: @escaping @MainActor ([URL]) -> Void) {
        guard !keys.isEmpty else { return NSSound.beep() }
        busyKeys.formUnion(keys)
        Task {
            defer { busyKeys.subtract(keys) }
            do {
                let storage = try storage()
                var urls: [URL] = []
                for key in keys { urls.append(try await storage.link(for: key)) }
                done(urls)
            } catch {
                actionError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// A presigned link. Previews use these too (cached for most of their
    /// lifetime), so they work for private buckets and misconfigured public
    /// base URLs alike.
    func temporaryURL(for key: String, validFor seconds: Int64) async throws -> URL {
        guard let signer = try storage().s3(for: \.temporaryLinks) else { throw StorageError.unsupported }
        return try await signer.temporaryURL(for: key, expiresIn: seconds)
    }

    /// Where previews and Open load from: a presigned link, or for a kind
    /// of storage without them (WebDAV, SFTP) the public one, or a copy
    /// downloaded through the destination when that doesn't load.
    func previewURL(for key: String) async -> URL? {
        guard destination.capabilities.temporaryLinks else {
            let object = objects.first { $0.key == key }
            let name = (key as NSString).lastPathComponent
            return await BackendPreview.url(
                for: key,
                destination: destination,
                publicURL: publicURL(for: key),
                size: object?.size,
                modified: object?.lastModified,
                media: MediaPreview.canPlay(filename: name)
            )
        }
        if let cached = temporaryURLs[key], cached.expires > .now { return cached.url }
        guard let url = try? await temporaryURL(for: key, validFor: 3600) else { return nil }
        temporaryURLs[key] = (url, Date.now.addingTimeInterval(3000))
        return url
    }

    // MARK: - Actions

    /// Uploads into the current folder under each file's own name, adding
    /// " 2", " 3"… when that name is already taken so nothing is overwritten.
    /// A folder keeps its structure here, like copying it in Finder, and
    /// packages (a Keynote document) go up as a ZIP.
    func upload(_ fileURLs: [URL], source: UploadSource, using uploadManager: UploadManager) {
        let targetPrefix = prefix
        Task {
            var inputs: [UploadInput] = []
            var claimed = Set<String>()
            for fileURL in fileURLs {
                do {
                    var files: [(url: URL, folder: String, name: String)] = []
                    let isPackage = (try? fileURL.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                    if FolderUpload.isFolder(fileURL), !isPackage {
                        let root = targetPrefix + fileURL.lastPathComponent + "/"
                        for entry in try FolderUpload.files(in: fileURL) {
                            let directory = (entry.relativePath as NSString).deletingLastPathComponent
                            files.append((entry.fileURL, directory.isEmpty ? root : root + directory + "/", entry.fileURL.lastPathComponent))
                        }
                    } else {
                        files.append((fileURL, targetPrefix, fileURL.lastPathComponent))
                    }
                    for file in files {
                        let isZip = FolderUpload.isFolder(file.url)
                        let name = isZip ? file.name + ".zip" : file.name
                        let key = try await availableKey(for: name, in: file.folder, excluding: claimed)
                        claimed.insert(key)
                        inputs.append(UploadInput(
                            fileURL: file.url,
                            originalFilename: name,
                            source: source,
                            objectKey: key
                        ))
                    }
                } catch {
                    actionError = Self.message(for: error)
                    return
                }
            }
            uploadManager.upload(inputs, to: destination)
        }
    }

    func createFolder(named rawName: String) async {
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let problem = ObjectKeyGenerator.problem(withUserKey: name, allowsTrailingSlash: true) {
            actionError = problem.errorDescription
            return
        }
        while name.hasSuffix("/") { name.removeLast() }
        guard !name.isEmpty else { return }
        let folder = prefix + name + "/"
        do {
            try await storage().createFolder(prefix: folder)
            if !folders.contains(folder) {
                folders.append(folder)
                folders.sort()
            }
            if let index = searchIndex, folder.hasPrefix(index.prefix) {
                searchIndex?.folders.insert(folder)
                if isSearchActive { applySearch(searchQuery) }
            }
        } catch {
            actionError = Self.message(for: error)
        }
    }

    func delete(_ keys: [String], repository: UploadRepository, shortLinks: ShortLinkService) async {
        for key in keys {
            busyKeys.insert(key)
            defer { busyKeys.remove(key) }
            do {
                try await deleteObject(key, repository: repository, shortLinks: shortLinks)
            } catch {
                actionError = Self.message(for: error)
                return
            }
        }
    }

    /// Deletes one object the way the browser does: to the trash when the
    /// destination keeps one, else for good, with what history knows of
    /// it. Clean Up deletes through here too (docs/bucket-cleanup.md).
    func deleteObject(_ key: String, repository: UploadRepository, shortLinks: ShortLinkService) async throws {
        let storage = try storage()
        if destination.usesTrash, let manager = AppState.current?.uploadManager {
            // To the trash, its history entries with it (docs/trash.md).
            try await manager.trashObject(key: key, destination: destination, provider: storage)
        } else {
            let galleries = AppState.current?.uploadManager.galleries
            var lost = galleries?.lost(key: key, destination: destination)
            // Only this object goes, not a page it was the last file of.
            lost?.takesPage = false
            try await BucketThumbnails.delete(for: key, prefixes: thumbnailPrefixes(), provider: storage)
            try await storage.delete(objectKey: key)
            RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: key)
            let records = repository.records(key: key, destinationID: destination.id)
            for record in records {
                shortLinks.cleanUpAfterFileDeleted(uploadID: record.id, destination: destination, filename: record.localFilename)
                // Its captions (docs/local-transcripts.md).
                if let vtt = record.transcriptKey { try? await storage.delete(objectKey: vtt) }
            }
            // What Edge kept about it, records or not (their page stays:
            // the browser deletes only this object).
            AppState.current?.uploadManager.forgetDeletedKeyOnEdge(key, records: records, destination: destination, provider: storage)
            repository.objectDeleted(key: key, destinationID: destination.id)
            if let lost { await galleries?.update(lost: lost) }
        }
        objects.removeAll { $0.key == key }
        removeFromSearchIndex(key: key)
        selection.remove(key)
    }

    /// The destination's storage, for Clean Up's listing and downloads.
    func backend() throws -> any StorageBackend {
        try storage()
    }

    static func errorMessage(_ error: Error) -> String {
        message(for: error)
    }

    /// What moving `object` means for the short links of its uploads; the
    /// view warns first for `.warn`.
    func shortLinkMovePlan(for object: BucketObject, repository: UploadRepository, shortLinks: ShortLinkService) -> ShortLinkRules.MovePlan {
        shortLinks.movePlan(key: object.key, destination: destination, records: repository.records(key: object.key, destinationID: destination.id))
    }

    /// Renames or moves an object: `newKey` is a full key, so changing the
    /// folder part moves it. S3 does this as a copy followed by a delete.
    /// Short links of its uploads (rule 7) are pointed at the new key in
    /// between when the provider can; if that fails, the old object stays
    /// so they keep working. A provider that can't was warned about, and
    /// its links are marked orphaned.
    func move(_ object: BucketObject, to rawKey: String, repository: UploadRepository, shortLinks: ShortLinkService) async {
        let newKey = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newKey.isEmpty, newKey != object.key else { return }
        if let problem = ObjectKeyGenerator.problem(withUserKey: newKey) {
            actionError = problem.errorDescription
            return
        }
        if newKey.hasSuffix("/") {
            actionError = String(localized: "Enter a file name after the last \u{201C}/\u{201D}.")
            return
        }
        if ThumbnailKeys.isThumbnail(newKey, prefixes: thumbnailPrefixes()) {
            actionError = String(localized: "That folder holds this bucket\u{2019}s thumbnails. Pick another one.")
            return
        }
        busyKeys.insert(object.key)
        defer { busyKeys.remove(object.key) }
        do {
            let storage = try storage()
            if try await storage.objectExists(key: newKey) {
                actionError = String(localized: "An object named \u{201C}\(newKey)\u{201D} already exists.")
                return
            }
            let prefixes = thumbnailPrefixes()
            let records = repository.records(key: object.key, destinationID: destination.id)
            let plan = shortLinks.movePlan(key: object.key, destination: destination, records: records)
            // A rename on the server where there is one (SFTP), unless
            // short links may have to keep pointing at the old file.
            // A share that follows its file (Nextcloud, pCloud) keeps
            // working after a rename, so it's renamed whatever the plan.
            let renames = destination.capabilities.rename && (plan != .update || !destination.capabilities.keyLinks)
            if renames {
                try await storage.move(from: object.key, to: newKey)
            } else {
                try await storage.copy(from: object.key, to: newKey)
            }
            await BucketThumbnails.copy(from: object.key, to: newKey, prefixes: prefixes, provider: storage)
            var keepsOld = false
            if plan == .update, destination.capabilities.keyLinks, let newURL = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: newKey) {
                keepsOld = !(await shortLinks.updateTargets(of: records, to: newURL, destination: destination))
            }
            if !keepsOld {
                try await BucketThumbnails.delete(for: object.key, prefixes: prefixes, provider: storage)
                if !renames { try await storage.delete(objectKey: object.key) }
                RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: object.key)
            }
            if plan == .warn { shortLinks.orphanLinks(of: records) }
            repository.objectMoved(
                from: object.key,
                to: newKey,
                destination: destination,
                rulesActive: ExpiryRuleStore.shared.isActive(destination.id)
            )
            addToSearchIndex(BucketObject(key: newKey, size: object.size, lastModified: .now))
            if keepsOld {
                actionError = String(localized: "The file was copied to \u{201C}\(newKey)\u{201D}, but its short link couldn\u{2019}t be updated, so the original file was kept where it was. The short link may still point there.")
            } else {
                temporaryURLs[object.key] = nil
                objects.removeAll { $0.key == object.key }
                removeFromSearchIndex(key: object.key)
                selection.remove(object.key)
            }
            if Self.parent(ofKey: newKey) == prefix {
                objects.append(BucketObject(key: newKey, size: object.size, lastModified: .now))
                objects.sort { $0.key < $1.key }
                selection = [newKey]
            } else {
                let folder = Self.topLevelFolder(of: newKey, under: prefix)
                if let folder, !folders.contains(folder) {
                    folders.append(folder)
                    folders.sort()
                }
            }
        } catch {
            actionError = Self.message(for: error)
        }
    }

    // MARK: - Helpers

    private func storage() throws -> any StorageBackend {
        if let provider { return provider }
        let credentials = try KeychainService.load(for: destination.id)
        let provider = StorageBackends.make(config: destination, credentials: credentials)
        self.provider = provider
        return provider
    }

    private func availableKey(for filename: String, in folder: String, excluding claimed: Set<String>) async throws -> String {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = folder + filename
        var counter = 2
        while true {
            if !claimed.contains(candidate), try await !storage().objectExists(key: candidate) {
                return candidate
            }
            guard counter < 1000 else { return candidate }
            candidate = folder + Self.numbered(base, ext, counter)
            counter += 1
        }
    }

    private static func numbered(_ base: String, _ ext: String, _ counter: Int) -> String {
        ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
    }

    static func displayName(ofFolder folder: String) -> String {
        String(folder.dropLast().split(separator: "/", omittingEmptySubsequences: false).last ?? "")
    }

    static func parent(ofKey key: String) -> String {
        guard let slash = key.lastIndex(of: "/") else { return "" }
        return String(key[...slash])
    }

    static func parent(ofFolder folder: String) -> String {
        parent(ofKey: String(folder.dropLast()))
    }

    /// The folder directly under `prefix` that contains `key`, if any.
    private static func topLevelFolder(of key: String, under prefix: String) -> String? {
        guard key.hasPrefix(prefix) else { return nil }
        let rest = key.dropFirst(prefix.count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        return prefix + rest[...slash]
    }

    private static func message(for error: Error) -> String {
        if let error = error as? KeychainError, case .notFound = error {
            return String(localized: "No credentials found in Keychain for this destination.")
        }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
