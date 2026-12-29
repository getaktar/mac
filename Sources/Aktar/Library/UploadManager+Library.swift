import Foundation
import Observation
import UniformTypeIdentifiers

/// Progress of a remote bulk action (docs/library.md, 3.0): n of m, bytes
/// for a ZIP, and Cancel.
@MainActor
@Observable
final class BulkProgress {
    let title: String
    var total: Int
    var done = 0
    var bytesDone: Int64 = 0
    var bytesTotal: Int64 = 0
    var currentName = ""
    private(set) var isCancelled = false

    init(title: String, total: Int) {
        self.title = title
        self.total = total
    }

    func cancel() { isCancelled = true }
}

/// What Undo of a move puts back.
struct MoveUndo: Sendable {
    var recordID: UUID
    var destinationID: UUID
    var oldKey: String
    var newKey: String
    var oldExpiresAt: Date?
    var oldExpiryByApp: Bool?
}

/// What Undo of Delete After puts back for an app-mode change.
struct ExpiryUndo: Sendable {
    var recordID: UUID
    var expiresAt: Date?
    var expiryByApp: Bool?
}

/// One file for Download as ZIP.
struct ZipSource: Sendable {
    var id: UUID
    var name: String
    var size: Int64
    var destinationID: UUID
    var key: String?
    /// For a file without a key (a custom uploader's): its public link.
    var url: URL?
}

/// Bulk actions that reach storage (docs/library.md, part 3).
extension UploadManager {
    // MARK: - Facts

    func bulkDestination(_ id: UUID) -> BulkDestination? {
        destinationStore.destination(id: id).map {
            BulkDestination(config: $0, expiryDurations: ExpiryRuleStore.shared.durations($0.id))
        }
    }

    func bulkItem(_ record: UploadRecord) -> BulkItem {
        bulkItem(record, destination: bulkDestination(record.destinationID), hasActiveShortLink: shortLinks.active(for: record.id) != nil)
    }

    /// The same for a selection: each destination is looked up once and the
    /// short links in one go, not both for every upload.
    func bulkItems(_ records: [UploadRecord]) -> [BulkItem] {
        guard records.count > 1 else { return records.map(bulkItem) }
        let linked = shortLinks.active(among: records.map(\.id))
        var destinations: [UUID: BulkDestination?] = [:]
        return records.map { record in
            let id = record.destinationID
            if destinations.index(forKey: id) == nil { destinations.updateValue(bulkDestination(id), forKey: id) }
            return bulkItem(record, destination: destinations[id] ?? nil, hasActiveShortLink: linked[record.id] != nil)
        }
    }

    /// One upload as `.copyTo` needs it: its short link plays no part in a
    /// copy, so none is looked for.
    func copyItem(_ record: UploadRecord) -> BulkItem {
        bulkItem(record, destination: bulkDestination(record.destinationID), hasActiveShortLink: false)
    }

    private func bulkItem(_ record: UploadRecord, destination: BulkDestination?, hasActiveShortLink: Bool) -> BulkItem {
        BulkItem(
            id: record.id,
            filename: record.localFilename,
            objectKey: record.objectKey,
            byteSize: Int64(record.byteSize),
            destinationID: record.destinationID,
            destination: destination,
            isEncrypted: record.isEncrypted,
            isTrashed: record.trashedAt != nil,
            isRemoteDeleted: record.remoteDeletedAt != nil,
            hasSharePage: record.sharePageKey != nil,
            hasActiveShortLink: hasActiveShortLink,
            hasDeletionURL: record.deletionURL != nil,
            hasRemoteIDs: record.remote != nil,
            hasPublicURL: record.publicURL != nil,
            expiresAt: record.expiresAt,
            expiryByApp: record.expiryByApp == true
        )
    }

    func split(_ records: [UploadRecord], for action: BulkAction) -> BulkSplit<BulkItem> {
        BulkEligibility.split(bulkItems(records), for: action)
    }

    // MARK: - Running

    /// Runs `operation` on each id, 4 at a time per destination, never
    /// stopping on the first failure. Cancel leaves the done ones done and
    /// lists the rest as "Not started".
    func runBulk(
        _ ids: [UUID],
        title: String,
        progress: BulkProgress,
        operation: @escaping @MainActor (UUID) async throws -> Void
    ) async -> BulkReport {
        let box = ReportBox(BulkReport(title: title))
        var queues: [UUID: IDQueue] = [:]
        var order: [UUID] = []
        for id in ids {
            let destinationID = repository.record(id: id)?.destinationID ?? UUID()
            if queues[destinationID] == nil {
                queues[destinationID] = IDQueue()
                order.append(destinationID)
            }
            queues[destinationID]?.ids.append(id)
        }
        let repository = repository
        var workers: [Task<Void, Never>] = []
        for destinationID in order {
            guard let queue = queues[destinationID] else { continue }
            for _ in 0..<min(4, queue.ids.count) {
                workers.append(Task { @MainActor in
                    while let id = queue.next() {
                        let name = repository.record(id: id)?.localFilename ?? id.uuidString
                        if progress.isCancelled {
                            box.report.notStarted.append(.init(id: id, filename: name, reason: String(localized: "Not started")))
                            continue
                        }
                        progress.currentName = name
                        do {
                            try await operation(id)
                            box.report.done.append(id)
                        } catch {
                            box.report.failed.append(.init(id: id, filename: name, reason: BulkReport.shortReason(error)))
                        }
                        progress.done += 1
                    }
                })
            }
        }
        for worker in workers { await worker.value }
        return box.report
    }

    private func context(for destinationID: UUID) throws -> (DestinationConfig, any StorageBackend) {
        guard let destination = destinationStore.destination(id: destinationID) else {
            throw StorageError.unknown(String(localized: "This upload's destination was removed."))
        }
        return (destination, StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id)))
    }

    // MARK: - Copy Temporary Links

    /// One signed GET per file, in list order, one per line.
    func temporaryLinks(_ ids: [UUID], duration: TemporaryLinkDuration) async -> (text: String, report: BulkReport) {
        var lines: [String] = []
        var report = BulkReport(title: String(localized: "Copy Temporary Links"))
        for id in ids {
            guard let record = repository.record(id: id) else { continue }
            do {
                let url = try await temporaryURL(for: record, validFor: duration)
                lines.append(url.absoluteString)
                report.done.append(id)
            } catch {
                report.failed.append(.init(id: id, filename: record.localFilename, reason: BulkReport.shortReason(error)))
            }
        }
        return (lines.joined(separator: "\n"), report)
    }

    // MARK: - Move to Folder

    /// Moves a file to `target` (or the first free `<base>-<n>.<ext>` when
    /// `findFree`), its thumbnails along, and updates its records with
    /// `objectMoved`. Returns the key it ended up at.
    @discardableResult
    func moveObject(_ record: UploadRecord, to target: String, findFree: Bool = true) async throws -> String {
        let (destination, provider) = try context(for: record.destinationID)
        return try await moveKey(record.objectKey, to: target, destination: destination, provider: provider, findFree: findFree)
    }

    /// The same for any object of a destination (the bucket browser):
    /// history records at that key follow it.
    @discardableResult
    func moveKey(_ oldKey: String, to target: String, destination: DestinationConfig, provider: any StorageBackend, findFree: Bool = true) async throws -> String {
        guard target != oldKey else { return oldKey }
        if let problem = ObjectKeyGenerator.problem(withUserKey: target) { throw problem }
        let newKey: String
        if findFree {
            guard let free = try await BulkKeys.freeKey(target, isTaken: { try await provider.objectExists(key: $0) }) else {
                throw StorageError.unknown(String(localized: "No free name was found for this file in that folder."))
            }
            newKey = free
        } else {
            guard try await !provider.objectExists(key: target) else {
                throw StorageError.unknown(String(localized: "Another file is at the old place now."))
            }
            newKey = target
        }
        let prefixes = thumbnailPrefixes(for: destination)
        if destination.capabilities.rename {
            try await provider.move(from: oldKey, to: newKey)
        } else {
            try await provider.copy(from: oldKey, to: newKey)
        }
        await BucketThumbnails.copy(from: oldKey, to: newKey, prefixes: prefixes, provider: provider)
        try? await BucketThumbnails.delete(for: oldKey, prefixes: prefixes, provider: provider)
        if !destination.capabilities.rename {
            try await provider.delete(objectKey: oldKey)
        }
        // Its captions too (docs/local-transcripts.md).
        await moveTranscripts(from: oldKey, to: newKey, destination: destination, provider: provider)
        RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: oldKey)
        repository.objectMoved(from: oldKey, to: newKey, destination: destination, rulesActive: ExpiryRuleStore.shared.isActive(destination.id))
        return newKey
    }

    /// Move to Folder... for history records: the same folder on each
    /// destination.
    func move(_ ids: [UUID], toFolder folder: String, progress: BulkProgress) async -> (BulkReport, [MoveUndo]) {
        let undo = Collector<MoveUndo>()
        let report = await runBulk(ids, title: String(localized: "Move to Folder"), progress: progress) { [self] id in
            guard let record = repository.record(id: id) else { return }
            let old = (record.objectKey, record.expiresAt, record.expiryByApp)
            let target = BulkKeys.movedKey(record.objectKey, toFolder: folder)
            let newKey = try await moveObject(record, to: target)
            if newKey != old.0 {
                undo.items.append(MoveUndo(recordID: id, destinationID: record.destinationID, oldKey: old.0, newKey: newKey, oldExpiresAt: old.1, oldExpiryByApp: old.2))
            }
        }
        return (report, undo.items)
    }

    /// Undo of a move: each one back to its old key if that key is still
    /// free.
    func undoMoves(_ moves: [MoveUndo], progress: BulkProgress) async -> BulkReport {
        let byID = Dictionary(moves.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        return await runBulk(moves.map(\.recordID), title: String(localized: "Undo Move"), progress: progress) { [self] id in
            guard let move = byID[id], let record = repository.record(id: id), record.objectKey == move.newKey else { return }
            try await moveObject(record, to: move.oldKey, findFree: false)
            record.expiresAt = move.oldExpiresAt
            record.expiryByApp = move.oldExpiryByApp
            repository.save()
        }
    }

    /// Move to Folder... in the bucket browser: objects that are a history
    /// record's key are checked like history's (no share page, not
    /// encrypted, no active short link) and updated through `objectMoved`.
    func moveObjects(_ keys: [String], in destination: DestinationConfig, toFolder folder: String, progress: BulkProgress) async -> BulkReport {
        let box = ReportBox(BulkReport(title: String(localized: "Move to Folder")))
        guard let credentials = try? KeychainService.load(for: destination.id) else {
            box.report.failed = keys.map { .init(id: UUID(), filename: $0, reason: String(localized: "This destination\u{2019}s keys are missing.")) }
            return box.report
        }
        let provider = StorageBackends.make(config: destination, credentials: credentials)
        let queue = KeyQueue(keys)
        var workers: [Task<Void, Never>] = []
        for _ in 0..<min(4, keys.count) {
            workers.append(Task { @MainActor [self] in
                while let key = queue.next() {
                    let id = UUID()
                    if progress.isCancelled {
                        box.report.notStarted.append(.init(id: id, filename: key, reason: String(localized: "Not started")))
                        continue
                    }
                    progress.currentName = key
                    do {
                        for record in repository.records(key: key, destinationID: destination.id) {
                            if let reason = BulkEligibility.moveReason(bulkItem(record), destination: BulkDestination(config: destination, expiryDurations: [])) {
                                throw StorageError.unknown(reason.help)
                            }
                        }
                        try await moveKey(key, to: BulkKeys.movedKey(key, toFolder: folder), destination: destination, provider: provider)
                        box.report.done.append(id)
                    } catch {
                        box.report.failed.append(.init(id: id, filename: key, reason: BulkReport.shortReason(error)))
                    }
                    progress.done += 1
                }
            })
        }
        for worker in workers { await worker.value }
        return box.report
    }

    /// Copy Temporary Links in the bucket browser: in list order, without
    /// limited keys, whose signed link would go around the download limit
    /// (docs/aktar-edge.md, E2). `count` is how many were copied.
    func temporaryLinks(keys: [String], in destination: DestinationConfig, duration: TemporaryLinkDuration) async throws -> (text: String, count: Int) {
        let keys = keys.filter { !EdgeLimits.isLimited($0) }
        guard !keys.isEmpty else { throw EdgeLimits.noTemporaryLink }
        guard let s3 = StorageBackends.s3(config: destination, credentials: try KeychainService.load(for: destination.id), for: \.temporaryLinks) else {
            throw StorageError.unsupported
        }
        var lines: [String] = []
        for key in keys { lines.append(try await s3.temporaryURL(for: key, expiresIn: duration.rawValue).absoluteString) }
        return (lines.joined(separator: "\n"), lines.count)
    }

    // MARK: - Delete After

    /// Delete After (3.6): rule mode moves into (or out of) `tmp/{N}d/`;
    /// app mode keeps the key and has Aktar delete the file when it's due.
    func setDeleteAfter(_ ids: [UUID], days: Int, progress: BulkProgress, now: Date = .now) async -> (BulkReport, [MoveUndo], [ExpiryUndo]) {
        let moves = Collector<MoveUndo>()
        let expiries = Collector<ExpiryUndo>()
        let report = await runBulk(ids, title: String(localized: "Delete After"), progress: progress) { [self] id in
            guard let record = repository.record(id: id) else { return }
            switch DeleteAfterPlanner.mode(for: bulkItem(record), days: days) {
            case .rule(let newKey):
                let old = (record.objectKey, record.expiresAt, record.expiryByApp)
                let landed = try await moveObject(record, to: newKey)
                record.expiryByApp = nil
                if days == 0 { record.expiresAt = nil }
                repository.save()
                moves.items.append(MoveUndo(recordID: id, destinationID: record.destinationID, oldKey: old.0, newKey: landed, oldExpiresAt: old.1, oldExpiryByApp: old.2))
            case .app:
                expiries.items.append(ExpiryUndo(recordID: id, expiresAt: record.expiresAt, expiryByApp: record.expiryByApp))
                record.expiresAt = now.addingTimeInterval(TimeInterval(days) * 86_400)
                record.expiryByApp = true
                repository.save()
            case .clear:
                expiries.items.append(ExpiryUndo(recordID: id, expiresAt: record.expiresAt, expiryByApp: record.expiryByApp))
                record.expiresAt = nil
                record.expiryByApp = nil
                repository.save()
            case .notPossible(let reason):
                throw StorageError.unknown(reason.help)
            }
        }
        return (report, moves.items, expiries.items)
    }

    func undoExpiries(_ changes: [ExpiryUndo]) {
        for change in changes {
            guard let record = repository.record(id: change.recordID) else { continue }
            record.expiresAt = change.expiresAt
            record.expiryByApp = change.expiryByApp
        }
        repository.save()
    }

    // MARK: - Delete Remote Files

    func deleteRemote(_ ids: [UUID], deleteCopies: Bool = false, progress: BulkProgress) async -> BulkReport {
        await galleries.together {
            await runBulk(ids, title: String(localized: "Delete Remote Files"), progress: progress) { [self] id in
                guard let record = repository.record(id: id) else { return }
                try await deleteRemote(record, deleteCopies: deleteCopies)
            }
        }
    }

    // MARK: - Download as ZIP

    /// Limits: 20 GB in total; free space for the total plus 500 MB.
    static let zipLimit: Int64 = 20 * 1_000_000_000
    static let zipSpareSpace: Int64 = 500 * 1_000_000

    func zipSources(_ records: [UploadRecord]) -> [ZipSource] {
        records.map { record in
            let keyed = destinationStore.destination(for: record)?.capabilities.keys ?? false
            return ZipSource(id: record.id, name: record.localFilename, size: Int64(record.byteSize), destinationID: record.destinationID,
                             key: keyed ? record.objectKey : nil, url: keyed ? nil : record.publicURL)
        }
    }

    /// Why a ZIP of `total` bytes can't be written to `folder`, or nil.
    static func zipProblem(total: Int64, folder: URL) -> String? {
        if total > zipLimit {
            let size = ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
            let limit = ByteCountFormatter.string(fromByteCount: zipLimit, countStyle: .file)
            return String(localized: "That\u{2019}s \(size), more than the \(limit) a ZIP can be here. Select fewer files.")
        }
        if let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           free < total + zipSpareSpace {
            return String(localized: "There isn\u{2019}t enough free space for this ZIP.")
        }
        return nil
    }

    /// Writes `sources` into one ZIP at `url`: to `<name>.zip.part`, renamed
    /// when done. Files are fetched one after another, each straight into
    /// the archive; one that fails is left out and the rest continue. The
    /// ZIP is kept when at least one file made it. Cancel deletes the part
    /// file.
    func writeZip(_ sources: [ZipSource], to url: URL, progress: BulkProgress) async -> BulkReport {
        var report = BulkReport(title: String(localized: "Download as ZIP"))
        let part = url.appendingPathExtension("part")
        progress.bytesTotal = sources.reduce(0) { $0 + $1.size }
        let writer: ZipStreamWriter
        do {
            writer = try ZipStreamWriter(url: part)
        } catch {
            report.failed = sources.map { .init(id: $0.id, filename: $0.name, reason: BulkReport.shortReason(error)) }
            return report
        }
        var names = ZipEntryNames()
        // One for the whole archive: a session per file opened a new
        // connection for each.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var providers: [UUID: (DestinationConfig, any StorageBackend)] = [:]
        for source in sources {
            if progress.isCancelled {
                report.notStarted.append(.init(id: source.id, filename: source.name, reason: String(localized: "Not started")))
                continue
            }
            progress.currentName = source.name
            let bytesBefore = progress.bytesDone
            do {
                try writer.beginEntry(name: names.unique(source.name), sizeHint: UInt64(max(0, source.size)))
                if let key = source.key {
                    if providers[source.destinationID] == nil { providers[source.destinationID] = try context(for: source.destinationID) }
                    guard let (destination, provider) = providers[source.destinationID] else { throw StorageError.unsupported }
                    if let s3 = provider.s3(for: \.temporaryLinks) {
                        let signed = try await s3.temporaryURL(for: key, expiresIn: TemporaryLinkDuration.hour.rawValue)
                        try await ZipDownload.stream(signed, with: session, into: writer, progress: progress)
                    } else {
                        try await ZipDownload.viaFile(key: key, provider: provider, destination: destination, into: writer, progress: progress)
                    }
                } else if let link = source.url {
                    try await ZipDownload.stream(link, with: session, into: writer, progress: progress)
                } else {
                    throw StorageError.unknown(BulkReason.noLink.help)
                }
                try writer.finishEntry()
                report.done.append(source.id)
            } catch {
                try? writer.discardEntry()
                progress.bytesDone = bytesBefore + max(0, source.size)
                if progress.isCancelled {
                    report.notStarted.append(.init(id: source.id, filename: source.name, reason: String(localized: "Not started")))
                } else {
                    report.failed.append(.init(id: source.id, filename: source.name, reason: BulkReport.shortReason(error)))
                }
            }
            progress.done += 1
        }
        if progress.isCancelled || report.done.isEmpty {
            try? writer.close()
            try? FileManager.default.removeItem(at: part)
            return report
        }
        do {
            try writer.close()
            try? FileManager.default.removeItem(at: url)
            try FileManager.default.moveItem(at: part, to: url)
        } catch {
            try? FileManager.default.removeItem(at: part)
            report.failed.append(.init(id: UUID(), filename: url.lastPathComponent, reason: BulkReport.shortReason(error)))
        }
        return report
    }

    // MARK: - Share as Gallery

    struct GalleryResult {
        let gallery: LibraryGallery
        let link: URL
        let copiedText: String
    }

    /// Writes one gallery page to `host` from existing uploads, in list
    /// order, and keeps it as a `LibraryGallery`. Records aren't changed.
    func shareAsGallery(_ ids: [UUID], host: DestinationConfig, deleteAfterDays: Int?) async throws -> GalleryResult {
        // Never a limited upload (docs/aktar-edge.md, E2).
        let records = ids.compactMap { repository.record(id: $0) }.filter { !$0.isEdgeLimited && $0.trashedAt == nil }.prefix(BulkAction.maxGalleryItems)
        let members = records.map { record in
            LibraryGalleryBuilder.Member(
                id: record.id, name: record.localFilename, size: Int64(record.byteSize), mimeType: record.mimeType,
                destination: bulkDestination(record.destinationID), objectKey: record.objectKey,
                publicURL: record.publicURL?.absoluteString ?? record.publicURLString,
                thumbnailURL: record.thumbnailURL, expiresAt: record.expiresAt,
                transcriptKey: record.transcriptKey, transcriptLang: record.transcriptLang
            )
        }
        return try await shareAsGallery(members: members, host: host, deleteAfterDays: deleteAfterDays)
    }

    /// Share as Gallery... in the bucket browser: objects of `destination`,
    /// which is the host. An object with a history record is that upload.
    func shareAsGallery(objects: [BucketObject], in destination: DestinationConfig, deleteAfterDays: Int?) async throws -> GalleryResult {
        let members = objects.filter { !EdgeLimits.isLimited($0.key) }.prefix(BulkAction.maxGalleryItems).map { object in
            let record = repository.records(key: object.key, destinationID: destination.id).max { $0.writtenAt < $1.writtenAt }
            let ext = (object.name as NSString).pathExtension
            return LibraryGalleryBuilder.Member(
                id: record?.id ?? UUID(), name: record?.localFilename ?? object.name, size: object.size,
                mimeType: record?.mimeType ?? UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream",
                destination: bulkDestination(destination.id), objectKey: object.key,
                publicURL: PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: object.key)?.absoluteString ?? "",
                thumbnailURL: nil, expiresAt: record?.expiresAt,
                transcriptKey: record?.transcriptKey, transcriptLang: record?.transcriptLang
            )
        }
        return try await shareAsGallery(members: Array(members), host: destination, deleteAfterDays: deleteAfterDays)
    }

    private func shareAsGallery(members: [LibraryGalleryBuilder.Member], host: DestinationConfig, deleteAfterDays: Int?) async throws -> GalleryResult {
        guard !members.isEmpty else { throw StorageError.unknown(String(localized: "Nothing to put in a gallery.")) }
        let days = deleteAfterDays.flatMap { $0 > 0 && ExpiryRuleStore.shared.durations(host.id).contains($0) ? $0 : nil }
        let pageKey = LibraryGalleryBuilder.pageKey(deleteAfterDays: days)
        let pageExpiry = days.map { Date.now.addingTimeInterval(TimeInterval($0) * 86_400) }
        // Its links can take a while: a file deleted meanwhile comes off it.
        let (gallery, pageLink, signedUntil) = try await galleries.make(GalleryID(destinationID: host.id, pageKey: pageKey), of: members.map(\.id)) {
            try await writeSharedGallery(members, key: pageKey, expires: pageExpiry, host: host)
        }
        // The shortener shortens it when the host shortens links.
        var copied = pageLink
        if case .created(let pending) = await shortLinks.shorten(pageLink, destination: host, temporaryExpiresAt: signedUntil,
                                                                 uploadExpiresAt: pageExpiry, isFolderFile: false),
           let short = URL(string: pending.created.shortUrl) {
            shortLinks.store(pending, uploadID: gallery.id)
            copied = short
        }
        let text = OutputFormatter.formatGallery(link: copied, title: LibraryGalleryBuilder.title(members), mode: outputMode(for: host))
        return GalleryResult(gallery: gallery, link: copied, copiedText: text)
    }

    /// The page of a new gallery, kept in the library, with its link and
    /// until when that's signed.
    private func writeSharedGallery(
        _ members: [LibraryGalleryBuilder.Member], key pageKey: String, expires pageExpiry: Date?, host: DestinationConfig
    ) async throws -> (LibraryGallery, link: URL, signedUntil: Date?) {
        let hostProvider = StorageBackends.make(config: host, credentials: try KeychainService.load(for: host.id))
        var providers: [UUID: (DestinationConfig, any StorageBackend)] = [host.id: (host, hostProvider)]
        func provider(_ id: UUID) throws -> (DestinationConfig, any StorageBackend) {
            if let cached = providers[id] { return cached }
            let made = try context(for: id)
            providers[id] = made
            return made
        }
        let (files, fileExpiries) = try await LibraryGalleryBuilder.files(
            members,
            keyLink: { [self] member in
                let (destination, backend) = try provider(member.destination?.id ?? UUID())
                return try await link(toKey: member.objectKey, destination: destination, provider: backend)
            },
            bucketThumbnail: { [self] member in
                guard let (destination, backend) = try? provider(member.destination?.id ?? UUID()),
                      destination.thumbnailMode == .bucket, let prefix = destination.bucketThumbnailPrefix,
                      let key = ThumbnailKeys.key(for: member.objectKey, prefix: prefix),
                      (try? await backend.objectExists(key: key)) == true else { return nil }
                return await thumbnailLink(key: key, destination: destination, provider: backend)
            },
            captionLink: { [self] member in
                guard let key = member.transcriptKey, let (destination, backend) = try? provider(member.destination?.id ?? UUID()) else { return nil }
                return try? await link(toKey: key, destination: destination, provider: backend).0
            }
        )
        let (bucketPageLink, pageSignedUntil) = try await link(toKey: pageKey, destination: host, provider: hostProvider)
        let expires = Self.pageExpiry(fileExpiries + [pageSignedUntil, pageExpiry])
        let page = SharePage(kind: .gallery, lang: Self.pageLanguage, created: .now, expires: expires, files: files)
        try await writePage(page, key: pageKey, provider: hostProvider, destination: host)
        // Comments and reactions when the host's Edge turns them on (E4).
        let feedbackOn = turnOnEdgeFeedback(kind: page.kind, pageKey: pageKey, destination: host)
        let pageLink = edgeFeedbackLink(bucketPageLink, pageKey: pageKey, destination: host, commentsOn: feedbackOn)
        let gallery = LibraryGallery(destinationID: host.id, pageKey: pageKey, memberIDs: members.map(\.id), title: LibraryGalleryBuilder.title(members),
                                     expiresAt: expires, pageURL: pageLink.absoluteString)
        repository.library.insertGallery(gallery)
        return (gallery, pageLink, pageLink == bucketPageLink ? pageSignedUntil : nil)
    }

    /// The gallery's link: its short link, its stored link, or one made
    /// again (presigned on a temporary-link destination).
    func galleryLink(_ gallery: LibraryGallery) async -> URL? {
        if let short = shortLinks.active(for: gallery.id)?.url { return short }
        if let destination = destinationStore.destinations.first(where: { $0.id == gallery.destinationID }),
           let credentials = try? KeychainService.load(for: destination.id) {
            let provider = StorageBackends.make(config: destination, credentials: credentials)
            if let (url, _) = try? await link(toKey: gallery.pageKey, destination: destination, provider: provider) { return url }
        }
        return gallery.pageURL.flatMap(URL.init(string:))
    }

    /// Close Link / Reopen Link for a gallery (share-pages.md, "Closing a
    /// page's link"): the page moves aside to `<pageKey>.closed`.
    func setGalleryClosed(_ gallery: LibraryGallery, closed: Bool) async throws {
        let (destination, provider) = try context(for: gallery.destinationID)
        let closedKey = SharePages.closedKey(of: gallery.pageKey)
        try await galleries.exclusively(gallery.galleryID) {
            // Closed twice, the closed page would be the one kept aside.
            guard (gallery.closed == true) != closed else { return }
            if closed {
                try await provider.copy(from: gallery.pageKey, to: closedKey)
                try await writePage(SharePage(kind: .closed, lang: Self.pageLanguage, created: .now, expires: nil), key: gallery.pageKey, provider: provider, destination: destination)
            } else {
                guard try await provider.objectExists(key: closedKey) else { throw PageLinkError.originalGone }
                try await provider.copy(from: closedKey, to: gallery.pageKey)
                try? await provider.delete(objectKey: closedKey)
            }
            repository.library.setGalleryClosed(gallery, closed: closed)
        }
    }

    /// Delete Page: the link stops working; the files stay.
    func deleteGalleryPage(_ gallery: LibraryGallery) async throws {
        try await galleries.exclusively(gallery.galleryID) {
            if let (_, provider) = try? context(for: gallery.destinationID) {
                try await provider.delete(objectKey: gallery.pageKey)
                if gallery.closed == true { try? await provider.delete(objectKey: SharePages.closedKey(of: gallery.pageKey)) }
            }
            repository.library.deleteGallery(gallery)
        }
        if let short = shortLinks.active(for: gallery.id) { try? await shortLinks.delete(short) }
        shortLinks.forget(uploadID: gallery.id)
    }

    // MARK: - Count the bucket

    /// Lists every object (paged, at most 1,000,000) and keeps the count
    /// with its date.
    func countBucket(_ destination: DestinationConfig, progress: BulkProgress) async throws -> BucketCount {
        let provider = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
        let prefixes = thumbnailPrefixes(for: destination)
        var count = BucketCount(objects: 0, bytes: 0, aktarBytes: 0, countedAt: .now)
        var token: String?
        repeat {
            if progress.isCancelled { throw CancellationError() }
            let page = try await provider.listRecursively(prefix: "", continuationToken: token)
            for object in page.objects {
                count.objects += 1
                count.bytes += object.size
                if BucketCount.isAktarOwn(object.key, thumbnailPrefixes: prefixes) { count.aktarBytes += object.size }
            }
            progress.done = count.objects
            progress.bytesDone = count.bytes
            token = page.nextContinuationToken
            if count.objects >= BucketCount.maxObjects {
                count.truncated = true
                break
            }
        } while token != nil
        count.countedAt = .now
        BucketCount.set(count, for: destination.id)
        return count
    }
}

@MainActor
private final class Collector<T> {
    var items: [T] = []
}

@MainActor
private final class ReportBox {
    var report: BulkReport
    init(_ report: BulkReport) { self.report = report }
}

@MainActor
private final class KeyQueue {
    private let keys: [String]
    private var position = 0
    init(_ keys: [String]) { self.keys = keys }

    func next() -> String? {
        guard position < keys.count else { return nil }
        defer { position += 1 }
        return keys[position]
    }
}

@MainActor
private final class IDQueue {
    var ids: [UUID] = []
    private var position = 0

    func next() -> UUID? {
        guard position < ids.count else { return nil }
        defer { position += 1 }
        return ids[position]
    }
}

/// Fetching a file straight into the archive being written.
enum ZipDownload {
    /// Streams `url` into the open entry, chunk by chunk.
    @MainActor
    static func stream(_ url: URL, with session: URLSession, into writer: ZipStreamWriter, progress: BulkProgress) async throws {
        let delegate = StreamDelegate(writer: writer)
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        let task = session.dataTask(with: request)
        task.delegate = delegate
        delegate.onBytes = { count in
            Task { @MainActor in progress.bytesDone += count }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.continuation = continuation
                task.resume()
                Task { @MainActor in
                    while delegate.isRunning {
                        if progress.isCancelled { task.cancel(); break }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Kinds without signed links: through the backend into a temporary
    /// file, then appended. The copy is deleted right after.
    @MainActor
    static func viaFile(key: String, provider: any StorageBackend, destination: DestinationConfig, into writer: ZipStreamWriter, progress: BulkProgress) async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("aktar-zip-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard try await provider.download(key: key, to: temp, maxBytes: UploadManager.zipLimit) else {
            throw StorageError.unknown(String(localized: "The file isn\u{2019}t there any more."))
        }
        let handle = try FileHandle(forReadingFrom: temp)
        defer { try? handle.close() }
        while case let count = try await copyChunk(from: handle, into: writer), count > 0 {
            progress.bytesDone += Int64(count)
            if progress.isCancelled { throw CancellationError() }
        }
    }

    /// Off the main thread, unlike its caller. 0 at the end of the file.
    private nonisolated static func copyChunk(from handle: FileHandle, into writer: ZipStreamWriter) async throws -> Int {
        guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return 0 }
        try writer.write(chunk: chunk)
        return chunk.count
    }

    private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let writer: ZipStreamWriter
        var continuation: CheckedContinuation<Void, Error>?
        var onBytes: ((Int64) -> Void)?
        private var failure: Error?
        private let lock = NSLock()
        private var running = true

        var isRunning: Bool {
            lock.lock(); defer { lock.unlock() }
            return running
        }

        init(writer: ZipStreamWriter) {
            self.writer = writer
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failure = StorageError.unknown(http.statusCode == 404
                    ? String(localized: "The file isn\u{2019}t there any more.")
                    : String(localized: "The download failed (HTTP \(http.statusCode))."))
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            do {
                try writer.write(chunk: data)
                onBytes?(Int64(data.count))
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            running = false
            lock.unlock()
            if let failure {
                continuation?.resume(throwing: failure)
            } else if let error {
                continuation?.resume(throwing: error)
            } else {
                continuation?.resume()
            }
            continuation = nil
        }
    }
}

extension ZipStreamWriter: @unchecked Sendable {}
