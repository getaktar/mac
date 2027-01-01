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
    nonisolated static let maxSearchResults = 2000
    /// An error from an action (delete, rename, new folder), shown as an alert.
    var actionError: String?

    @ObservationIgnored private var provider: (any StorageBackend)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var temporaryURLs: [String: (url: URL, expires: Date)] = [:]
    @ObservationIgnored private var searchIndex: BucketSearchIndex?
    /// Bumped when the index changes other than by its next page.
    @ObservationIgnored private var searchRevision = 0
    /// Deleted, and still in the lists.
    @ObservationIgnored private var goneKeys: Set<String> = []
    @ObservationIgnored private var forgetTask: Task<Void, Never>?
    @ObservationIgnored private var appliedQuery = ""
    @ObservationIgnored private var uploadsTask: Task<Void, Never>?
    /// Uploads that finished while the folder was being listed.
    @ObservationIgnored private var arrived: [BucketObject] = []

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

    /// Those of `keys` the browser shows, in the order of `keys`.
    func objects(forKeys keys: [String]) -> [BucketObject] {
        guard keys.count > 1 else { return keys.compactMap(object(forKey:)) }
        let shown = Dictionary((visibleObjects + (isSearchActive ? objects : [])).map { ($0.key, $0) }) { first, _ in first }
        return keys.compactMap { shown[$0] }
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
        clearListing()
        selection = []
        searchText = ""
        reload()
    }

    /// Reloads the open folder and forgets what search has listed so far.
    func refresh() {
        searchIndex = nil
        searchRevision += 1
        searchGeneration += 1
        reload()
    }

    /// Lists the open folder again. What's shown stays until the answer is
    /// there, so the list doesn't blink and keeps its place.
    func reload() {
        loadTask?.cancel()
        arrived = []
        load(continuationToken: nil)
    }

    private func clearListing() {
        folders = []
        objects = []
        nextContinuationToken = nil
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
            // One that was cancelled has a newer one in its place, which is
            // still loading.
            defer {
                if !Task.isCancelled { isLoading = false }
            }
            do {
                let listing = try await storage().list(prefix: requestedPrefix, continuationToken: continuationToken)
                guard !Task.isCancelled, requestedPrefix == prefix else { return }
                // History sync's folder is hidden like thumbnail folders.
                let hidden = thumbnailPrefixes() + [SyncLayout.rootPrefix]
                // The trash has a view of its own (docs/trash.md).
                let newFolders = listing.folders.filter { !ThumbnailKeys.isHiddenFolder($0, prefixes: hidden) && $0 != Trash.prefix }
                let newObjects = listing.objects.filter { !ThumbnailKeys.isThumbnail($0.key, prefixes: hidden) && !Trash.isTrashKey($0.key) }
                if continuationToken == nil {
                    folders = newFolders
                    objects = newObjects
                } else {
                    // An upload that was added meanwhile can be on this page too.
                    let known = Set(objects.map(\.key))
                    let knownFolders = Set(folders)
                    folders += newFolders.filter { !knownFolders.contains($0) }
                    objects += newObjects.filter { !known.contains($0.key) }
                }
                nextContinuationToken = listing.nextContinuationToken
                hasLoaded = true
                // The answer may be from before they arrived.
                for object in arrived { show(object) }
                arrived = []
            } catch {
                guard !Task.isCancelled, requestedPrefix == prefix else { return }
                if continuationToken == nil { clearListing() }
                loadError = Self.message(for: error)
            }
        }
    }

    /// Adds an upload that landed in the open folder to the list, and to the
    /// search index. Listing the folder again for each file of a large drop
    /// was a request and a new list every time.
    func uploadFinished(objectKey: String, byteSize: Int64) {
        let object = BucketObject(key: objectKey, size: byteSize, lastModified: .now)
        // One deleted a moment ago can be back.
        forgetGone()
        addToSearchIndex(object)
        guard Self.parent(ofKey: objectKey) == prefix, hasLoaded || isLoading,
              !ThumbnailKeys.isThumbnail(objectKey, prefixes: thumbnailPrefixes() + [SyncLayout.rootPrefix]),
              !Trash.isTrashKey(objectKey) else { return }
        if isLoading { arrived.append(object) }
        if hasLoaded { show(object) }
    }

    /// Puts `object` where its key belongs, in place of one with the same key.
    private func show(_ object: BucketObject) {
        if let index = objects.firstIndex(where: { $0.key == object.key }) {
            objects[index] = object
            return
        }
        let index = objects.firstIndex { $0.key > object.key } ?? objects.count
        // After the last one that's loaded: it comes with its own page.
        if index == objects.count, nextContinuationToken != nil { return }
        objects.insert(object, at: index)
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
            searchIndex = BucketSearchIndex(prefix: scopePrefix)
            searchRevision += 1
        }
        searchError = nil
        isSearching = true
        guard await searchListed(query) else { return }

        do {
            // Only the token is taken out: a copy of the index would make
            // each page copy everything listed so far.
            while searchIndex?.prefix == scopePrefix, searchIndex?.isComplete == false {
                let token = searchIndex?.nextContinuationToken
                let listing = try await storage().listRecursively(prefix: scopePrefix, continuationToken: token)
                // History sync's folder is hidden like thumbnail folders.
                let hidden = thumbnailPrefixes() + [SyncLayout.rootPrefix]
                let page = await Task.detached(priority: .userInitiated) {
                    BucketSearchIndex.page(listing, under: scopePrefix, hidden: hidden, query: query)
                }.value
                guard !Task.isCancelled, searchIndex?.prefix == scopePrefix,
                      searchIndex?.nextContinuationToken == token, let found = searchIndex?.add(page) else { return }
                show(found)
            }
        } catch {
            guard !Task.isCancelled else { return }
            searchError = Self.message(for: error)
        }
        if !Task.isCancelled { isSearching = false }
    }

    /// Matches `query` against everything listed so far, in the background.
    /// False when this search isn't the one being shown any more.
    private func searchListed(_ query: String) async -> Bool {
        while let index = searchIndex {
            let revision = searchRevision
            let found = await Task.detached(priority: .userInitiated) { index.search(query, limit: Self.maxSearchResults) }.value
            guard !Task.isCancelled else { return false }
            // Files came or went meanwhile: once more.
            guard revision == searchRevision else { continue }
            searchResults = found.objects
            searchFolderResults = found.folders
            appliedQuery = query
            updateSearchCounts()
            return true
        }
        return false
    }

    /// What one more page brought: only that is matched and added, so a
    /// long scan doesn't look again at what it has.
    private func show(_ found: BucketSearchIndex.Found) {
        let room = Self.maxSearchResults - searchResults.count
        if room > 0, !found.objects.isEmpty { searchResults += found.objects.prefix(room) }
        if !found.folders.isEmpty { searchFolderResults = BucketSearchIndex.merge(searchFolderResults, found.folders) }
        updateSearchCounts()
    }

    private func updateSearchCounts() {
        searchScannedCount = searchIndex?.objects.count ?? 0
        searchComplete = searchIndex?.isComplete ?? false
    }

    private func addToSearchIndex(_ object: BucketObject) {
        guard let prefix = searchIndex?.prefix, object.key.hasPrefix(prefix) else { return }
        searchIndex?.add(object)
        searchRevision += 1
        guard isSearchActive else { return }
        searchResults.removeAll { $0.key == object.key }
        var found = BucketSearchIndex.Found()
        if object.name.localizedStandardContains(appliedQuery) { found.objects = [object] }
        found.folders = BucketSearchIndex.folders(containing: object.key, under: prefix).filter(isNewResult)
        show(found)
    }

    private func isNewResult(folder: String) -> Bool {
        BucketSearchIndex.displayName(ofFolder: folder).localizedStandardContains(appliedQuery) && !searchFolderResults.contains(folder)
    }

    /// Takes a deleted object out of the lists. While many are deleted
    /// they're taken out a few times a second, not each on its own: that
    /// went through everything listed once per file.
    private func forget(_ key: String) {
        goneKeys.insert(key)
        guard forgetTask == nil else { return }
        forgetGone()
        forgetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.forgetTask = nil
            self?.forgetGone()
        }
    }

    private func forgetGone() {
        guard !goneKeys.isEmpty else { return }
        let gone = goneKeys
        goneKeys = []
        objects.removeAll { gone.contains($0.key) }
        selection.subtract(gone)
        guard searchIndex != nil else { return }
        searchIndex?.remove(gone)
        searchRevision += 1
        searchResults.removeAll { gone.contains($0.key) }
        searchScannedCount = searchIndex?.objects.count ?? 0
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
            typealias File = (order: Int, url: URL, wanted: FreeKeys.File)
            var loose: [File] = []
            var dropped: [(root: String, files: [File])] = []
            var count = 0
            func file(_ url: URL, in folder: String) -> File {
                count += 1
                let name = url.lastPathComponent
                return (count, url, FreeKeys.File(folder: folder, name: FolderUpload.isFolder(url) ? name + ".zip" : name))
            }
            do {
                for fileURL in fileURLs {
                    let isPackage = (try? fileURL.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                    if FolderUpload.isFolder(fileURL), !isPackage {
                        let root = targetPrefix + fileURL.lastPathComponent + "/"
                        // A big folder, or one on a server, takes a while.
                        let entries = try await Task.detached(priority: .userInitiated) { try FolderUpload.files(in: fileURL) }.value
                        dropped.append((root, entries.map { entry in
                            let directory = (entry.relativePath as NSString).deletingLastPathComponent
                            return file(entry.fileURL, in: directory.isEmpty ? root : root + directory + "/")
                        }))
                    } else {
                        loose.append(file(fileURL, in: targetPrefix))
                    }
                }
                let free = FreeKeys(storage: try storage())
                var claimed = Set<String>()
                var inputs: [(order: Int, input: UploadInput)] = []
                for (root, files) in [(nil, loose)] + dropped.map({ ($0.root as String?, $0.files) }) where !files.isEmpty {
                    let keys = try await free.keys(for: files.map(\.wanted), root: root, claimed: claimed)
                    claimed.formUnion(keys)
                    for (file, key) in zip(files, keys) {
                        inputs.append((file.order, UploadInput(fileURL: file.url, originalFilename: file.wanted.name, source: source, objectKey: key)))
                    }
                }
                uploadManager.upload(inputs.sorted { $0.order < $1.order }.map(\.input), to: destination)
            } catch {
                actionError = Self.message(for: error)
            }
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
                searchIndex?.add(folder: folder)
                searchRevision += 1
                if isSearchActive, isNewResult(folder: folder) { show(BucketSearchIndex.Found(folders: [folder])) }
            }
        } catch {
            actionError = Self.message(for: error)
        }
    }

    /// Four at a time. After one that fails no more are started.
    func delete(_ keys: [String], repository: UploadRepository, shortLinks: ShortLinkService) async {
        var failure: Error?
        let work = { @MainActor in
            await Self.eachOf(keys) { key in
                guard failure == nil else { return }
                self.busyKeys.insert(key)
                defer { self.busyKeys.remove(key) }
                do {
                    try await self.deleteObject(key, repository: repository, shortLinks: shortLinks)
                } catch {
                    failure = failure ?? error
                }
            }
        }
        // A gallery page is written once, not for each of its files.
        if let galleries = AppState.current?.uploadManager.galleries {
            await galleries.together { await work() }
        } else {
            await work()
        }
        forgetGone()
        if let failure { actionError = Self.message(for: failure) }
    }

    /// Runs `operation` on each key, four at a time.
    static func eachOf(_ keys: [String], _ operation: @escaping @MainActor (String) async -> Void) async {
        var waiting = keys[...]
        let workers = (0..<min(4, keys.count)).map { _ in
            Task { @MainActor in
                while let key = waiting.popFirst() { await operation(key) }
            }
        }
        for worker in workers { await worker.value }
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
        forget(key)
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
            forgetGone()
            addToSearchIndex(BucketObject(key: newKey, size: object.size, lastModified: .now))
            if keepsOld {
                actionError = String(localized: "The file was copied to \u{201C}\(newKey)\u{201D}, but its short link couldn\u{2019}t be updated, so the original file was kept where it was. The short link may still point there.")
            } else {
                temporaryURLs[object.key] = nil
                forget(object.key)
                forgetGone()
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

    static func displayName(ofFolder folder: String) -> String {
        BucketSearchIndex.displayName(ofFolder: folder)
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
