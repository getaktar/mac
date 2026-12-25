import Foundation

/// Records whose copies are being made right now, so a copy is never sent
/// twice at once (a resume at start and a Retry Copies, say).
@MainActor private var mirrorRunsInFlight = Set<UUID>()
/// The folder prefix each mirror uses for a folder kept with its
/// structure, by upload group, so all of its files land in one folder.
@MainActor private var mirrorFolderPrefixes: [UUID: [UUID: String]] = [:]

/// Copies to other destinations and the fallback (docs/mirror-destinations.md).
extension UploadManager {
    // MARK: - Fallback

    /// The destination to try next after `job` failed with `error`, if the
    /// rules allow one.
    func fallbackDestination(for job: UploadJob, error: Error, destination: DestinationConfig) -> DestinationConfig? {
        // Another destination couldn't keep a download limit (docs/aktar-edge.md, E2).
        if job.input.edgeLimit != nil { return nil }
        let failure = MirrorRules.Failure(
            cancelled: error is CancellationError,
            refusedByRule: Self.isRefusedByRule(error),
            isReplace: job.input.replacing != nil,
            isFileRequest: job.input.isCollected,
            isFallbackTry: job.fallbackTry != nil,
            offline: !network.isOnline
        )
        guard MirrorRules.usesFallback(failure) else { return nil }
        return MirrorRules.fallback(of: destination, among: destinationStore.destinations)
    }

    /// Refusals that another destination would make the same way: the
    /// destination's Before Upload script, a key that may not be used, a
    /// photo that couldn't be cleaned, a watched file that changed.
    static func isRefusedByRule(_ error: Error) -> Bool {
        error is BeforeUploadHook.Rejected || error is UserKeyProblem || error is ImageMetadataError || error is WatchedFileChangedError
    }

    /// Sends the job to `fallback` with the fallback's own settings. A link
    /// copied early for the primary is dropped (its short link too); the
    /// fallback's link replaces it on the clipboard only if it's still there.
    func startFallback(_ job: UploadJob, to fallback: DestinationConfig, primaryError: String) {
        let primary = job.destination
        let early = job.earlyLink
        if let early {
            job.earlyLink = nil
            deleteEarlyShortLink(early, destination: primary)
            if job.isInOutbox {
                outbox.unpin(job.id, keepingFile: job.downloaded?.fileURL ?? job.input.fileURL)
                job.isInOutbox = false
            }
        }
        if let session = job.multipartSession {
            Self.abort(session, destination: primary)
            job.multipartSession = nil
        }
        job.fallbackTry = UploadJob.FallbackTry(primary: primary, primaryError: primaryError, earlyCopiedText: early?.copiedText)
        // "Delete after" holds only where the fallback has the rule for it.
        if let days = job.expiryDays, !ExpiryRuleStore.shared.durations(fallback.id).contains(days) {
            job.expiryDays = nil
        }
        job.destination = fallback
        job.firstAttemptAt = nil
        job.offlineRetries = 0
        job.state = .waiting
        enqueueForStart(job)
    }

    /// The fallback failed too: the job goes back to its primary, so Retry
    /// starts over there, and fails with both reasons.
    func fallbackFailedMessage(_ job: UploadJob, fallbackError: String) -> String {
        guard let tried = job.fallbackTry else { return fallbackError }
        let fallbackName = job.destination.name
        job.fallbackTry = nil
        job.destination = tried.primary
        return tried.primaryError + "\n" + String(localized: "The fallback \(fallbackName) failed too: \(fallbackError)")
    }

    // MARK: - Mirrors

    /// Where the bytes of an upload wait until its copies are made: a clone
    /// of what was uploaded, so the copies match it exactly.
    static var mirrorStagingRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar", isDirectory: true)
            .appendingPathComponent("Mirrors", isDirectory: true)
    }

    private static func stagedFile(for recordID: UUID) -> URL {
        mirrorStagingRoot.appendingPathComponent(recordID.uuidString, isDirectory: true).appendingPathComponent("file")
    }

    private static func removeStaged(_ recordID: UUID) {
        try? FileManager.default.removeItem(at: stagedFile(for: recordID).deletingLastPathComponent())
    }

    private var mirrorCopier: MirrorCopier {
        MirrorCopier { config in
            StorageBackends.make(config: config, credentials: try KeychainService.load(for: config.id))
        }
    }

    /// After an upload succeeded at `took`: its bytes (`file`, what was
    /// sent) are kept aside and copied to the mirrors in the background. A
    /// replace sends the new bytes to the copies it already has, at their
    /// keys.
    func startMirrors(job: UploadJob, recordID: UUID, took: DestinationConfig, file: URL) {
        guard let record = repository.record(id: recordID) else { return }
        var copies: [MirrorCopy]
        if job.input.replacing != nil {
            copies = record.mirrorCopies.filter { $0.objectKey != nil }.map { copy in
                var copy = copy
                copy.status = .pending
                copy.error = nil
                return copy
            }
        } else {
            let primary = job.fallbackTry?.primary ?? took
            let mirrors = MirrorRules.mirrors(of: primary, took: took, among: destinationStore.destinations)
            copies = MirrorCopier.pending(for: mirrors)
            if let group = job.input.group, !group.isDrop, job.input.folderPath != nil {
                var prefixes = mirrorFolderPrefixes[group.id] ?? [:]
                for mirror in mirrors where prefixes[mirror.id] == nil {
                    prefixes[mirror.id] = FolderUpload.keyPrefix(template: mirror.objectPathTemplate, folderName: group.name)
                }
                mirrorFolderPrefixes[group.id] = prefixes
            }
        }
        guard !copies.isEmpty else { return }
        let staged = Self.stagedFile(for: recordID)
        do {
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            try FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: staged)
        } catch {
            // Without the bytes here, the copies come from the upload itself.
        }
        record.mirrorCopies = copies
        try? repository.modelContext.save()
        let folder = job.input.group.flatMap { group in job.input.folderPath.map { (group.id, $0) } }
        Task { await self.runMirrors(recordID: recordID, folder: folder) }
    }

    /// Makes a record's pending copies, one at a time, saving each result.
    func runMirrors(recordID: UUID, folder: (groupID: UUID, path: String)? = nil) async {
        guard !mirrorRunsInFlight.contains(recordID), let record = repository.record(id: recordID) else { return }
        mirrorRunsInFlight.insert(recordID)
        defer { mirrorRunsInFlight.remove(recordID) }
        let copies = record.mirrorCopies
        guard copies.contains(where: { $0.status == .pending }) else {
            Self.removeStaged(recordID)
            return
        }
        let staged = Self.stagedFile(for: recordID)
        let origin = destinationStore.destination(for: record)
        let credentials = origin.flatMap { try? KeychainService.load(for: $0.id) }
        let objectKey = record.objectKey
        let canDownload = origin?.capabilities.keys == true && record.trashedAt == nil && record.remoteDeletedAt == nil
        let prefixes = folder.flatMap { mirrorFolderPrefixes[$0.groupID] } ?? [:]
        let filename = record.localFilename
        let encryptedKey = record.isEncrypted ? record.objectKey : nil
        let contentType = record.isEncrypted ? "application/octet-stream" : record.mimeType
        let result = await mirrorCopier.run(
            copies,
            destinations: destinationStore.destinations,
            source: {
                if FileManager.default.fileExists(atPath: staged.path) { return staged }
                // Gone (the app was quit before it was kept, or it was
                // cleaned): downloaded from the upload itself.
                guard canDownload, let origin, let credentials else { return nil }
                let provider = StorageBackends.make(config: origin, credentials: credentials)
                try? FileManager.default.createDirectory(at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
                let found = (try? await provider.download(key: objectKey, to: staged, maxBytes: .max)) ?? false
                return found ? staged : nil
            },
            filename: filename,
            contentType: contentType,
            folderPrefix: { prefixes[$0.id] },
            folderPath: folder?.path,
            encryptedKey: encryptedKey,
            update: { [weak self] copies in
                await self?.saveMirrorCopies(copies, recordID: recordID)
            }
        )
        if !result.contains(where: { $0.status == .pending }) { Self.removeStaged(recordID) }
        let failed = result.filter { $0.status == .failed }
        if !failed.isEmpty {
            NotificationService.notifyMirrorProblem(filename: filename, message: Self.copiesFailedText(failed.count))
        }
    }

    private func saveMirrorCopies(_ copies: [MirrorCopy], recordID: UUID) {
        guard let record = repository.record(id: recordID) else { return }
        record.mirrorCopies = copies
        try? repository.modelContext.save()
    }

    static func copiesFailedText(_ count: Int) -> String {
        count == 1 ? String(localized: "1 copy failed") : String(localized: "\(count) copies failed")
    }

    /// Retry Copies: the failed ones are tried again.
    func retryCopies(_ record: UploadRecord) {
        record.mirrorCopies = MirrorCopier.retrying(record.mirrorCopies)
        try? repository.modelContext.save()
        let id = record.id
        Task { await self.runMirrors(recordID: id) }
    }

    /// Copies left pending when the app quit are made now; staged bytes no
    /// record needs any more are removed.
    func resumeMirrors() {
        let records = repository.recordsWithMirrorCopies()
        let pending = records.filter { $0.mirrorCopies.contains { $0.status == .pending } }.map(\.id)
        let keep = Set(pending.map(\.uuidString))
        if let folders = try? FileManager.default.contentsOfDirectory(atPath: Self.mirrorStagingRoot.path) {
            for name in folders where !keep.contains(name) {
                try? FileManager.default.removeItem(at: Self.mirrorStagingRoot.appendingPathComponent(name))
            }
        }
        guard !pending.isEmpty else { return }
        Task {
            for id in pending { await self.runMirrors(recordID: id) }
        }
    }

    /// Deletes the done copies of a record being deleted: to a mirror's
    /// trash when it keeps one (restoring brings back only the upload
    /// itself). A limited key never goes there (`trashObject` deletes it for
    /// good). A copy deleted for good on an Edge mirror is forgotten by the
    /// Worker through the pending clean-ups, its limit closed first when it
    /// has one (docs/aktar-edge.md, E2). Failures are told, not thrown: the
    /// upload is gone already.
    func deleteMirrorCopies(_ copies: [MirrorCopy], filename: String) async {
        let failures = await mirrorCopier.deleteCopies(
            copies, destinations: destinationStore.destinations,
            trash: { [weak self] key, mirror, provider in
                guard mirror.usesTrash, let self else { return false }
                try await self.trashObject(key: key, destination: mirror, provider: provider)
                return true
            },
            deleted: { [weak self] key, mirror, provider in
                await self?.mirrorCopyDeleted(key, on: mirror, provider: provider)
            }
        )
        guard let first = failures.first else { return }
        NotificationService.notifyMirrorProblem(
            filename: filename,
            message: String(localized: "Couldn\u{2019}t delete the copy on \(first.copy.destinationName): \(first.error)")
        )
    }

    private func mirrorCopyDeleted(_ key: String, on mirror: DestinationConfig, provider: any StorageBackend) async {
        forgetDeletedKeyOnEdge(key, records: [], destination: mirror, provider: provider)
        await galleries.update(lost: galleries.lost(key: key, destination: mirror))
    }
}

extension UploadRecord {
    /// The copies that are on their mirrors now.
    var doneMirrorCopies: [MirrorCopy] { mirrorCopies.filter { $0.status == .done } }
}
