import Foundation
import Observation

/// Coordinates the upload pipeline: validate -> generate object key -> upload
/// -> resolve public URL -> store history -> format output -> copy clipboard
/// -> notify. How many jobs run at once: `UploadSlots`.
@MainActor
@Observable
final class UploadManager {
    var jobs: [UploadJob] = []
    /// The jobs running now, by id.
    @ObservationIgnored private var running: [UUID: UploadSlots.Load] = [:]
    @ObservationIgnored private let keyClaims = KeyClaims()
    /// Folders uploaded with their structure that still have files going:
    /// what's been copied so far, by position in the folder.
    /// Each link as its destination's "Copy as" formats it: the files of a
    /// drop can go to different destinations.
    private var openGroups: [UUID: [Int: String]] = [:]
    /// The files of open gallery groups so far, by position.
    @ObservationIgnored private var galleryEntries: [UUID: [Int: GalleryEntry]] = [:]

    /// Settings > Output: what's copied after an upload, unless the
    /// destination has its own choice.
    var outputMode: OutputMode = UserDefaults.standard.string(forKey: "outputMode").flatMap(OutputMode.init(rawValue:)) ?? .url {
        didSet { UserDefaults.standard.set(outputMode.rawValue, forKey: "outputMode") }
    }
    static let defaultCustomTemplate = "![{filename}]({url})"
    var customTemplate: String = UserDefaults.standard.string(forKey: "customTemplate") ?? UploadManager.defaultCustomTemplate {
        didSet { UserDefaults.standard.set(customTemplate, forKey: "customTemplate") }
    }

    /// The last "Delete after" choice, in days (0 = keep), from before
    /// destinations kept their own. It still applies to a destination that
    /// hasn't had one picked yet.
    var expiryDays: Int = UserDefaults.standard.integer(forKey: UploadExpiry.defaultsKey) {
        didSet { UserDefaults.standard.set(expiryDays, forKey: UploadExpiry.defaultsKey) }
    }

    /// Settings > General: a file that's already in the destination is
    /// not uploaded again; its link is copied instead.
    static let reuseDuplicatesKey = "reuseDuplicateLinks"
    var reuseDuplicateLinks: Bool {
        UserDefaults.standard.object(forKey: Self.reuseDuplicatesKey) as? Bool ?? true
    }

    /// Settings > General: a notification after each upload. Uploads from
    /// watched folders follow the folder's own choice instead.
    static let showNotificationKey = "showNotificationAfterUpload"
    var showsSuccessNotifications: Bool {
        UserDefaults.standard.object(forKey: Self.showNotificationKey) as? Bool ?? true
    }

    /// Settings > General: the link is copied as soon as Aktar knows where
    /// the file goes, before its bytes are sent (docs/capture-and-instant-links.md).
    static let instantLinksKey = "copyLinkBeforeUploadFinishes"
    var instantLinksEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.instantLinksKey) as? Bool ?? true
    }

    /// Told when an upload from a watched folder ends, however it ends
    /// (also after a Retry from the panel); see `WatchService`.
    var onWatchedUploadFinished: ((UploadJob, WatchUploadOutcome) -> Void)?

    let destinationStore: DestinationStore
    let repository: UploadRepository
    /// Short links for uploads; see docs/short-links.md.
    let shortLinks: ShortLinkService
    /// Uploads whose link was copied, kept until their bytes are there.
    @ObservationIgnored let outbox: UploadOutbox
    @ObservationIgnored let network = NetworkMonitor()
    /// The uploads the user started, by ID, for Undo and pasting.
    @ObservationIgnored var actions: [UUID: UploadAction] = [:]
    /// The upload Undo would take back now (the panel's Undo button and
    /// the Undo shortcut); nil once its time is up.
    var undoableActionID: UUID?
    @ObservationIgnored var undoTimer: Task<Void, Never>?
    /// The text in images index (docs/library.md, part 5); set by AppState.
    @ObservationIgnored var textIndex: TextIndexQueue?
    /// Local transcripts (docs/local-transcripts.md); set by AppState.
    @ObservationIgnored var transcripts: TranscriptQueue?
    /// Galleries kept in step with their files (docs/share-pages.md, "When
    /// a file of a gallery is deleted").
    @ObservationIgnored private(set) lazy var galleries = makeGalleryKeeper()
    @ObservationIgnored var offlineTimer: Task<Void, Never>?

    init(destinationStore: DestinationStore, repository: UploadRepository, outbox: UploadOutbox = UploadOutbox()) {
        self.destinationStore = destinationStore
        self.repository = repository
        self.outbox = outbox
        shortLinks = ShortLinkService(destinationStore: destinationStore, modelContext: repository.modelContext)
        network.onCameOnline = { [weak self] in self?.retryOffline(onlyDue: false) }
        restoreOutbox()
        Task { [weak self] in self?.resumeMirrors() }
    }

    /// The "Delete after" choice that actually applies to `destination`:
    /// none until its bucket has Aktar's lifecycle rule for that duration.
    /// The "Delete after" days a new upload to `destination` gets (nil:
    /// kept), as `enqueue` decides it, for a key made before the upload
    /// starts (a recording uploaded while it runs).
    func jobExpiryDays(for destination: DestinationConfig) -> Int? {
        guard ExpiryRuleStore.shared.isActive(destination.id) else { return nil }
        let days = expiryDays(for: destination)
        return ExpiryRuleStore.shared.durations(destination.id).contains(days) ? days : nil
    }

    func effectiveExpiryDays(for destination: DestinationConfig?) -> Int {
        guard let destination else { return 0 }
        let days = expiryDays(for: destination)
        return ExpiryRuleStore.shared.durations(destination.id).contains(days) ? days : 0
    }

    /// The "Delete after" choice for `destination`, whether or not its
    /// bucket has the rules yet.
    func expiryDays(for destination: DestinationConfig) -> Int {
        destination.expiryDays ?? expiryDays
    }

    /// Picking "Delete after" in the menu bar sets it for that destination.
    func setExpiryDays(_ days: Int, for destination: DestinationConfig) {
        var destination = destination
        destination.expiryDays = days
        destinationStore.update(destination)
    }

    func outputMode(for destination: DestinationConfig) -> OutputMode {
        destination.outputMode ?? outputMode
    }

    /// Picking "Link" in the menu bar sets it for that destination.
    func setTemporaryLink(_ duration: TemporaryLinkDuration?, for destination: DestinationConfig) {
        var destination = destination
        destination.temporaryLink = duration
        destinationStore.update(destination)
    }

    /// A new temporary link to an uploaded file, for sharing it from
    /// history, e.g. when the bucket is private.
    /// `page` signs its share page instead of the file (without an
    /// encrypted one's key). Never for a limited upload: a presigned link
    /// goes straight to the bucket, around its download limit
    /// (docs/aktar-edge.md, E2).
    func temporaryURL(for record: UploadRecord, validFor duration: TemporaryLinkDuration, page: Bool = false) async throws -> URL {
        if record.isEdgeLimited { throw EdgeLimits.noTemporaryLink }
        return try await signedURL(for: record, validFor: duration, page: page)
    }

    /// A presigned link without the download limit check, only for
    /// Aktar's own reads (previews), which never leave the app.
    func signedURL(for record: UploadRecord, validFor duration: TemporaryLinkDuration, page: Bool = false) async throws -> URL {
        guard let destination = destinationStore.destination(for: record) else {
            throw StorageError.unknown(String(localized: "This upload's destination was removed."))
        }
        guard let provider = StorageBackends.s3(config: destination, credentials: try KeychainService.load(for: destination.id), for: \.temporaryLinks) else {
            throw StorageError.unsupported
        }
        let key = page ? record.sharePageKey ?? record.objectKey : record.objectKey
        return try await provider.temporaryURL(for: key, expiresIn: duration.rawValue)
    }

    /// Where Aktar itself loads an upload's file from (`EdgeOwnReads`):
    /// with Aktar Edge a presigned link to the bucket, valid for an hour
    /// and reused for 50 minutes; otherwise its `loadableURL`. Nil when
    /// signing fails: the Edge link isn't used instead.
    func ownReadURL(for record: UploadRecord) async -> URL? {
        switch EdgeOwnReads.source(loadableURL: record.loadableURL, destination: destinationStore.destination(for: record)) {
        case .link(let url):
            return url
        case .bucket:
            let cacheKey = record.destinationID.uuidString + "\n" + record.objectKey
            if let cached = Self.ownReadLinks[cacheKey], cached.expires > .now { return cached.url }
            guard let url = try? await signedURL(for: record, validFor: .hour) else { return nil }
            Self.ownReadLinks[cacheKey] = (url, Date.now.addingTimeInterval(3000))
            return url
        }
    }

    private static var ownReadLinks: [String: (url: URL, expires: Date)] = [:]

    /// The link copying an upload would give now: its active short link,
    /// a fresh temporary link when its destination is set to them,
    /// otherwise the public URL (also when the destination is gone or
    /// signing fails).
    func shareLink(for record: UploadRecord) async -> URL? {
        let fragment = record.encryptionFragment
        if let short = shortLinks.active(for: record.id)?.url { return UploadRecord.appendingFragment(fragment, to: short) }
        // A limited upload's link is the limited one (docs/aktar-edge.md, E2).
        if record.isEdgeLimited { return record.publicURL }
        // 30 days or 1 year with Aktar Edge (E3), for the file itself.
        if record.sharePageKey == nil, !record.isEncrypted, let destination = destinationStore.destination(for: record),
           let long = edgeLongLink(forKey: record.objectKey, destination: destination), let url = URL(string: long.url) {
            noteEdgeLongLink(long, recordID: record.id)
            return url
        }
        if let destination = destinationStore.destination(for: record),
           let duration = destination.temporaryLink,
           let url = try? await temporaryURL(for: record, validFor: duration, page: record.sharePageKey != nil) {
            return UploadRecord.appendingFragment(fragment, to: url)
        }
        return record.shareURL
    }

    /// `expiryDays` overrides the menu bar's "Delete after" choice (0 keeps
    /// the file). Nothing sent to a destination whose bucket doesn't have the
    /// lifecycle rules expires. An upload to an exact key (the bucket
    /// browser, the local API's prefix=) is exactly where the user put it:
    /// it stays, unless that's inside a `tmp/{N}d/` folder the bucket's rules
    /// empty, where it goes after N days like any other file there.
    ///
    /// Without a `destination`, each file goes where "Use for" sends it
    /// (see `DestinationRouting`), with that destination's settings. When a
    /// drop ends up in several destinations, its links are still copied
    /// together, in drop order.
    ///
    /// Everything but a watched folder's files is one `UploadAction`, which
    /// Undo takes back as a whole; with `paste`, its link is pasted into
    /// that app once it's copied (see `PasteRequest`).
    /// `clipboardBefore`: for a capture that came over the clipboard, the
    /// clipboard from before the tool copied its image, which is what Undo
    /// puts back (not the image).
    ///
    /// With "Check for sensitive info before uploading" on, files someone
    /// uploads by hand are checked first and may wait on the sheet; ones
    /// nobody is there for go on, and a notification says what was found
    /// (see `SensitiveCheck`).
    func upload(_ inputs: [UploadInput], to destination: DestinationConfig? = nil, expiryDays: Int? = nil, paste: PasteRequest? = nil, clipboardBefore: CapturedClipboard? = nil) {
        if SensitiveCheck.isEnabled {
            SensitiveCheck.notifyInBackground(inputs.filter(SensitiveCheck.isUnattended))
            if inputs.contains(where: SensitiveCheck.wantsCheck) {
                Task { @MainActor [weak self] in
                    let checked = await SensitiveCheck.review(inputs)
                    guard let self, !checked.isEmpty else { return }
                    self.startUpload(checked, to: destination, expiryDays: expiryDays, paste: paste, clipboardBefore: clipboardBefore)
                }
                return
            }
        }
        startUpload(inputs, to: destination, expiryDays: expiryDays, paste: paste, clipboardBefore: clipboardBefore)
    }

    /// Step capture's Finish (docs/capture-editor.md, "Step capture"): the
    /// files as one group, a numbered gallery with `guide`'s title and
    /// captions on a destination with share pages, their links (or the
    /// Markdown) together on one without.
    func uploadSteps(_ inputs: [UploadInput], guide: StepsGuide) {
        guard !inputs.isEmpty, let destination = stepsDestination else { return }
        let groupID = UUID()
        openGroups[groupID] = [:]
        if destination.writesSharePages { galleryEntries[groupID] = [:] }
        let grouped = inputs.enumerated().map { index, input in
            var input = input
            input.group = UploadGroup(id: groupID, name: guide.title, index: index, count: inputs.count,
                                      isGallery: destination.writesSharePages, steps: guide)
            return input
        }
        upload(grouped, to: destination)
    }

    /// Upload with a Download Limit (docs/aktar-edge.md, E2): each file
    /// straight to a new limited key on `destination`, which must have
    /// Edge, its limit registered before the link is copied. Several
    /// files' links are copied together.
    func uploadWithDownloadLimit(_ inputs: [UploadInput], max: Int, to destination: DestinationConfig) throws {
        guard destination.edge != nil, EdgeKeychain.load(for: destination.id) != nil else { throw EdgeLinkMaker.MakerError.noEdge }
        guard destination.encryption == nil else { throw EdgeLinkMaker.MakerError.encrypted }
        let inputs = Self.limitedInputs(inputs, max: max)
        guard !inputs.isEmpty else { return }
        var grouped = inputs
        if inputs.count > 1 {
            let groupID = UUID()
            openGroups[groupID] = [:]
            for index in grouped.indices {
                grouped[index].group = UploadGroup(id: groupID, name: String(localized: "Uploads"), index: index, count: inputs.count, isDrop: true)
            }
        }
        upload(grouped, to: destination)
    }

    /// The inputs of a limited upload: a new limited key each, no short
    /// link, as a ZIP when it's a folder.
    nonisolated static func limitedInputs(_ inputs: [UploadInput], max: Int) -> [UploadInput] {
        guard EdgeLimits.downloads.contains(max) else { return [] }
        return inputs.map { input in
            var input = input
            if FolderUpload.isFolder(input.fileURL), !input.originalFilename.lowercased().hasSuffix(".zip") {
                input.asZip = true
                input.originalFilename += ".zip"
            }
            input.objectKey = EdgeLimits.newKey(filename: input.originalFilename)
            input.edgeLimit = max
            input.shortLink = false
            input.group = nil
            return input
        }
    }

    /// Split's parts (docs/checks-and-extras.md, part 4) as one group: a
    /// gallery where the destination makes share pages, their links
    /// together otherwise.
    func uploadGallery(_ inputs: [UploadInput], name: String) {
        guard !inputs.isEmpty, let destination = stepsDestination else { return }
        let groupID = UUID()
        openGroups[groupID] = [:]
        if destination.writesSharePages { galleryEntries[groupID] = [:] }
        let grouped = inputs.enumerated().map { index, input in
            var input = input
            input.group = UploadGroup(id: groupID, name: name, index: index, count: inputs.count, isGallery: destination.writesSharePages)
            return input
        }
        upload(grouped, to: destination)
    }

    private func startUpload(_ inputs: [UploadInput], to destination: DestinationConfig?, expiryDays: Int?, paste: PasteRequest?, clipboardBefore: CapturedClipboard?, listed: [URL: FolderListing]? = nil) {
        // A folder uploaded with its structure is listed first, in the
        // background: a big one, or one on a server, held the app up.
        // Everything else is queued before this returns.
        if listed == nil {
            let folders = inputs.filter { input in
                guard input.objectKey == nil, input.folderKey == nil, !input.asZip, FolderUpload.isFolder(input.fileURL),
                      let destination = destination ?? routedDestination(for: input) else { return false }
                return Self.keepsStructure(input, on: destination)
            }
            if !folders.isEmpty {
                Task { @MainActor [weak self] in
                    let listed = await Self.list(folders)
                    self?.startUpload(inputs, to: destination, expiryDays: expiryDays, paste: paste, clipboardBefore: clipboardBefore, listed: listed)
                }
                return
            }
        }
        let action = inputs.contains { $0.watch == nil && !$0.isCollected } ? newAction(paste: paste) : nil
        if let action, let clipboardBefore {
            action.snapshot = clipboardBefore.snapshot
            action.tookSnapshot = true
        }
        if let destination {
            enqueue(inputs, to: destination, expiryDays: expiryDays, action: action, listed: listed ?? [:])
            return
        }
        var routed = inputs.compactMap { input in routedDestination(for: input).map { (input: input, destination: $0) } }
        var order: [UUID] = []
        for entry in routed where !order.contains(entry.destination.id) { order.append(entry.destination.id) }
        if order.count > 1 {
            // A folder uploaded with its structure has its own group.
            let groupable = routed.indices.filter { index in
                let entry = routed[index]
                return entry.input.group == nil
                    && !(FolderUpload.isFolder(entry.input.fileURL) && !entry.input.asZip
                        && (entry.destination.folderUpload ?? .default) == .keepStructure)
            }
            if groupable.count > 1 {
                let groupID = UUID()
                openGroups[groupID] = [:]
                for (position, index) in groupable.enumerated() {
                    routed[index].input.group = UploadGroup(
                        id: groupID,
                        name: String(localized: "Uploads"),
                        index: position,
                        count: groupable.count,
                        isDrop: true
                    )
                }
            }
        }
        for id in order {
            let entries = routed.filter { $0.destination.id == id }
            enqueue(entries.map(\.input), to: entries[0].destination, expiryDays: expiryDays, action: action, listed: listed ?? [:])
        }
    }

    /// Where an upload that doesn't name a destination goes. A folder that
    /// goes up as a ZIP counts as a .zip file; one uploaded with its
    /// structure isn't split and goes to the default destination.
    func routedDestination(for input: UploadInput) -> DestinationConfig? {
        let defaultDestination = destinationStore.defaultDestination
        var name = input.originalFilename
        let isPackage = (try? input.fileURL.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        if FolderUpload.isFolder(input.fileURL), !isPackage {
            guard input.asZip || (defaultDestination?.folderUpload ?? .default) == .zip else { return defaultDestination }
            name += ".zip"
        }
        return DestinationRouting.destination(
            forFilename: name,
            destinations: destinationStore.destinations,
            defaultID: defaultDestination?.id
        )
    }

    private func enqueue(_ inputs: [UploadInput], to destination: DestinationConfig, expiryDays: Int?, action: UploadAction?, listed: [URL: FolderListing]) {
        // A page or file link is copied as it is, so no short link is made
        // for it, unless the upload asks for one (the local API's short=1).
        let inputs = inputs.map { input in
            var input = input
            if input.shortLink == nil, !(input.copiedLink ?? destination.copiedLink ?? .best).shortens { input.shortLink = false }
            return input
        }
        let rulesActive = ExpiryRuleStore.shared.isActive(destination.id)
        let days = rulesActive ? expiryDays ?? self.expiryDays(for: destination) : 0
        // Keep in step with `jobExpiryDays(for:)`.
        let prompted = askPasswords(groupedForSharing(expandingFolders(inputs, for: destination, listed: listed), destination: destination), for: destination)
        let newJobs = prompted.map { input, password in
            // An imported file stays: no Delete After (docs/aktar-edge.md, N4).
            let jobDays: Int? = if input.imported != nil {
                nil
            } else if let key = input.objectKey {
                rulesActive ? UploadExpiry.days(forKey: key) : nil
            } else {
                ExpiryRuleStore.shared.durations(destination.id).contains(days) ? days : nil
            }
            let job = UploadJob(input: input, destination: destination, expiryDays: jobDays)
            job.password = password
            job.multipartSession = input.multipartSession
            if let action, input.watch == nil, !input.isCollected {
                job.actionID = action.id
                action.jobIDs.append(job.id)
            }
            return job
        }
        jobs.insert(contentsOf: newJobs, at: 0)
        for job in newJobs { enqueueForStart(job) }
        drainQueue()
    }

    /// Several files uploaded together to a destination with share pages
    /// get one gallery (docs/share-pages.md, part 2); to one that encrypts,
    /// their links are copied together, one per line. Files that already
    /// have a group (a folder, a drop to several destinations) keep it.
    private func groupedForSharing(_ inputs: [UploadInput], destination: DestinationConfig) -> [UploadInput] {
        guard destination.writesSharePages || destination.encryption != nil else { return inputs }
        let candidates = inputs.indices.filter { index in
            let input = inputs[index]
            return input.group == nil && input.watch == nil && !input.isCollected && !input.isUnattended
                && input.objectKey == nil && input.folderKey == nil && input.replacing == nil
        }
        guard candidates.count > 1 else { return inputs }
        var inputs = inputs
        let groupID = UUID()
        openGroups[groupID] = [:]
        if destination.writesSharePages { galleryEntries[groupID] = [:] }
        for (position, index) in candidates.enumerated() {
            inputs[index].group = UploadGroup(
                id: groupID,
                name: String(localized: "Uploads"),
                index: position,
                count: candidates.count,
                isDrop: true,
                isGallery: destination.writesSharePages
            )
        }
        return inputs
    }

    /// Stops the job: in-flight parts stop and its multipart upload is
    /// aborted (see `MultipartUploader`), also one kept from a failed try.
    /// The row says Cancelled for a moment, then goes.
    ///
    /// A job whose link was already copied takes it back: its short link
    /// is deleted, it leaves the outbox, and the clipboard gets back what
    /// was there before, if it still holds that link.
    func cancel(_ job: UploadJob) {
        let wasRunning: Bool
        switch job.state {
        case .uploading: wasRunning = true
        case .waiting, .failed, .offline: wasRunning = false
        case .succeeded, .cancelled: return
        }
        job.state = .cancelled
        if wasRunning {
            job.task?.cancel()
        } else {
            if let session = job.multipartSession {
                Self.abort(session, destination: job.destination)
            }
            TempFiles.removeIfOwned(job.input.fileURL)
        }
        job.multipartSession = nil
        withdrawEarlyLink(of: job)
        if let group = job.input.group { finishGroupIfDone(group) }
        if !wasRunning { reportWatched(job, .cancelled) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.dismiss(job)
        }
    }

    static func abort(_ session: MultipartSession, destination: DestinationConfig) {
        Task.detached {
            if let credentials = try? KeychainService.load(for: destination.id) {
                await StorageBackends.s3(config: destination, credentials: credentials, for: \.multipart)?
                    .abortMultipartUpload(objectKey: session.objectKey, uploadId: session.uploadId)
            }
            await MultipartSessionStore.shared.remove(session.id)
        }
    }

    private typealias FolderListing = Result<[FolderUpload.Entry], any Error>

    /// Whether a folder goes up as its files. An encrypted upload's key
    /// ignores the path, so a folder's structure can't be kept there: it
    /// goes up as one ZIP.
    private static func keepsStructure(_ input: UploadInput, on destination: DestinationConfig) -> Bool {
        !input.asZip && destination.encryption == nil && (destination.folderUpload ?? .default) == .keepStructure
    }

    private static func list(_ folders: [UploadInput]) async -> [URL: FolderListing] {
        let folders = folders.map { ($0.fileURL, $0.leftOutPaths) }
        return await Task.detached(priority: .userInitiated) {
            var listed: [URL: FolderListing] = [:]
            for (url, leftOut) in folders { listed[url] = FolderListing { try FolderUpload.files(in: url, excluding: leftOut) } }
            return listed
        }.value
    }

    /// Folders become one ZIP input (zipped when its turn comes, so a big
    /// folder doesn't hold up the UI) or one input per file, depending on
    /// the destination. Exact keys (the bucket browser) are left alone.
    private func expandingFolders(_ inputs: [UploadInput], for destination: DestinationConfig, listed: [URL: FolderListing]) -> [UploadInput] {
        inputs.flatMap { input -> [UploadInput] in
            guard input.objectKey == nil, input.folderKey == nil, FolderUpload.isFolder(input.fileURL) else { return [input] }
            // The folder's own name, or the one it was given before upload.
            let name = input.originalFilename
            guard Self.keepsStructure(input, on: destination) else {
                var zipped = input
                zipped.originalFilename = name + ".zip"
                return [zipped]
            }
            do {
                let entries = try listed[input.fileURL]?.get() ?? FolderUpload.files(in: input.fileURL, excluding: input.leftOutPaths)
                let prefix = FolderUpload.keyPrefix(template: destination.objectPathTemplate, folderName: name)
                let groupID = UUID()
                openGroups[groupID] = [:]
                if destination.writesSharePages { galleryEntries[groupID] = [:] }
                return entries.enumerated().map { index, entry in
                    var file = UploadInput(fileURL: entry.fileURL, originalFilename: entry.fileURL.lastPathComponent, source: input.source)
                    file.folderKey = prefix + entry.relativePath
                    file.folderPath = entry.relativePath
                    file.group = UploadGroup(id: groupID, name: name, index: index, count: entries.count, isGallery: destination.writesSharePages)
                    return file
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                NotificationService.notifyUploadFailed(filename: name, reason: message)
                return []
            }
        }
    }

    /// Drops a finished job from the list, e.g. one started through the
    /// local API whose staged file is already gone, so it can't be retried.
    func dismiss(_ job: UploadJob) {
        jobs.removeAll { $0 === job }
        if !job.isActive { TempFiles.removeIfOwned(job.input.fileURL) }
    }

    /// Drops many finished jobs in one pass.
    func dismiss(_ finished: [UploadJob]) {
        guard !finished.isEmpty else { return }
        let ids = Set(finished.map(ObjectIdentifier.init))
        jobs.removeAll { ids.contains(ObjectIdentifier($0)) }
        for job in finished where !job.isActive { TempFiles.removeIfOwned(job.input.fileURL) }
    }

    func retry(_ job: UploadJob) {
        switch job.state {
        case .failed, .offline: break
        case .waiting, .uploading, .succeeded, .cancelled: return
        }
        refreshDestination(of: job)
        job.state = .waiting
        enqueueForStart(job)
        drainQueue()
    }

    /// Deletes the remote object and, on success, the local history entry.
    /// If the destination or its credentials are gone, there's nothing left
    /// to delete remotely, so the local entry is cleaned up silently. A real
    /// failure from the provider is rethrown so the caller can keep the
    /// record and offer a retry.
    /// When a newer upload went to the same key (the same name uploaded
    /// again), the file in the bucket is that one's: only this history
    /// entry is removed.
    /// With Trash on (docs/trash.md) the file goes to the bucket's trash
    /// instead; `toTrash: false` is for Undo, which withdraws the upload.
    ///
    /// `deleteCopies`: the copies on the destination's mirrors go too
    /// (docs/mirror-destinations.md, "Delete, Trash, Replace"), once the
    /// upload itself is gone.
    func deleteRemote(_ record: UploadRecord, toTrash: Bool = true, deleteCopies: Bool = false) async throws {
        let copies = deleteCopies ? record.doneMirrorCopies : []
        let filename = record.localFilename
        try await deleteRemoteFile(record, toTrash: toTrash)
        if !copies.isEmpty { await deleteMirrorCopies(copies, filename: filename) }
    }

    private func deleteRemoteFile(_ record: UploadRecord, toTrash: Bool) async throws {
        if isSuperseded(record) {
            repository.delete(record)
            return
        }
        guard let destination = destinationStore.destination(for: record),
              let credentials = try? KeychainService.load(for: destination.id) else {
            repository.delete(record)
            return
        }
        let provider = StorageBackends.make(config: destination, credentials: credentials)
        // The galleries that list it, while its history entry says so.
        let lost = galleries.lost(record, destination: destination)
        // A custom uploader: through the deletion link the server gave, or
        // (with none) only from History, which the caller asked first.
        if let uploader = provider as? HTTPUploaderBackend {
            let link = record.deletionURL.flatMap(URL.init(string:))
            if let link { try await uploader.delete(deletionURL: link) }
            shortLinks.cleanUpAfterFileDeleted(uploadID: record.id, destination: destination, filename: record.localFilename)
            repository.delete(record)
            if link != nil { await galleries.update(lost: lost) }
            return
        }
        // No keys (Immich): through the ids the upload kept. A storage that
        // can't delete (SCP without shell commands): only from History,
        // which the caller asked first.
        if !destination.capabilities.keys || !destination.capabilities.delete {
            let remote = destination.capabilities.delete ? record.remote : nil
            if let remote { try await provider.deleteUpload(objectKey: record.objectKey, remote: remote) }
            shortLinks.cleanUpAfterFileDeleted(uploadID: record.id, destination: destination, filename: record.localFilename)
            repository.delete(record)
            if remote != nil { await galleries.update(lost: lost) }
            return
        }
        // A limited upload (docs/aktar-edge.md, E2) doesn't go to the trash:
        // the file is deleted and its limit closed (forgetOnEdge). Limited
        // Link copies of any upload go with it.
        if toTrash, destination.usesTrash, !Trash.isTrashKey(record.objectKey), !record.isEdgeLimited {
            try await moveToTrash(record, destination: destination, provider: provider)
            return
        }
        try await BucketThumbnails.delete(for: record.objectKey, prefixes: thumbnailPrefixes(for: destination), provider: provider)
        try await provider.deleteUpload(objectKey: record.objectKey, remote: record.remote)
        await deletePageIfUnused(of: record, provider: provider)
        await deleteTranscriptFile(of: record, provider: provider)
        RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: record.objectKey)
        // The file is gone; its short links and what Edge kept about it
        // follow in the background.
        shortLinks.cleanUpAfterFileDeleted(uploadID: record.id, destination: destination, filename: record.localFilename)
        forgetOnEdge(record, pageGone: pageGoesWith(record), destination: destination, provider: provider)
        repository.delete(record)
        await galleries.update(lost: lost)
    }

    /// Remove from History: the entry and its short link records go; the
    /// file and the short links themselves stay where they are.
    func removeFromHistory(_ record: UploadRecord) {
        shortLinks.forget(uploadID: record.id)
        repository.delete(record)
    }

    /// Whether history has a newer upload to the same destination and key.
    func isSuperseded(_ record: UploadRecord) -> Bool {
        repository.records(key: record.objectKey, destinationID: record.destinationID)
            .contains { $0.id != record.id && $0.writtenAt > record.writtenAt }
    }

    /// Clears expiring uploads whose time is up out of history. The bucket's
    /// lifecycle rule has normally deleted the file already; see
    /// `sweep(_:)` for when Aktar deletes it itself. A failure (offline)
    /// leaves the record for the next pass, and a destination that fails
    /// three times is skipped until then.
    ///
    /// The flag saying a destination's rules are active is only what Aktar
    /// last saw, so the bucket's rules are read once per pass for each
    /// destination first. Rules that are gone turn the flag off and the
    /// uploads stop expiring (nothing is deleted); rules that can't be read
    /// leave that destination for the next pass.
    func deleteExpired() async {
        await galleries.together { await sweepExpired() }
    }

    private func sweepExpired() async {
        var failures: [UUID: Int] = [:]
        var rulesChecked: [UUID: Bool] = [:]
        for record in repository.expiredRecords() {
            let destinationID = record.destinationID
            if failures[destinationID, default: 0] >= 3 { continue }
            guard record.expiresAt != nil else { continue }
            // Delete After in app mode: Aktar deletes it whatever the
            // destination's rules are (docs/library.md, 3.6).
            if record.expiryByApp == true {
                let uploadID = record.id
                do {
                    try await sweepByApp(record)
                    shortLinks.markExpired(uploadID: uploadID)
                } catch {
                    failures[destinationID, default: 0] += 1
                }
                continue
            }
            if let destination = destinationStore.destinations.first(where: { $0.id == destinationID }),
               ExpiryRuleStore.shared.isActive(destinationID),
               let credentials = try? KeychainService.load(for: destinationID) {
                if rulesChecked[destinationID] == nil {
                    // A kind without lifecycle rules has none in place.
                    let provider = StorageBackends.s3(config: destination, credentials: credentials, for: \.expiryRules)
                    do {
                        let durations = try await provider?.expiryDurationsInPlace() ?? []
                        rulesChecked[destinationID] = !durations.isEmpty
                        ExpiryRuleStore.shared.set(destinationID, durations: durations)
                        if durations.isEmpty {
                            repository.clearExpiry(destinationID: destinationID)
                        }
                    } catch {
                        failures[destinationID] = 3
                        continue
                    }
                }
                guard rulesChecked[destinationID] == true else { continue }
            }
            let uploadID = record.id
            do {
                try await sweep(record)
                shortLinks.markExpired(uploadID: uploadID)
            } catch {
                failures[destinationID, default: 0] += 1
            }
        }
    }

    /// What the sweep does with one expired upload. Aktar deletes the file
    /// itself only as a stand-in for the bucket's own rule, so only where
    /// that rule is in place (checked by `deleteExpired` in this pass), and
    /// only the upload it recorded:
    /// - The destination or its keys are gone: nothing to delete from; the
    ///   record goes.
    /// - Its rules aren't active (turned off, or the destination now points
    ///   at another bucket): whatever the bucket does with the file is up to
    ///   its rules; the record goes, the file isn't touched.
    /// - The object at that key was written after this upload (the same
    ///   name uploaded again): it's someone else's upload now, so it stays.
    /// - The rule already deleted it: the record goes, and the galleries
    ///   that list the file let go of it.
    /// - Otherwise the file is deleted like "Delete Remote File".
    private func sweep(_ record: UploadRecord) async throws {
        guard let destination = destinationStore.destination(for: record),
              let credentials = try? KeychainService.load(for: destination.id),
              ExpiryRuleStore.shared.isActive(destination.id) else {
            repository.delete(record)
            return
        }
        let provider = StorageBackends.make(config: destination, credentials: credentials)
        let written = try await provider.lastModified(key: record.objectKey)
        if let written, Self.uploadedAgain(record, writtenAt: written) {
            repository.delete(record)
            return
        }
        let lost = galleries.lost(record, destination: destination)
        guard written != nil else {
            repository.delete(record)
            await galleries.update(lost: lost)
            return
        }
        // The bucket's rule deletes a thumbnail in the same tmp/ folder
        // too; this covers a sweep that gets there first.
        try await BucketThumbnails.delete(for: record.objectKey, prefixes: thumbnailPrefixes(for: destination), provider: provider)
        try await provider.delete(objectKey: record.objectKey)
        await deletePageIfUnused(of: record, provider: provider)
        await deleteTranscriptFile(of: record, provider: provider)
        RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: record.objectKey)
        forgetOnEdge(record, pageGone: pageGoesWith(record), destination: destination, provider: provider)
        repository.delete(record)
        await galleries.update(lost: lost)
    }

    /// An app-mode expiry (`expiryByApp`): like `sweep(_:)`, but not tied
    /// to the bucket's rules. Same "uploaded again" check, its page deleted
    /// when unused, its thumbnails; not through the trash. A custom
    /// uploader's file goes through its deletion link.
    private func sweepByApp(_ record: UploadRecord) async throws {
        let destination = destinationStore.destination(for: record)
        let credentials = destination.flatMap { try? KeychainService.load(for: $0.id) }
        let plan = AppExpirySweep.plan(
            destination: credentials == nil ? nil : destination.map { BulkDestination(config: $0, expiryDurations: []) },
            hasDeletionURL: record.deletionURL != nil,
            hasRemoteIDs: record.remote != nil
        )
        guard let destination, let credentials, plan != .forgetRecord else {
            repository.delete(record)
            return
        }
        let provider = StorageBackends.make(config: destination, credentials: credentials)
        let lost = galleries.lost(record, destination: destination)
        var isGone = false
        switch plan {
        case .forgetRecord:
            break
        case .deletionLink:
            if let uploader = provider as? HTTPUploaderBackend, let link = record.deletionURL.flatMap(URL.init(string:)) {
                try await uploader.delete(deletionURL: link)
                isGone = true
            }
        case .remoteIDs:
            try await provider.deleteUpload(objectKey: record.objectKey, remote: record.remote)
            isGone = true
        case .byKey:
            let written = try await provider.lastModified(key: record.objectKey)
            if let written, AppExpirySweep.uploadedAgain(recordWrittenAt: record.writtenAt, objectWrittenAt: written) { break }
            isGone = true
            guard written != nil else { break }
            try await BucketThumbnails.delete(for: record.objectKey, prefixes: thumbnailPrefixes(for: destination), provider: provider)
            try await provider.deleteUpload(objectKey: record.objectKey, remote: record.remote)
            await deletePageIfUnused(of: record, provider: provider)
            await deleteTranscriptFile(of: record, provider: provider)
            RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: record.objectKey)
            forgetOnEdge(record, pageGone: pageGoesWith(record), destination: destination, provider: provider)
        }
        repository.delete(record)
        if isGone { await galleries.update(lost: lost) }
    }

    /// Whether the object's last write is newer than this upload: S3 keeps
    /// whole seconds, so anything more than a minute after the record was
    /// created is a later upload to the same key.
    private static func uploadedAgain(_ record: UploadRecord, writtenAt: Date) -> Bool {
        writtenAt > record.writtenAt.addingTimeInterval(60)
    }

    /// Installs the bucket's lifecycle rules for a saved destination, which
    /// is what makes "Delete after" available for it.
    func setUpExpiryRules(for destination: DestinationConfig) async throws {
        guard let provider = StorageBackends.s3(config: destination, credentials: try KeychainService.load(for: destination.id), for: \.expiryRules) else {
            throw StorageError.unsupported
        }
        do {
            try await provider.ensureExpiryRules()
            ExpiryRuleStore.shared.set(destination.id, active: true)
        } catch {
            ExpiryRuleStore.shared.set(destination.id, active: false)
            throw error
        }
    }

    /// The `tmp/{N}d/` folders of a saved destination that already hold
    /// files and would start expiring once the missing rules are set up.
    func expiryPrefixesInUse(for destination: DestinationConfig) async throws -> [String] {
        guard let provider = StorageBackends.s3(config: destination, credentials: try KeychainService.load(for: destination.id), for: \.expiryRules) else {
            return []
        }
        return try await provider.expiryPrefixesInUse()
    }

    /// Jobs waiting to start, in order: what the user uploads goes ahead
    /// of a watched folder's files, so a drop of thousands of files there
    /// never holds up a screenshot pasted by hand.
    @ObservationIgnored private var manualQueue = UploadQueue<UploadJob>()
    @ObservationIgnored private var watchedQueue = UploadQueue<UploadJob>()

    func enqueueForStart(_ job: UploadJob) {
        if job.input.watch != nil {
            watchedQueue.push(job)
        } else {
            manualQueue.push(job)
        }
    }

    /// Starts waiting jobs while there's room; each job is looked at once.
    func drainQueue() {
        while let job = nextJob() {
            start(job: job, destination: job.destination)
        }
    }

    private func nextJob() -> UploadJob? {
        // Cancelled or started meanwhile.
        while let job = manualQueue.first, job.phase != .waiting { manualQueue.remove() }
        while let job = watchedQueue.first, job.phase != .waiting { watchedQueue.remove() }
        switch UploadSlots.next(manual: manualQueue, watched: watchedQueue, running: Array(running.values), load: Self.load) {
        case .manual(let index)?: return manualQueue.remove(at: index)
        case .watched?: return watchedQueue.remove()
        case nil: return nil
        }
    }

    private static func load(of job: UploadJob) -> UploadSlots.Load {
        let destination = job.destination
        // A folder's or a copied link's size isn't known yet, and a
        // recording partly sent goes on in parts.
        let isSmall = job.phase == .waiting && job.input.remote == nil && job.multipartSession == nil
            && (job.fileSize.map { $0 <= S3Provider.multipartThreshold } ?? false)
        let converts = destination.imageProcessing != nil || destination.videoProcessing != nil || destination.audioProcessing != nil
            || destination.beforeUploadScript != nil
        let key = job.earlyLink?.objectKey ?? job.input.objectKey ?? job.input.folderKey
        return UploadSlots.Load(isSmall: isSmall, canGoAlong: destination.kind == .s3 && !converts,
                                target: key.map { storageID(of: destination) + "\u{0}" + $0 })
    }

    /// Two destinations with the same one share their keys.
    private static func storageID(of destination: DestinationConfig) -> String {
        [destination.kind.rawValue, destination.accountID ?? "", destination.endpoint, destination.bucket].joined(separator: "\u{0}")
    }

    /// The job's task is over, one way or another: the next can start.
    private func ended(_ job: UploadJob) {
        running[job.id] = nil
        keyClaims.release(job.id)
    }

    private func start(job: UploadJob, destination: DestinationConfig) {
        running[job.id] = Self.load(of: job)
        job.state = .uploading(progress: 0)
        job.resuming = false
        job.reused = false
        if job.firstAttemptAt == nil { job.firstAttemptAt = .now }
        let reuseDuplicates = reuseDuplicateLinks

        job.task = Task { [weak self] in
            guard let self else { return }
            do {
                // Checked first: there would be no link to copy afterwards.
                // (A custom uploader's link comes from the server's answer,
                // and so do Nextcloud's, Immich's and pCloud's.)
                let capabilities = destination.capabilities
                guard !capabilities.keyLinks || PublicURLResolver.isValidBaseURL(destination.publicBaseURL) else {
                    throw StorageError.invalidPublicBaseURL
                }
                // The server picks the name: no key to check, number or pin.
                let hasKeys = capabilities.keys
                // Whether a taken key can be asked about (not SCP without
                // shell commands).
                let canCheckKeys = hasKeys && capabilities.exists
                let credentials = try KeychainService.load(for: destination.id)
                let provider = StorageBackends.make(config: destination, credentials: credentials)

                // A copied link: its file is downloaded first, into the
                // folder its placeholder is in, and then it's like any file.
                if let remote = job.input.remote, job.downloaded == nil {
                    if !self.network.isOnline { throw URLError(.notConnectedToInternet) }
                    job.isDownloading = true
                    defer { job.isDownloading = false }
                    job.downloaded = try await RemoteDownloader.download(remote, into: job.input.fileURL.deletingLastPathComponent()) { progress in
                        guard case .uploading = job.state else { return }
                        job.state = .uploading(progress: progress)
                    }
                    job.state = .uploading(progress: 0)
                }

                // A folder (or a package, such as a Keynote document) goes
                // up as a ZIP made on the spot, its photos cleaned the same
                // way as below.
                let policy = destination.imageMetadata ?? .default
                var fileURL = job.downloaded?.fileURL ?? job.input.fileURL
                // A watched folder's file is read only while it's still the
                // file the watcher checked.
                if let watch = job.input.watch, !watch.isStillWatchedFile(at: fileURL) {
                    throw WatchedFileChangedError()
                }
                var filename = job.displayName
                var zipped: URL?
                if FolderUpload.isFolder(fileURL) {
                    let folder = fileURL
                    zipped = try await FolderUpload.zip(folder, imageMetadata: policy, excluding: job.input.leftOutPaths)
                    fileURL = zipped ?? fileURL
                }
                defer { if let zipped { FolderUpload.removeZip(zipped) } }

                // The destination's Before Upload script works on a copy,
                // first: it may change the file, rename it or stop here.
                var hooked: URL?
                if let script = destination.beforeUploadScript, job.input.watch == nil, job.input.replacing == nil, job.input.request == nil {
                    let result = try await BeforeUploadHook.run(script: script, fileURL: fileURL, filename: filename, destination: destination)
                    hooked = result.fileURL.deletingLastPathComponent()
                    fileURL = result.fileURL
                    filename = result.filename
                }
                defer { if let hooked { try? FileManager.default.removeItem(at: hooked) } }

                // Photos are converted, recompressed or resized as the
                // destination says (not inside a ZIP), on a copy that has
                // the metadata policy applied already.
                let original = fileURL
                let originalName = filename
                // A replace keeps the key, so it keeps the format too: only
                // recompression and resizing apply.
                var processing: ImageProcessing? = if zipped != nil {
                    nil
                } else if job.input.replacing != nil {
                    destination.imageProcessing.map { ImageProcessing(format: .original, quality: $0.quality, maxLongEdge: $0.maxLongEdge, watermark: $0.watermark) }
                        .flatMap { $0.isOff ? nil : $0 }
                } else {
                    destination.imageProcessing
                }
                // A file request brings someone else's files: no watermark
                // on them (docs/watermark.md).
                if job.input.request != nil, processing?.watermark != nil {
                    processing?.watermark = nil
                    if processing?.isOff == true { processing = nil }
                }
                let settings = processing
                let logo = settings?.watermark?.logo == true ? WatermarkLogo.image(for: destination.id) : nil
                let processed = try await offMain {
                    try ImageProcessor.process(original, filename: originalName, settings: settings, policy: policy, logo: logo)
                }
                defer { if let processed { ImageProcessor.removeCopy(processed.url) } }
                if let processed {
                    fileURL = processed.url
                    filename = processed.filename
                }
                // Videos to MP4, AIFF / CAF to WAV (docs/screen-recording.md,
                // part 3), not for a replace (it keeps the key and so the
                // format), a ZIP or a recording partly sent already. When
                // it can't be converted the original goes up, with a notice.
                var converted: ImageProcessor.Output?
                if processed == nil, zipped == nil, job.input.replacing == nil, job.input.objectKey == nil,
                   job.input.multipartSession == nil,
                   destination.videoProcessing != nil || destination.audioProcessing != nil {
                    let source = fileURL
                    let sourceName = filename
                    do {
                        converted = try await MediaConverter.convert(source, filename: sourceName, video: destination.videoProcessing, audio: destination.audioProcessing)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        NotificationService.notify(title: error.localizedDescription, body: sourceName)
                    }
                }
                defer { if let converted { ImageProcessor.removeCopy(converted.url) } }
                if let converted {
                    fileURL = converted.url
                    filename = converted.filename
                }
                let typedFile = fileURL
                let contentType = try await offMain { ContentTypeResolver.uploadContentType(for: typedFile) }

                // Otherwise photos and videos lose their location (or all
                // metadata) first, on a copy; everything else is uploaded
                // as it is.
                let unprocessed = fileURL
                let stripped: URL? = if processed != nil {
                    nil
                } else if job.input.multipartSession != nil {
                    // A screen recording Aktar wrote (no location in it),
                    // partly sent already: its bytes must stay as they are.
                    nil
                } else if VideoMetadataStripper.isVideo(unprocessed) {
                    try await VideoMetadataStripper.strippedCopy(of: unprocessed, policy: policy)
                } else {
                    try await offMain { try ImageMetadataStripper.strippedCopy(of: unprocessed, policy: policy) }
                }
                defer { if let stripped { ImageMetadataStripper.removeCopy(stripped) } }
                let uploadURL = stripped ?? fileURL
                let fileSize = try S3Provider.fileSize(of: uploadURL)

                // Encrypted (docs/share-pages.md, part 5): the processed file
                // is sealed into a copy, which is what goes up, under a key
                // that ignores the path template.
                let encryptionKeys = await self.encryptionKeys(for: job, destination: destination)
                let encrypting = encryptionKeys != nil && destination.capabilities.sharePages
                let ownPage = !encrypting && destination.capabilities.sharePages && self.wantsOwnPage(job, destination: destination)

                // Hashes of the bytes that go up, only when something needs
                // them: the path variables, reusing a link, or recognizing a
                // temporary copy when a multipart upload is resumed.
                let watch = job.input.watch
                let template = watch?.pathTemplate ?? destination.objectPathTemplate
                let generatesKey = job.input.objectKey == nil && job.input.folderKey == nil
                // A link already handed out names its key: that's where
                // this upload goes, whatever else is in the bucket.
                let pinnedKey = job.earlyLink?.objectKey
                // An imported file never reuses another upload's link.
                let canReuse = pinnedKey == nil && EdgeImport.reusesDuplicate(setting: reuseDuplicates, imported: job.input.imported != nil)
                    && job.input.objectKey == nil && (job.input.group?.isDrop ?? true) && zipped == nil
                    && !encrypting && job.input.replacing == nil && job.input.multipartSession == nil
                let isCopy = uploadURL != job.input.fileURL
                let wantsMD5 = !encrypting && generatesKey && pinnedKey == nil && ObjectKeyGenerator.usesMD5(template)
                // A watched folder's file is hashed once: here, in this pass,
                // or by the watcher, which then hands its hash over.
                let wantsSHA256 = canReuse || (!encrypting && generatesKey && ObjectKeyGenerator.usesSHA256(template))
                    || (!encrypting && isCopy && fileSize > S3Provider.multipartThreshold)
                    || (!isCopy && watch?.wantsContentHash == true)
                let known = isCopy ? nil : watch?.sha256
                // Only for the history, for all that's known now: it's read
                // while the file goes up.
                let hashTiming = HashTiming(
                    inPath: generatesKey && (ObjectKeyGenerator.usesMD5(template) || ObjectKeyGenerator.usesSHA256(template)),
                    isWatched: watch != nil,
                    isReplace: job.input.replacing != nil,
                    isMultipart: destination.capabilities.multipart && (fileSize > S3Provider.multipartThreshold || job.multipartSession != nil),
                    canAskStorage: canCheckKeys,
                    mayBeThere: canReuse && repository.modelContext.mayHaveUploaded(byteSize: fileSize, destinationID: destination.id)
                )
                let hashesMeanwhile = wantsSHA256 && !hashTiming.waits
                var hashes = try await offMain {
                    try ContentHasher.hashes(of: uploadURL, md5: wantsMD5, sha256: wantsSHA256 && known == nil && !hashesMeanwhile)
                }
                let parallelHash = hashesMeanwhile ? ParallelHash(of: uploadURL) : nil
                defer { parallelHash?.cancel() }
                if wantsSHA256, let known { hashes.sha256 = known }
                job.originalContentHash = isCopy ? nil : hashes.sha256

                // A new format means a new extension, also for an exact key
                // (the bucket browser) and a file in a folder.
                let extensionChanged = (processed != nil || converted != nil)
                    && (originalName as NSString).pathExtension != (filename as NSString).pathExtension
                func withNewExtension(_ key: String) -> String {
                    guard extensionChanged else { return key }
                    return Self.replacingExtension(of: key, with: (filename as NSString).pathExtension)
                }
                var objectKey: String
                if let pinnedKey {
                    objectKey = pinnedKey
                } else if encrypting, job.input.objectKey == nil {
                    objectKey = SharePages.encryptedKey(expiryDays: job.expiryDays)
                } else if let exact = job.input.objectKey {
                    objectKey = withNewExtension(exact)
                    // The bucket browser checked the name the user chose,
                    // not the converted one: number it rather than replace
                    // a file that already has that name.
                    if objectKey != exact {
                        objectKey = try await self.freeKey(objectKey, for: job, destination: destination, provider: provider)
                    }
                } else {
                    objectKey = UploadExpiry.key(
                        job.input.folderKey.map(withNewExtension) ?? Self.generatedKey(
                            template: template,
                            filename: filename,
                            hashes: hashes,
                            watch: watch
                        ),
                        days: job.expiryDays
                    )
                }

                // Never into history sync's folder (docs/history-sync.md).
                if SyncLayout.isSyncKey(objectKey) { throw UserKeyProblem.syncFolder }

                // The same bytes are already in this destination: copy that
                // link instead of uploading them again. If the bucket can't
                // be asked, it's uploaded.
                if canReuse, let sha256 = hashes.sha256,
                   let record = repository.reusableRecord(destinationID: destination.id, contentHash: sha256, expiryDays: job.expiryDays),
                   let publicURL = record.publicURL,
                   await Self.isStillThere(record, hasKeys: canCheckKeys, provider: provider) {
                    var link = publicURL
                    var temporaryExpiresAt: Date?
                    // An earlier upload with a page: its page link is copied.
                    let reusedKey = record.isEncrypted ? record.objectKey : record.sharePageKey ?? record.objectKey
                    if record.sharePageKey != nil, !record.isEncrypted, let page = record.sharePageURL { link = page }
                    if record.sharePageKey == nil, !record.isEncrypted, let long = self.edgeLongLink(forKey: reusedKey, destination: destination),
                       let longURL = URL(string: long.url) {
                        // A long private link (docs/aktar-edge.md, E3).
                        link = longURL
                        temporaryExpiresAt = long.expiresAt
                        self.noteEdgeLongLink(long, recordID: record.id)
                    } else if let duration = destination.temporaryLink, let s3 = provider.s3(for: \.temporaryLinks),
                       let signed = try? await s3.temporaryURL(for: reusedKey, expiresIn: duration.rawValue) {
                        link = signed
                        temporaryExpiresAt = Date.now.addingTimeInterval(TimeInterval(duration.rawValue))
                    }
                    // The earlier upload's active short link is reused
                    // (rule 9); one for a fresh temporary link is new.
                    let shortening: ShortLinkService.Attempt = job.input.shortLink == false || (temporaryExpiresAt == nil && self.shortLinks.active(for: record.id) != nil)
                        ? .skipped
                        : await self.shortLinks.shorten(link, destination: destination, temporaryExpiresAt: temporaryExpiresAt, uploadExpiresAt: record.expiresAt, isFolderFile: false, explicit: job.input.shortLink == true)
                    self.finishReused(job: job, record: record, destination: destination, link: link, shortening: shortening)
                    return
                }

                // The thumbnail is made while the file goes up, from exactly
                // what's sent (converted, metadata removed), and waited for
                // before the job finishes: a watched folder may move or
                // delete the file as soon as it has, and the copies here are
                // removed when this task ends.
                let thumbnailSource = uploadURL
                let thumbnailTask: Task<GeneratedThumbnail?, Never>? = destination.thumbnailMode == .off || zipped != nil
                    ? nil
                    : Task.detached(priority: .utility) { await ThumbnailGenerator.make(from: thumbnailSource) }

                // A path without a unique part ({uuid}, {random}, {short},
                // {md5}, {sha256}) can make a key another file already has: it's
                // numbered ("name 2.png") rather than replacing that file.
                // A watched folder replacing its own upload so the link
                // stays sends the exact key instead, and isn't numbered. A
                // key that may not list the bucket uploads as before.
                if canCheckKeys, pinnedKey == nil, generatesKey, !encrypting, job.input.folderKey == nil, !ObjectKeyGenerator.hasUniqueToken(template) {
                    do {
                        objectKey = try await self.freeKey(objectKey, for: job, destination: destination, provider: provider)
                    } catch StorageError.accessDenied {
                        // Keeps the generated key.
                    }
                }
                // Other uploads don't take it while this one is on its way.
                if hasKeys { self.keyClaims.claim(objectKey, in: Self.storageID(of: destination), for: job.id) }

                var sendURL = uploadURL
                var sendSize = fileSize
                var sendType = contentType
                var sealedFolder: URL?
                defer { if let sealedFolder { try? FileManager.default.removeItem(at: sealedFolder) } }
                if let encryptionKeys {
                    let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
                    sealedFolder = folder
                    let sealed = folder.appendingPathComponent("sealed.bin")
                    let metadata = ShareEncryption.Metadata(
                        name: filename,
                        type: SharePages.bareType(contentType),
                        size: fileSize,
                        syntax: SharePages.isTextType(contentType) ? Self.encryptedSyntax(filename) : nil
                    )
                    sendSize = try await offMain {
                        try ShareEncryption.encrypt(file: uploadURL, to: sealed, metadata: metadata, keys: encryptionKeys)
                    }
                    sendURL = sealed
                    sendType = "application/octet-stream"
                    // A new nonce makes new bytes: parts sent before can't be used.
                    if let old = job.multipartSession {
                        Self.abort(old, destination: destination)
                        job.multipartSession = nil
                    }
                }
                let bodyURL = sendURL
                let bodySize = sendSize
                let bodyType = sendType

                // Sends the file to `key`, only if the key is new when
                // `onlyIfNew`. Each try counts its progress from the start.
                // What the storage answered: a custom uploader's link and
                // deletion link come from here.
                var sent: UploadResult?
                @MainActor func send(to key: String, onlyIfNew: Bool, session: MultipartSession?, identity: MultipartFileIdentity?) async throws {
                    let fileSize = bodySize
                    let uploadURL = bodyURL
                    let contentType = bodyType
                    let reporter = ProgressReporter(total: fileSize) { progress in
                        guard case .uploading = job.state else { return }
                        job.state = .uploading(progress: progress)
                    }
                    // A recording uploaded while it ran (docs/screen-recording.md,
                    // part 2) continues its parts whatever its size.
                    if fileSize > S3Provider.multipartThreshold || session != nil, let s3 = provider.s3(for: \.multipart) {
                        try await MultipartUploader.upload(
                            provider: s3,
                            fileURL: uploadURL,
                            fileSize: fileSize,
                            objectKey: key,
                            contentType: contentType,
                            session: session,
                            identity: identity,
                            reporter: reporter,
                            ifNoneMatch: onlyIfNew
                        ) { session in
                            job.multipartSession = session
                        }
                        job.multipartSession = nil
                    } else {
                        // Everywhere else (and for any kind without
                        // multipart uploads), one streamed write.
                        sent = try await provider.upload(fileURL: uploadURL, objectKey: key, contentType: contentType, onlyIfNew: onlyIfNew) { progress in
                            guard case .uploading = job.state else { return }
                            job.state = .uploading(progress: progress)
                        }
                    }
                }

                var session: MultipartSession?
                var identity: MultipartFileIdentity?
                if !encrypting, fileSize > S3Provider.multipartThreshold || job.multipartSession != nil, destination.capabilities.multipart {
                    let keyBasis = generatesKey ? [template, filename, watch?.subpath ?? ""].joined(separator: "\u{0}") : nil
                    let fileIdentity = MultipartFileIdentity(fileURL: uploadURL, size: fileSize, contentHash: hashes.sha256, keyBasis: keyBasis)
                    identity = fileIdentity
                    session = await self.resumableSession(for: job, destination: destination, identity: fileIdentity, objectKey: objectKey)
                    if let session {
                        objectKey = session.objectKey
                        job.resuming = true
                    }
                }

                // Instant link: the link is copied now, before the bytes go,
                // and the upload is kept until they're there. (Decided here,
                // not before the task: `uploadAndWait` marks its job only
                // once `upload` has returned.)
                if hasKeys, capabilities.keyLinks, job.earlyLink == nil, !encrypting, self.instantLinksEnabled, Self.canCopyEarly(job) {
                    try await self.copyEarlyLink(job, objectKey: objectKey, destination: destination, provider: provider, filename: filename, withPage: ownPage)
                }
                // Offline, the upload waits for the network right away
                // rather than after the provider's retries.
                if !self.network.isOnline { throw URLError(.notConnectedToInternet) }
                let pinned = job.earlyLink?.objectKey
                // A try whose answer was lost may have written the key
                // already: an object there, as big as this file and written
                // since the first try, is this upload's own.
                let firstAttempt = job.firstAttemptAt ?? .now
                func isOwnEarlierWrite(_ key: String) async -> Bool {
                    guard key == pinned, let info = try? await provider.objectInfo(key: key),
                          info.size == bodySize, let written = info.lastModified else { return false }
                    return written >= firstAttempt.addingTimeInterval(-120)
                }

                if canCheckKeys, generatesKey, !encrypting, job.input.folderKey == nil, ObjectKeyGenerator.usesShortCode(template) {
                    // A key with {short} never replaces a file that has it
                    // already: a taken one is made again with a new code. A
                    // resumed multipart upload keeps its key unless that
                    // one is taken.
                    objectKey = try await ShortKeys.write(
                        firstKey: objectKey,
                        conditional: destination.capabilities.conditionalWrites,
                        newKey: {
                            UploadExpiry.key(
                                Self.generatedKey(template: template, filename: filename, hashes: hashes, watch: watch),
                                days: job.expiryDays
                            )
                        },
                        exists: { key in
                            guard try await provider.objectExists(key: key) else { return false }
                            return await !isOwnEarlierWrite(key)
                        },
                        write: { key, onlyIfNew in
                            if let resumed = session, resumed.objectKey != key {
                                Self.abort(resumed, destination: destination)
                                job.multipartSession = nil
                                job.resuming = false
                                session = nil
                            }
                            do {
                                try await send(to: key, onlyIfNew: onlyIfNew, session: session, identity: identity)
                            } catch StorageError.alreadyExists {
                                // MultipartUploader aborted it.
                                job.multipartSession = nil
                                session = nil
                                if await isOwnEarlierWrite(key) { return }
                                throw StorageError.alreadyExists
                            }
                        }
                    )
                } else {
                    try await send(to: objectKey, onlyIfNew: false, session: session, identity: identity)
                }
                // A custom uploader's server named the file and its link.
                let deletionURL = hasKeys ? nil : sent?.deletionURL
                if !hasKeys, let sent { objectKey = sent.objectKey }
                // Cancelled or undone while the last bytes went: they're
                // taken back out of the bucket.
                try await self.takeBackIfCancelled(job, objectKey: objectKey, provider: provider, deletionURL: deletionURL, remote: sent?.remote)
                var result: UploadResult
                if !hasKeys {
                    guard let sent else { throw StorageError.unsupported }
                    result = UploadResult(objectKey: sent.objectKey, publicURL: sent.publicURL, byteSize: Int(bodySize), deletionURL: sent.deletionURL, thumbnailURL: sent.thumbnailURL, remote: sent.remote)
                } else if !capabilities.keyLinks {
                    // The link the service made (a share, a public link) or
                    // a file:// URL.
                    guard let sent else { throw StorageError.unsupported }
                    result = UploadResult(objectKey: objectKey, publicURL: sent.publicURL, byteSize: Int(bodySize), remote: sent.remote)
                } else {
                    guard let publicURL = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: objectKey) else {
                        throw StorageError.invalidPublicBaseURL
                    }
                    result = UploadResult(objectKey: objectKey, publicURL: publicURL, byteSize: Int(bodySize), remote: sent?.remote)
                }
                // A download limit (docs/aktar-edge.md, E2): registered
                // before anything is copied; when that fails the file is
                // deleted again. The record's link is the limited one.
                if let max = job.input.edgeLimit {
                    let limited = try await self.registerEdgeLimit(key: objectKey, max: max, destination: destination, provider: provider)
                    result = UploadResult(objectKey: objectKey, publicURL: limited, byteSize: Int(bodySize), remote: result.remote)
                }

                // A share page: its thumbnail goes to the bucket first, as
                // the page shows it, then the page itself.
                let thumbnail = await thumbnailTask?.value
                var share: ShareOutcome?
                var shareFailure: String?
                // Comments and reactions turned on for the new page (E4).
                var feedbackOn = false
                if encrypting || ownPage {
                    try await self.takeBackIfCancelled(job, objectKey: objectKey, provider: provider)
                    let thumbnailKey = encrypting ? nil : await self.updateBucketThumbnails(thumbnail, objectKey: objectKey, destination: destination, provider: provider)
                    let pageKey = job.earlyLink?.pageKey ?? self.replacedPageKey(of: job)
                        ?? job.input.objectKey.flatMap { key in self.repository.records(key: key, destinationID: destination.id).compactMap(\.sharePageKey).first }
                        ?? SharePages.pageKey(forFileKey: objectKey)
                    do {
                        let (fileLink, fileSignedUntil) = try await self.link(toKey: objectKey, destination: destination, provider: provider)
                        let (_, pageSignedUntil) = try await self.link(toKey: pageKey, destination: destination, provider: provider)
                        let thumbnailLink = await self.thumbnailLink(key: thumbnailKey, destination: destination, provider: provider)
                        let expires = Self.pageExpiry([
                            job.expiryDays.map { Date.now.addingTimeInterval(TimeInterval($0) * 86_400) },
                            fileSignedUntil, pageSignedUntil,
                        ])
                        let text = encrypting ? nil : await Task.detached { SharePages.pageText(of: uploadURL, contentType: contentType) }.value
                        let page = self.singlePage(
                            filename: filename, fileLink: fileLink, size: fileSize, contentType: contentType,
                            thumbnailLink: thumbnailLink, text: text, expires: expires,
                            encrypted: encryptionKeys.map { (fileLink, bodySize, $0.salt != nil) }
                        )
                        // While its link is closed the page is rebuilt aside.
                        try await self.writePage(page, key: self.pageWriteKey(pageKey, destinationID: destination.id), provider: provider, destination: destination)
                        if job.input.replacing == nil {
                            feedbackOn = self.turnOnEdgeFeedback(kind: page.kind, pageKey: pageKey, destination: destination)
                        }
                        share = ShareOutcome(pageKey: pageKey, fileLink: fileLink, fragment: encryptionKeys?.fragment, keys: encryptionKeys)
                    } catch let error as CancellationError {
                        throw error
                    } catch {
                        // An encrypted file can't be shared without its page.
                        if encrypting {
                            try? await provider.delete(objectKey: objectKey)
                            throw error
                        }
                        shareFailure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    }
                }

                let link: URL
                let shortening: ShortLinkService.Attempt
                if job.input.edgeLimit != nil {
                    // The limited link as it is: no short link, no signing.
                    link = result.publicURL
                    shortening = .skipped
                } else if let early = job.earlyLink, early.objectKey == objectKey, share != nil || early.pageKey == nil {
                    // Made when the link was copied.
                    link = early.link
                    shortening = early.attempt
                } else if let share, job.input.replacing == nil {
                    // The page's link (without an encrypted one's key) is what's
                    // shortened and copied.
                    let (pageLink, pageSignedUntil) = try await self.link(toKey: share.pageKey, destination: destination, provider: provider)
                    // In workers.dev mode a page with comments is copied
                    // with the Edge host, so it goes through the Worker.
                    link = self.edgeFeedbackLink(pageLink, pageKey: share.pageKey, destination: destination, commentsOn: feedbackOn)
                    shortening = job.input.shortLink == false
                        ? .skipped
                        : await self.shortLinks.shorten(
                            link,
                            destination: destination,
                            temporaryExpiresAt: link == pageLink ? pageSignedUntil : nil,
                            uploadExpiresAt: job.expiryDays.map { Date.now.addingTimeInterval(TimeInterval($0) * 86_400) },
                            isFolderFile: false,
                            explicit: job.input.shortLink == true
                        )
                } else if let share {
                    // A replace keeps its link, and its short link.
                    link = try await self.link(toKey: share.pageKey, destination: destination, provider: provider).0
                    shortening = .skipped
                } else {
                    if let early = job.earlyLink {
                        // The key was taken after all (a {short} clash), so
                        // the copied link points elsewhere: its short link
                        // goes, and the new link is copied in its place.
                        self.deleteEarlyShortLink(early, destination: destination)
                    }
                    // Signing happens locally, so this only fails on a broken
                    // endpoint, where the public URL is the better fallback.
                    var signedLink = result.publicURL
                    var temporaryExpiresAt: Date?
                    if !encrypting, let long = self.edgeLongLink(forKey: result.objectKey, destination: destination), let longURL = URL(string: long.url) {
                        // 30 days or 1 year with Aktar Edge (docs/aktar-edge.md, E3).
                        signedLink = longURL
                        temporaryExpiresAt = long.expiresAt
                        job.edgeLongLink = long
                    } else if let duration = destination.temporaryLink, let s3 = provider.s3(for: \.temporaryLinks),
                       let signed = try? await s3.temporaryURL(for: result.objectKey, expiresIn: duration.rawValue) {
                        signedLink = signed
                        temporaryExpiresAt = Date.now.addingTimeInterval(TimeInterval(duration.rawValue))
                    }
                    link = signedLink
                    // The short link is made before anything is copied. A
                    // replace keeps the key, so its short link stays as it is
                    // (rule 8); a file of a folder uploaded with its structure
                    // isn't shortened on its own (rule 11).
                    // `short=1` / `short=0` from the local API override the
                    // destination's rules for this upload.
                    // A folder on this Mac without a Public Base URL links to
                    // the file itself: nothing to shorten.
                    shortening = job.input.replacing != nil || job.input.shortLink == false || signedLink.isFileURL
                        ? .skipped
                        : await self.shortLinks.shorten(
                            signedLink,
                            destination: destination,
                            temporaryExpiresAt: temporaryExpiresAt,
                            uploadExpiresAt: job.expiryDays.map { Date.now.addingTimeInterval(TimeInterval($0) * 86_400) },
                            isFolderFile: job.input.group.map { !$0.isDrop } ?? false,
                            explicit: job.input.shortLink == true
                        )
                }

                // Before the last look at Cancel: a copy can take a while
                // when it can't be a clone.
                let staged = await self.stage(fileURL, filename: filename, for: job, encrypted: encrypting)
                if let parallelHash { hashes.sha256 = await parallelHash.value() }
                do {
                    try await self.takeBackIfCancelled(job, objectKey: objectKey, provider: provider, shortening: shortening, destination: destination, deletionURL: deletionURL, remote: result.remote)
                } catch {
                    staged.remove()
                    throw error
                }
                if let shareFailure {
                    NotificationService.notifySharePageFailed(filename: filename, reason: shareFailure)
                }
                // A gallery's file: its thumbnail is in the bucket before the
                // gallery is written.
                var galleryThumbnailKey: String?
                if share == nil, !encrypting, job.input.group?.isGallery == true, job.input.edgeLimit == nil {
                    galleryThumbnailKey = await self.updateBucketThumbnails(thumbnail, objectKey: result.objectKey, destination: destination, provider: provider)
                }
                self.finish(job: job, result: result, destination: destination, link: link, shortening: shortening, uploadedFileURL: fileURL, filename: filename, contentHash: encrypting || job.input.edgeLimit != nil ? nil : hashes.sha256, thumbnail: thumbnail?.data, staged: staged, share: share, galleryThumbnailKey: galleryThumbnailKey)
                if job.input.edgeLimit != nil, let recordID = job.recordID {
                    // Listed in the record's Edge links with what's left.
                    EdgeLinkStore.shared.add(EdgeLinkEntry(recordId: recordID, kind: .limit, key: result.objectKey, url: result.publicURL.absoluteString,
                                                           max: job.input.edgeLimit, destinationId: destination.id))
                }
                // A long private link copied for it (E3), early or now.
                if let long = job.edgeLongLink ?? job.earlyLink?.edgeLongLink, long.key == result.objectKey {
                    self.noteEdgeLongLink(long, recordID: job.recordID)
                }
                // Copies on the mirrors, of exactly the bytes sent, in the
                // background (docs/mirror-destinations.md). Not of a file
                // with a download limit: a copy elsewhere would have none.
                if let recordID = job.recordID, job.input.edgeLimit == nil {
                    self.startMirrors(job: job, recordID: recordID, took: destination, file: bodyURL)
                }
                if share == nil, !encrypting, job.input.group?.isGallery != true, job.input.edgeLimit == nil {
                    await self.updateBucketThumbnails(thumbnail, objectKey: result.objectKey, destination: destination, provider: provider)
                }
                await self.afterUpload(job: job, result: result, destination: destination, link: share.map { UploadRecord.appendingFragment($0.fragment, to: link) } ?? link, filename: filename, credentials: credentials, pageKey: share?.pageKey)
            } catch {
                if case .cancelled = job.state {
                    self.stopped(job: job)
                } else if error is CancellationError {
                    job.state = .cancelled
                    self.withdrawEarlyLink(of: job)
                    self.stopped(job: job)
                } else {
                    self.fail(job: job, error: error, destination: destination)
                }
            }
        }
    }

    /// A job cancelled (Cancel, Undo) after its bytes were sent, before it
    /// finished: the object it wrote is deleted, with a short link made for
    /// it after the upload, and the task ends as cancelled. A replace keeps
    /// what it wrote (there's nothing to go back to).
    /// Whether an earlier upload's file is still the one uploaded, for
    /// reusing its link. A custom uploader's file can't be asked about, so
    /// history decides: it's there unless it was deleted from here.
    private static func isStillThere(_ record: UploadRecord, hasKeys: Bool, provider: any StorageBackend) async -> Bool {
        guard hasKeys else { return record.remoteDeletedAt == nil }
        guard let info = try? await provider.objectInfo(key: record.objectKey) else { return false }
        return DuplicateReuse.isUnchanged(size: info.size, lastModified: info.lastModified, uploadedSize: Int64(record.byteSize), uploadedAt: record.writtenAt)
    }

    private func takeBackIfCancelled(_ job: UploadJob, objectKey: String, provider: any StorageBackend, shortening: ShortLinkService.Attempt? = nil, destination: DestinationConfig? = nil, deletionURL: URL? = nil, remote: UploadRemote? = nil) async throws {
        guard case .cancelled = job.state else { return }
        if job.input.replacing == nil {
            if let uploader = provider as? HTTPUploaderBackend {
                // A custom uploader's file goes only through its deletion link.
                if let deletionURL { try? await uploader.delete(deletionURL: deletionURL) }
            } else if provider.config.capabilities.delete {
                // With what the service answered (a share, an asset).
                try? await provider.deleteUpload(objectKey: objectKey, remote: remote)
            }
        }
        if case .created(let pending) = shortening, job.earlyLink == nil, let destination {
            deleteUnstoredShortLink(EarlyShortLink(pending), destination: destination)
        }
        throw CancellationError()
    }

    /// The multipart upload to continue for this file, if one was started
    /// before (in this run or an earlier one). Only one that ends up where
    /// this upload would: the same key for an exact key; otherwise a key
    /// made from the same template and name, in the same "Delete after"
    /// folder. One that's too old, or that would end up somewhere else, is
    /// aborted.
    private func resumableSession(for job: UploadJob, destination: DestinationConfig, identity: MultipartFileIdentity, objectKey: String) async -> MultipartSession? {
        let store = MultipartSessionStore.shared
        var found = job.multipartSession
        if found == nil {
            found = await store.session(destinationID: destination.id, bucket: destination.bucket, identity: identity)
        }
        guard let session = found else { return nil }
        if session.isStale || session.bucket != destination.bucket || session.destinationID != destination.id {
            // Aborted where it was started (a recording's, when the
            // destination changed while it ran).
            Self.abort(session, destination: destinationStore.destination(id: session.destinationID) ?? destination)
            job.multipartSession = nil
            return nil
        }
        let sameTarget: Bool
        if job.input.objectKey != nil || job.input.folderKey != nil || job.earlyLink != nil {
            // An exact key, or the one a copied link points at.
            sameTarget = session.objectKey == objectKey
        } else {
            sameTarget = session.keyBasis != nil && session.keyBasis == identity.keyBasis
                && UploadExpiry.days(forKey: session.objectKey) == UploadExpiry.days(forKey: objectKey)
        }
        guard sameTarget else {
            // Unless another upload of the same file is sending it now.
            if !jobs.contains(where: { $0 !== job && $0.multipartSession?.id == session.id }) {
                Self.abort(session, destination: destination)
            }
            job.multipartSession = nil
            return nil
        }
        return session
    }

    /// `key`, or a numbered one when it's taken; see `KeyClaims`.
    private func freeKey(_ key: String, for job: UploadJob, destination: DestinationConfig, provider: any StorageBackend) async throws -> String {
        try await keyClaims.freeKey(key, in: Self.storageID(of: destination), for: job.id) { try await provider.objectExists(key: $0) }
    }

    /// The key `template` gives. A file from a watched folder that keeps its
    /// subfolders goes under them, also when the template has no {subpath}.
    static func generatedKey(template: String, filename: String, hashes: ContentHashes, watch: WatchUploadContext?) -> String {
        let key = ObjectKeyGenerator.generate(
            template: template,
            originalFilename: filename,
            hashes: hashes,
            folder: watch?.folderName ?? "",
            subpath: watch?.subpath ?? ""
        )
        guard let watch, watch.keepStructure, !template.contains("{subpath}") else { return key }
        return WatchKeys.insertingSubpath(watch.subpath, into: key)
    }

    /// "a/photo.png" with "webp" gives "a/photo.webp".
    nonisolated static func replacingExtension(of key: String, with newExtension: String) -> String {
        let directory = (key as NSString).deletingLastPathComponent
        let name = (key as NSString).lastPathComponent
        let base = (name as NSString).deletingPathExtension
        let newName = newExtension.isEmpty ? base : base + "." + newExtension
        return directory.isEmpty ? newName : directory + "/" + newName
    }

    /// A job that ended without finishing: cancelled.
    private func stopped(job: UploadJob) {
        TempFiles.removeIfOwned(job.input.fileURL)
        reportWatched(job, .cancelled)
        ended(job)
        drainQueue()
    }

    private func reportWatched(_ job: UploadJob, _ outcome: WatchUploadOutcome) {
        guard job.input.watch != nil else { return }
        onWatchedUploadFinished?(job, outcome)
    }

    /// Nothing was uploaded: the link of `record` is copied, and history
    /// keeps that one entry.
    private func finishReused(job: UploadJob, record: UploadRecord, destination: DestinationConfig, link: URL, shortening: ShortLinkService.Attempt) {
        // This file has that link too (Finder badges).
        repository.onRecorded?(record, job.input.fileURL)
        TempFiles.removeIfOwned(job.input.fileURL)
        job.reused = true
        job.recordID = record.id
        deleteMovedOriginal(of: job, newRecordID: record.id)
        job.state = .succeeded(publicURLString: record.publicURLString)
        let (shortURL, shortFailure) = shortLink(shortening, recordID: record.id, link: link, publicURL: record.publicURL)
        job.shortLinkError = shortFailure
        if let shortFailure {
            NotificationService.notifyShortLinkFailed(filename: record.localFilename, reason: shortFailure, uploadID: record.id)
        }
        if job.input.watch != nil {
            reportWatched(job, .succeeded(WatchUploadSuccess(
                objectKey: record.objectKey,
                publicURL: record.publicURLString,
                link: link.absoluteString,
                reused: true,
                byteSize: Int64(record.byteSize),
                destinationID: destination.id,
                filename: record.localFilename,
                contentHash: job.originalContentHash,
                shortUrl: shortURL?.absoluteString
            )))
        } else if let group = job.input.group, openGroups[group.id] != nil {
            openGroups[group.id]?[group.index] = format(link, shortURL: shortURL, filename: record.localFilename, for: destination, copied: copiedLink(for: job, destination: destination))
            if group.isGallery {
                galleryEntries[group.id]?[group.index] = GalleryEntry(
                    recordID: record.id, objectKey: record.objectKey, name: record.localFilename, size: Int64(record.byteSize),
                    type: record.mimeType, thumbnailKey: nil, expiresAt: record.expiresAt, isNew: false, position: group.index
                )
            }
            finishGroupIfDone(group)
        } else if job.input.isCollected {
            // Collected from a file request or imported: nothing to copy or announce.
        } else {
            let fileLink = record.sharePageKey != nil ? record.publicURL : nil
            copyLink(format(link, shortURL: shortURL, filename: record.localFilename, for: destination, fileURL: fileLink, copied: copiedLink(for: job, destination: destination)), for: job)
            if job.linkChangedWithDestination {
                job.linkChangedWithDestination = false
                NotificationService.notifyLinkChangedWithDestination(filename: record.localFilename)
            }
            if showsSuccessNotifications, shortFailure == nil {
                NotificationService.notifyUploadReused(filename: record.localFilename, identifier: notificationID(for: job), actionID: job.actionID)
                noteNotification(for: job)
            }
            closePanelIfWanted()
        }
        ended(job)
        drainQueue()
    }

    /// Copies of what was uploaded, waiting for `finish`.
    private struct StagedCopies: Sendable {
        var image: URL?
        var media: URL?

        func remove() {
            for url in [image, media].compactMap({ $0 }) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// The bytes that were uploaded, kept for the text in images index
    /// (docs/library.md, part 5) and for a transcript
    /// (docs/local-transcripts.md) before the temporary file goes or a
    /// watched folder moves its file.
    private func stage(_ fileURL: URL, filename: String, for job: UploadJob, encrypted: Bool) async -> StagedCopies {
        guard !encrypted else { return StagedCopies() }
        let images = textIndex?.stagingFolder
        let media = job.input.request == nil ? transcripts?.stagingFolder : nil
        guard images != nil || media != nil else { return StagedCopies() }
        let replacing = job.input.replacing != nil
        return await Task.detached(priority: .userInitiated) {
            let mimeType = ContentTypeResolver.resolve(for: fileURL)
            var staged = StagedCopies()
            if let images, TextIndexEligibility.isImage(mimeType: mimeType, filename: filename) {
                staged.image = TextIndexQueue.stage(fileURL, in: images)
            }
            if let media, TranscriptEligibility.isMedia(mimeType: mimeType, filename: filename) {
                staged.media = TranscriptQueue.stage(fileURL, in: media, replacing: replacing)
            }
            return staged
        }.value
    }

    /// `link` is what's copied: the public URL, or a temporary link when
    /// the destination is set to one, unless `shortening` made a short
    /// link for it. History keeps the public URL. `filename` is the name
    /// the upload goes by, with the extension of a converted photo.
    private func finish(job: UploadJob, result: UploadResult, destination: DestinationConfig, link: URL, shortening: ShortLinkService.Attempt, uploadedFileURL: URL, filename: String, contentHash: String?, thumbnail: Data?, staged: StagedCopies, share: ShareOutcome? = nil, galleryThumbnailKey: String? = nil) {
        job.state = .succeeded(publicURLString: result.publicURL.absoluteString)
        TempFiles.removeIfOwned(job.input.fileURL)
        var input = job.input
        input.originalFilename = filename
        let record = if let replacing = job.input.replacing {
            repository.replace(recordID: replacing.recordID, result: result, input: input, destination: destination, expiryDays: job.expiryDays, uploadedFileURL: uploadedFileURL, contentHash: contentHash, thumbnail: thumbnail)
        } else {
            repository.record(result: result, input: input, destination: destination, expiryDays: job.expiryDays, uploadedFileURL: uploadedFileURL, contentHash: contentHash, thumbnail: thumbnail)
        }
        job.recordID = record.id
        if let captureID = job.input.captureID {
            // The quick access card turns Upload into Copy Link.
            NotificationCenter.default.post(name: .aktarCaptureUploaded, object: nil, userInfo: ["captureID": captureID, "recordID": record.id])
        }
        if let tried = job.fallbackTry {
            record.fallbackFrom = tried.primary.name
        }
        if let share {
            record.sharePageKey = share.pageKey
            if let keys = share.keys {
                record.encryptionKey = ShareEncryption.base64URL(keys.key)
                record.encryptionSalt = keys.salt.map(ShareEncryption.hex)
            }
        }
        if let request = job.input.request {
            record.requestID = request.id
            record.requestTitle = request.title
            record.requestNote = request.note
        }
        // A custom uploader's answer (docs/custom-uploaders.md).
        if result.deletionURL != nil || result.thumbnailURL != nil {
            record.deletionURL = result.deletionURL?.absoluteString
            record.thumbnailURL = result.thumbnailURL?.absoluteString
        }
        // The service's ids (docs/more-destinations.md); a replace keeps
        // the new file's.
        if result.remote != nil || record.remote != nil {
            record.remote = result.remote
        }
        if share != nil || job.fallbackTry != nil || job.input.request != nil || result.deletionURL != nil || result.thumbnailURL != nil || result.remote != nil { try? repository.modelContext.save() }
        if let textIndex {
            textIndex.uploaded(record, staged: staged.image, replaced: job.input.replacing != nil)
        } else if let image = staged.image {
            try? FileManager.default.removeItem(at: image)
        }
        if let transcripts {
            transcripts.uploaded(record, staged: staged.media, replaced: job.input.replacing != nil)
        } else if let media = staged.media {
            try? FileManager.default.removeItem(at: media)
        }
        // A move's Undo would leave nothing: the original goes below.
        if job.input.replacing == nil, job.input.movingFrom == nil, let action = job.actionID.flatMap({ actions[$0] }) {
            action.recordIDs.append(record.id)
        }
        deleteMovedOriginal(of: job, newRecordID: record.id)
        if job.isInOutbox {
            outbox.remove(job.id)
            job.isInOutbox = false
        }
        let (shortURL, shortFailure) = shortLink(shortening, recordID: record.id, link: link, publicURL: share != nil ? link : result.publicURL)
        job.shortLinkError = shortFailure
        if let shortFailure {
            NotificationService.notifyShortLinkFailed(filename: filename, reason: shortFailure, uploadID: record.id)
        }
        let copied = copiedLink(for: job, destination: destination)
        let text = share.map { shareText(link: link, shortURL: shortURL, filename: filename, destination: destination, share: $0, copied: copied) }
            ?? format(link, shortURL: shortURL, filename: filename, for: destination, copied: copied)
        NotificationCenter.default.post(
            name: .aktarUploadSucceeded,
            object: destination.id,
            userInfo: ["objectKey": result.objectKey, "byteSize": Int64(result.byteSize)]
        )

        if let tried = job.fallbackTry, !job.input.isCollected {
            NotificationService.notifyFallbackUsed(filename: filename, fallback: destination.name, primary: tried.primary.name, reason: tried.primaryError)
        }

        // A watched folder's file: the folder decides what's copied and
        // announced. A file from a folder waits for the rest of it: the
        // links are copied together, with one notification, once the last
        // is done.
        if job.input.watch != nil {
            // An encrypted one's link carries its key, also after a short link.
            let fragment = share?.fragment
            reportWatched(job, .succeeded(WatchUploadSuccess(
                objectKey: result.objectKey,
                publicURL: result.publicURL.absoluteString,
                link: UploadRecord.appendingFragment(fragment, to: link).absoluteString,
                reused: false,
                byteSize: Int64(result.byteSize),
                destinationID: destination.id,
                filename: filename,
                contentHash: job.originalContentHash,
                shortUrl: shortURL.map { UploadRecord.appendingFragment(fragment, to: $0).absoluteString }
            )))
        } else if let group = job.input.group, openGroups[group.id] != nil {
            openGroups[group.id]?[group.index] = text
            if group.isGallery {
                galleryEntries[group.id]?[group.index] = GalleryEntry(
                    recordID: record.id, objectKey: result.objectKey, name: filename, size: Int64(result.byteSize),
                    type: SharePages.bareType(ContentTypeResolver.resolve(for: uploadedFileURL)), thumbnailKey: galleryThumbnailKey,
                    expiresAt: record.expiresAt, isNew: true, position: group.index
                )
            }
            finishGroupIfDone(group)
        } else if job.input.isCollected {
            // Collected from a file request (the request says what came in)
            // or imported from another service (its sheet does).
        } else {
            if let early = job.earlyLink, early.objectKey != result.objectKey || (early.pageKey != nil && share == nil) {
                // The key changed after the link was copied (or its page
                // couldn't be written): the new one takes its place, if the
                // clipboard still holds it.
                if clipboardStillHolds(early.copiedText, for: job) { copyLink(text, for: job) }
                if early.objectKey != result.objectKey { NotificationService.notifyLinkChanged(filename: filename) }
            } else if job.earlyLink == nil {
                if let replaced = job.fallbackTry?.earlyCopiedText {
                    // The primary's link was copied early: the fallback's
                    // takes its place only while it's still there.
                    if clipboardStillHolds(replaced, for: job) { copyLink(text, for: job) }
                } else {
                    copyLink(text, for: job)
                }
                if job.linkChangedWithDestination {
                    job.linkChangedWithDestination = false
                    NotificationService.notifyLinkChangedWithDestination(filename: filename)
                }
            }
            if job.fallbackTry != nil {
                // Told above, with why.
            } else if showsSuccessNotifications, shortFailure == nil {
                if job.input.replacing != nil {
                    NotificationService.notifyReplaced(filename: filename)
                } else {
                    NotificationService.notifyUploadSucceeded(filename: filename, expiryDays: job.expiryDays, identifier: notificationID(for: job), actionID: job.actionID, uploadID: record.id)
                    noteNotification(for: job)
                }
            } else {
                // A "still uploading" notice would be out of date now.
                NotificationService.remove(identifier: notificationID(for: job))
            }
            if job.earlyLink == nil { closePanelIfWanted() }
        }
        if let action = job.actionID.flatMap({ actions[$0] }) { extendUndo(action) }

        ended(job)
        drainQueue()
    }

    /// After an upload: its thumbnail goes to the bucket when the
    /// destination keeps them there. Any other thumbnail at that key (in
    /// another profile's folder on this bucket, or one that couldn't be
    /// replaced) belongs to a file that was there before, so it goes.
    /// Returns the key of the thumbnail saved, for a share page.
    @discardableResult
    func updateBucketThumbnails(_ thumbnail: GeneratedThumbnail?, objectKey: String, destination: DestinationConfig, provider: any StorageBackend) async -> String? {
        guard destination.capabilities.bucketThumbnails else { return nil }
        var stale = thumbnailPrefixes(for: destination)
        guard !stale.isEmpty else { return nil }
        var saved: String?
        if let prefix = destination.bucketThumbnailPrefix, let thumbnail, thumbnail.isWebP,
           (try? await BucketThumbnails.save(thumbnail.data, for: objectKey, prefix: prefix, provider: provider)) != nil {
            stale.removeAll { $0 == prefix }
            saved = ThumbnailKeys.key(for: objectKey, prefix: prefix)
        }
        try? await BucketThumbnails.delete(for: objectKey, prefixes: stale, provider: provider)
        return saved
    }

    /// A replace, and a watched folder writing over its own upload so the
    /// link stays, clear Cloudflare's cache when the destination is set up
    /// for it. Then an upload made by hand runs the destination's hooks.
    private func afterUpload(job: UploadJob, result: UploadResult, destination: DestinationConfig, link: URL, filename: String, credentials: StorageCredentials, pageKey: String? = nil) async {
        let replaced = job.input.replacing != nil || (job.input.watch != nil && job.input.objectKey != nil)
        if replaced {
            RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: result.objectKey)
            if CloudflarePurge.isSetUp(destination, credentials: credentials),
               let zone = destination.cloudflareZoneId, let token = credentials.cloudflareToken {
                // The rewritten page too.
                let pageURL = pageKey.flatMap { PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: $0) }
                do {
                    try await CloudflarePurge.purge(urls: [result.publicURL] + [pageURL].compactMap { $0 }, zoneID: zone, token: token)
                } catch {
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    NotificationService.notifyPurgeFailed(filename: filename, reason: reason)
                }
            }
        }
        guard job.input.watch == nil, !job.input.isCollected else { return }
        DestinationHooks.shared.run(after: .init(
            fileURL: job.input.fileURL,
            filename: filename,
            byteSize: Int64(result.byteSize),
            objectKey: result.objectKey,
            link: link.absoluteString,
            replaced: job.input.replacing != nil,
            shortUrl: job.recordID.flatMap { shortLinks.active(for: $0)?.shortUrl }
        ), destination: destination)
    }

    /// The thumbnail folders in `destination`'s bucket; see
    /// `ThumbnailKeys.bucketPrefixes`.
    func thumbnailPrefixes(for destination: DestinationConfig) -> [String] {
        ThumbnailKeys.bucketPrefixes(for: destination, among: destinationStore.destinations)
    }

    /// `fileURL` is the file's own link when `link` is its share page.
    /// `copied` picks which of them goes into the text (see `CopiedLink`).
    func format(_ link: URL, shortURL: URL? = nil, filename: String, for destination: DestinationConfig, fileURL: URL? = nil, copied: CopiedLink = .best) -> String {
        let chosen = copied.choose(link: link, shortURL: shortURL, fileURL: fileURL)
        return OutputFormatter.format(publicURL: chosen.link, shortURL: chosen.shortURL, mode: outputMode(for: destination), filename: filename, customTemplate: customTemplate, fileURL: chosen.fileURL)
    }

    /// The link a finished upload copies: the upload's own choice (Shift),
    /// else its destination's.
    func copiedLink(for job: UploadJob, destination: DestinationConfig) -> CopiedLink {
        job.input.copiedLink ?? destination.copiedLink ?? .best
    }

    /// The short link to copy for an upload, from what `shorten` did: the
    /// one it made (now stored), or, when it skipped and `link` is the
    /// public URL, the upload's active one (a replace, a reused link).
    /// The failure message when it couldn't be made.
    private func shortLink(_ shortening: ShortLinkService.Attempt, recordID: UUID, link: URL, publicURL: URL?) -> (URL?, String?) {
        switch shortening {
        case .created(let pending):
            return (shortLinks.store(pending, uploadID: recordID).url, nil)
        case .failed(let message):
            return (nil, message)
        case .skipped:
            guard link == publicURL else { return (nil, nil) }
            return (shortLinks.active(for: recordID)?.url, nil)
        }
    }

    /// Retry on a failed short link's notification, and Create Short Link:
    /// makes one for the upload and copies it as its destination's "Copy
    /// as" says. Failing again says so again.
    func retryShortLink(uploadID: UUID) async {
        guard let record = repository.record(id: uploadID) else { return }
        let filename = record.localFilename
        do {
            let short = try await createShortLink(for: record)
            guard let shortURL = short.url, let longURL = URL(string: short.targetUrl) ?? record.publicURL else { return }
            if record.isEncrypted {
                ClipboardService.copy(UploadRecord.appendingFragment(record.encryptionFragment, to: shortURL).absoluteString)
            } else if let destination = destinationStore.destination(for: record) {
                ClipboardService.copy(format(longURL, shortURL: shortURL, filename: filename, for: destination, fileURL: record.sharePageKey != nil ? record.publicURL : nil))
            } else {
                ClipboardService.copy(shortURL.absoluteString)
            }
            NotificationService.notifyShortLinkCopied(filename: filename)
        } catch {
            let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            NotificationService.notifyShortLinkFailed(filename: filename, reason: reason, uploadID: uploadID)
        }
    }

    /// Create Short Link in the Library.
    /// A short link for the upload's page when it has one (never with an
    /// encrypted one's key), otherwise for its file.
    func createShortLink(for record: UploadRecord) async throws -> ShortLink {
        try await shortLinks.createShortLink(for: record) { [weak self] duration in
            guard let self else { throw CancellationError() }
            return try await self.temporaryURL(for: record, validFor: duration, page: record.sharePageKey != nil)
        }
    }

    /// `record`'s link as the destination's "Copy as" says, with its short
    /// link when it has one (or `mode` instead of the destination's). An
    /// upload with a share page gives its page (images, videos and audio
    /// embed the file); an encrypted one always its plain link with the key.
    func formattedLink(for record: UploadRecord, mode: OutputMode? = nil) -> String {
        formattedLink(for: record, mode: mode, short: shortLinks.active(for: record.id)?.url)
    }

    /// With the short link already looked up.
    func formattedLink(for record: UploadRecord, mode: OutputMode?, short: URL?) -> String {
        guard let url = record.sharePageURL ?? record.publicURL else { return record.publicURLString }
        if record.isEncrypted {
            return UploadRecord.appendingFragment(record.encryptionFragment, to: short ?? url).absoluteString
        }
        let destination = destinationStore.destination(for: record)
        let mode = mode ?? destination.map(outputMode(for:)) ?? outputMode
        return OutputFormatter.format(
            publicURL: url, shortURL: short, mode: mode, filename: record.localFilename, customTemplate: customTemplate,
            fileURL: record.sharePageKey != nil ? record.publicURL : nil
        )
    }

    /// What Copy gives for an upload: its short link, or its page (with an
    /// encrypted one's key), or its file.
    func copyText(for record: UploadRecord) -> String {
        if let short = shortLinks.active(for: record.id)?.url {
            return UploadRecord.appendingFragment(record.encryptionFragment, to: short).absoluteString
        }
        return record.shareURLString
    }

    /// `link` as the destination's "Copy as" formats it, for copying the
    /// links of a watched folder's uploads. An encrypted destination's are
    /// plain links.
    func formatted(_ link: URL, shortURL: URL? = nil, filename: String, destinationID: UUID) -> String {
        guard let destination = destinationStore.destinations.first(where: { $0.id == destinationID }),
              destination.encryption == nil else {
            return (shortURL ?? link).absoluteString
        }
        return format(link, shortURL: shortURL, filename: filename, for: destination)
    }

    func closePanelIfWanted() {
        let closeAfterUpload = UserDefaults.standard.object(forKey: "closePopoverAfterUpload") as? Bool ?? true
        if closeAfterUpload {
            NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        }
    }

    /// Once none of a folder's files is waiting or uploading, copies the
    /// links of the ones that made it, one per line and in folder order.
    /// Failed files (and ones waiting for the network) have their own
    /// notifications and are retried; a retry then copies just its own link.
    private func finishGroupIfDone(_ group: UploadGroup) {
        guard let links = openGroups[group.id] else { return }
        let stillGoing = jobs.contains { job in
            guard job.input.group?.id == group.id else { return false }
            switch job.state {
            case .waiting, .uploading: return true
            case .succeeded, .failed, .offline, .cancelled: return false
            }
        }
        guard !stillGoing else { return }
        openGroups[group.id] = nil
        let gallery = galleryEntries.removeValue(forKey: group.id)
        guard !links.isEmpty else { return }
        let groupJob = jobs.first { $0.input.group?.id == group.id }
        let action = groupJob?.actionID.flatMap { actions[$0] }
        // Undo is taking the files back: nothing to copy or announce.
        if action?.isUndoing == true { return }
        if let gallery, let destination = groupJob?.destination, !gallery.isEmpty {
            let entries = gallery.keys.sorted().compactMap { gallery[$0] }
            Task { await finishGallery(group, entries: entries, destination: destination, action: action) }
            return
        }
        var output = links.keys.sorted().compactMap { links[$0] }.joined(separator: "\n")
        // A guide without a share page: Markdown with the files' links.
        if let guide = group.steps, guide.copyMarkdown {
            output = guide.markdown(pageLink: nil, files: links.keys.sorted().compactMap { index in links[index].map { (index, $0) } })
        }
        if let action {
            copy(output, in: action)
        } else {
            ClipboardService.copy(output)
        }
        let summary = links.count == group.count
            ? String(localized: "\(group.name) (\(group.count) files)")
            : String(localized: "\(group.name) (\(links.count) of \(group.count) files)")
        if showsSuccessNotifications {
            let identifier = "aktar.upload.group.\(group.id.uuidString)"
            NotificationService.notifyUploadSucceeded(filename: summary, identifier: identifier, actionID: action?.id)
            action?.notificationIDs.insert(identifier)
        }
        if let action { extendUndo(action) }
        closePanelIfWanted()
    }

    /// A failure for want of a connection (or while offline) waits for the
    /// network, also for a job whose link wasn't copied yet; a watched
    /// folder's files have their own retries, and a job someone waits for
    /// reports the failure. Anything else fails and waits for Retry.
    private func fail(job: UploadJob, error: Error, destination: DestinationConfig) {
        var message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        // The destination's fallback takes it (docs/mirror-destinations.md);
        // when the fallback was the one that failed, both reasons are told
        // and the job goes back to its own destination for Retry.
        if let fallback = fallbackDestination(for: job, error: error, destination: destination) {
            ended(job)
            startFallback(job, to: fallback, primaryError: message)
            drainQueue()
            return
        }
        if job.fallbackTry != nil {
            message = fallbackFailedMessage(job, fallbackError: message)
        }
        if job.input.watch == nil, !job.isWaitedFor, Self.isTransient(error) || !network.isOnline {
            job.state = .offline(message)
            job.offlineRetries += 1
            job.nextRetryAt = Date.now.addingTimeInterval(OfflineRetry.delay(afterTries: job.offlineRetries))
            if job.offlineRetries == 1 {
                NotificationService.notifyWaitingForNetwork(filename: job.displayName, linkCopied: job.earlyLink != nil, identifier: notificationID(for: job), actionID: job.actionID)
                noteNotification(for: job)
            }
            scheduleOfflineRetry()
            ended(job)
            drainQueue()
            return
        }
        job.state = .failed(message)
        if job.isInOutbox, let entry = outboxEntry(for: job, failure: message) {
            outbox.update(entry)
        }
        if job.input.watch != nil {
            reportWatched(job, .failed(message: message, retryable: Self.isTransient(error)))
        } else if job.input.imported == nil {
            // An imported file's failure is counted in its sheet.
            NotificationService.notifyUploadFailed(filename: job.displayName, reason: message, linkCopied: job.earlyLink != nil, identifier: notificationID(for: job))
        }
        if let group = job.input.group { finishGroupIfDone(group) }

        ended(job)
        drainQueue()
    }
}

extension UploadManager {
    /// A failure worth retrying later on its own: the network was down or
    /// the provider busy (`S3Transfer` reports both as `.network`).
    nonisolated static func isTransient(_ error: Error) -> Bool {
        if case StorageError.network = error { return true }
        if error is URLError || error is WatchedFileChangedError { return true }
        let description = String(describing: error).lowercased()
        return description.contains("timed out") || description.contains("network connection")
            || description.contains("internalerror") || description.contains("serviceunavailable")
    }

    /// Deletes the upload of a file deleted from a watched folder, the way
    /// the Library deletes one: through `deleteRemote`, so its history
    /// entries go too. Without any (removed from history), the object is
    /// deleted directly.
    func deleteWatchedUpload(key: String, destinationID: UUID, folderID: UUID) async throws {
        let records = repository.records(key: key, destinationID: destinationID).filter { $0.watchedFolderID == folderID }
        // The newest one, so the file goes unless another upload (not from
        // this folder) replaced it since.
        if let newest = records.max(by: { $0.createdAt < $1.createdAt }) {
            try await galleries.together {
                try await deleteRemote(newest)
                for record in records where record.id != newest.id { repository.delete(record) }
            }
            return
        }
        guard let destination = destinationStore.destinations.first(where: { $0.id == destinationID }) else { return }
        let provider = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
        if destination.usesTrash {
            try await trashObject(key: key, destination: destination, provider: provider)
            return
        }
        try await BucketThumbnails.delete(for: key, prefixes: thumbnailPrefixes(for: destination), provider: provider)
        let lost = galleries.lost(key: key, destination: destination)
        try await provider.delete(objectKey: key)
        RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: key)
        // What Aktar Edge kept about it (docs/aktar-edge.md, E2).
        forgetDeletedKeyOnEdge(key, records: [], destination: destination, provider: provider)
        await galleries.update(lost: lost)
    }

    /// Whether history has the object at `key` from anything but this
    /// watched folder.
    func isInHistory(key: String, destinationID: UUID, excludingFolderID folderID: UUID) -> Bool {
        repository.records(key: key, destinationID: destinationID).contains { $0.watchedFolderID != folderID }
    }

    /// Whether the bucket has `key`, `size` bytes long. A watched folder
    /// checks this before it moves an uploaded file away.
    func verifyUploaded(key: String, destinationID: UUID, size: Int64) async -> Bool {
        guard let destination = destinationStore.destinations.first(where: { $0.id == destinationID }),
              let credentials = try? KeychainService.load(for: destination.id) else { return false }
        let provider = StorageBackends.make(config: destination, credentials: credentials)
        return (try? await provider.objectSize(key: key)) == size
    }
}

/// How an upload someone waits for (the local API, Shortcuts) ended.
enum UploadWaitResult {
    /// `reused`: nothing was uploaded, the same file was already there and
    /// this is its earlier upload.
    /// `shortLinkError`: its short link couldn't be made, so the original
    /// link was copied.
    case succeeded(UploadRecord, reused: Bool, shortLinkError: String? = nil)
    case failed(String)
    case cancelled
}

extension UploadManager {
    /// Queues one upload and waits for it to settle. A folder goes up as one
    /// ZIP, so there's one upload to wait for. Without a destination, it goes
    /// where "Use for" sends it. Nil when there's no destination at all.
    func uploadAndWait(_ input: UploadInput, to destination: DestinationConfig? = nil, expiryDays: Int? = nil) async -> UploadWaitResult? {
        var input = input
        input.asZip = true
        input.isUnattended = true
        guard destination != nil || routedDestination(for: input) != nil else { return nil }
        upload([input], to: destination, expiryDays: expiryDays)
        guard let job = jobs.first(where: { $0.input.fileURL == input.fileURL && $0.input.replacing == input.replacing }) else {
            return .failed(String(localized: "The upload could not be queued."))
        }
        // Set before the job's task first runs (that's a later turn of the
        // main actor), so a failure is reported instead of waited out.
        job.isWaitedFor = true
        return await settle(job)
    }

    /// Import from Another Service (docs/aktar-edge.md, N4): one file
    /// through `destination`'s normal upload (path template, image
    /// processing), keeping its name, with no short link, share page,
    /// Delete After, copied link or notification, and the service's date
    /// on the record. Waits for it to settle.
    func importAndWait(fileURL: URL, filename: String, imported: ImportedUpload, to destination: DestinationConfig) async -> UploadWaitResult {
        var input = UploadInput(fileURL: fileURL, originalFilename: filename, source: .filePicker)
        input.imported = imported
        input.isUnattended = true
        input.shortLink = false
        input.skipsSensitiveCheck = true
        upload([input], to: destination, expiryDays: nil)
        guard let job = jobs.first(where: { $0.input.fileURL == fileURL && $0.input.imported != nil }) else {
            return .failed(String(localized: "The upload could not be queued."))
        }
        job.isWaitedFor = true
        let id = job.id
        return await withTaskCancellationHandler {
            await settle(job)
        } onCancel: {
            // Cancel stops the file under way too.
            Task { @MainActor [weak self] in
                guard let self, let job = self.jobs.first(where: { $0.id == id }) else { return }
                self.cancel(job)
            }
        }
    }

    /// Waits until the job succeeds, fails or is cancelled. One that ended
    /// without succeeding is dismissed: whoever waited reports it, and its
    /// staged file may be gone, so it couldn't be retried.
    func settle(_ job: UploadJob) async -> UploadWaitResult {
        while true {
            switch job.state {
            case .succeeded:
                if let id = job.recordID, let record = repository.record(id: id) {
                    return .succeeded(record, reused: job.reused, shortLinkError: job.shortLinkError)
                }
                return .failed(String(localized: "The upload finished but its history entry is missing."))
            case .failed(let message), .offline(let message):
                dismiss(job)
                return .failed(message)
            case .cancelled:
                dismiss(job)
                return .cancelled
            case .waiting, .uploading:
                // Asking again and again made each of a script's uploads wait.
                await withCheckedContinuation { continuation in
                    withObservationTracking { _ = job.state } onChange: { continuation.resume() }
                }
            }
        }
    }

    // MARK: - Replace

    /// Writes `fileURL` over the upload, at its key, so its link keeps
    /// working: the destination's metadata removal and resizing apply, a
    /// format conversion doesn't (the key keeps its extension). History
    /// keeps the entry, with the new size and a "Replaced" date; an expiring
    /// file starts its days again. Then Cloudflare's cache is cleared and
    /// the destination's hooks run, when it's set up for them.
    @discardableResult
    func replace(_ record: UploadRecord, with fileURL: URL) throws -> UploadInput {
        guard let destination = destinationStore.destination(for: record) else {
            throw StorageError.unknown(String(localized: "This upload's destination was removed."))
        }
        let input = Self.replaceInput(fileURL: fileURL, key: record.objectKey, recordID: record.id)
        upload([input], to: destination)
        return input
    }

    /// The same for an object in the bucket view. Its newest history entry,
    /// if it has one, is updated; otherwise the replace is added to history.
    @discardableResult
    func replaceObject(key: String, in destination: DestinationConfig, with fileURL: URL) -> UploadInput {
        let newest = repository.records(key: key, destinationID: destination.id).max { $0.createdAt < $1.createdAt }
        let input = Self.replaceInput(fileURL: fileURL, key: key, recordID: newest?.id)
        upload([input], to: destination)
        return input
    }

    func replaceAndWait(_ record: UploadRecord, with fileURL: URL) async -> UploadWaitResult {
        do {
            let input = try replace(record, with: fileURL)
            return await settle(input)
        } catch {
            return .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func replaceObjectAndWait(key: String, in destination: DestinationConfig, with fileURL: URL) async -> UploadWaitResult {
        await settle(replaceObject(key: key, in: destination, with: fileURL))
    }

    private func settle(_ input: UploadInput) async -> UploadWaitResult {
        guard let job = jobs.first(where: { $0.input.fileURL == input.fileURL && $0.input.replacing == input.replacing }) else {
            return .failed(String(localized: "The upload could not be queued."))
        }
        job.isWaitedFor = true
        return await settle(job)
    }

    private static func replaceInput(fileURL: URL, key: String, recordID: UUID?) -> UploadInput {
        var input = UploadInput(fileURL: fileURL, originalFilename: fileURL.lastPathComponent, source: .filePicker)
        input.objectKey = key
        input.asZip = true
        input.replacing = ReplaceTarget(recordID: recordID)
        return input
    }
}

/// Runs `body` off the main actor, cancelled along with the calling task.
private func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    let task = Task.detached(priority: .userInitiated, operation: body)
    return try await withTaskCancellationHandler {
        try await task.value
    } onCancel: {
        task.cancel()
    }
}
