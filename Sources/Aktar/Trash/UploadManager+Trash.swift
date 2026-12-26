import Foundation

/// The bucket's trash (docs/trash.md): deletes that go there first, and
/// what the Trash view does with them.
extension UploadManager {
    // MARK: - History entries

    /// The history entries of the object at `key`, ones that came by history
    /// sync from another device included.
    private func uploads(ofKey key: String, on destination: DestinationConfig) -> [UploadRecord] {
        repository.modelContext.uploads(key: key) { destinationStore.destination(id: $0)?.id == destination.id }
    }

    /// The ones in the destination's trash, synced ones included.
    func trashedUploads(on destination: DestinationConfig) -> [UploadRecord] {
        var isThere: [UUID: Bool] = [:]
        return repository.modelContext.trashedUploads { id in
            if let known = isThere[id] { return known }
            let answer = destinationStore.destination(id: id)?.id == destination.id
            isThere[id] = answer
            return answer
        }
    }

    // MARK: - Moving to the trash

    /// An upload deleted with Trash on: its file (and its page, unless
    /// another upload still opens it) move under `.aktar-trash/<date>/`,
    /// and its history entries stay, hidden, until a restore. Thumbnails
    /// in the bucket are deleted as usual; short links are left alone.
    /// Galleries that list it let go of it.
    func moveToTrash(_ record: UploadRecord, destination: DestinationConfig, provider: any StorageBackend, now: Date = .now) async throws {
        let key = record.objectKey
        var lost = galleries.lost(record, destination: destination)
        lost.trashedAt = now
        try await BucketThumbnails.delete(for: key, prefixes: thumbnailPrefixes(for: destination), provider: provider)
        let trashKey = Trash.key(for: key, deletedAt: now)
        try await provider.move(from: key, to: trashKey)
        if let pageKey = record.sharePageKey, !SharePages.isGalleryKey(pageKey),
           repository.records(sharePageKey: pageKey, destinationID: destination.id).allSatisfy({ $0.objectKey == key }) {
            try? await provider.move(from: pageKey, to: Trash.key(for: pageKey, deletedAt: now))
            if record.sharePageClosed == true {
                let closedKey = SharePages.closedKey(of: pageKey)
                try? await provider.move(from: closedKey, to: Trash.key(for: closedKey, deletedAt: now))
            }
        }
        // Its captions go with it (docs/local-transcripts.md).
        if let vtt = record.transcriptKey {
            try? await provider.move(from: vtt, to: Trash.key(for: vtt, deletedAt: now))
        }
        RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: key)
        for entry in uploads(ofKey: key, on: destination) {
            // Its limited copies close (docs/aktar-edge.md, E2).
            closeLimitedCopies(of: entry, destination: destination, provider: provider)
            entry.trashedAt = now
            entry.trashKey = trashKey
        }
        repository.save()
        await galleries.update(lost: lost)
    }

    /// A delete from the bucket browser, the local API or a watched folder
    /// on a destination with Trash on. With history entries it's
    /// `moveToTrash`; without, the object alone moves. A limited key is
    /// deleted for good instead (`deleteLimitedObject`).
    func trashObject(key: String, destination: DestinationConfig, provider: any StorageBackend) async throws {
        guard !Trash.isTrashKey(key) else {
            // Already in the trash: for good.
            try await provider.delete(objectKey: key)
            return
        }
        if EdgeLimits.isLimited(key) {
            try await deleteLimitedObject(key: key, destination: destination, provider: provider)
            return
        }
        if let newest = uploads(ofKey: key, on: destination).max(by: { $0.createdAt < $1.createdAt }) {
            try await moveToTrash(newest, destination: destination, provider: provider)
            return
        }
        try await BucketThumbnails.delete(for: key, prefixes: thumbnailPrefixes(for: destination), provider: provider)
        try await provider.move(from: key, to: Trash.key(for: key, deletedAt: .now))
        RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: key)
        await galleries.update(lost: galleries.lost(key: key, destination: destination))
    }

    /// A key under `aktar-limited/` never goes to the trash: under
    /// `.aktar-trash/` the Worker wouldn't count its downloads, so anyone
    /// with its one-time link who guessed the day could fetch it without a
    /// limit (docs/aktar-edge.md, E2). It's deleted for good, with what
    /// history knows of it, and its limit closed and forgotten through the
    /// pending clean-ups, a Limited Link copy's too.
    func deleteLimitedObject(key: String, destination: DestinationConfig, provider: any StorageBackend) async throws {
        try await BucketThumbnails.delete(for: key, prefixes: thumbnailPrefixes(for: destination), provider: provider)
        try await provider.delete(objectKey: key)
        RemoteThumbnailLoader.shared.forget(destinationID: destination.id, key: key)
        let records = repository.records(key: key, destinationID: destination.id)
        for record in records {
            shortLinks.cleanUpAfterFileDeleted(uploadID: record.id, destination: destination, filename: record.localFilename)
            if let vtt = record.transcriptKey { try? await provider.delete(objectKey: vtt) }
        }
        forgetDeletedKeyOnEdge(key, records: records, destination: destination, provider: provider)
        repository.objectDeleted(key: key, destinationID: destination.id)
    }

    // MARK: - The Trash view

    enum TrashError: LocalizedError {
        case noDestination
        var errorDescription: String? { String(localized: "This upload's destination was removed.") }
    }

    func trashProvider(_ destination: DestinationConfig) throws -> any StorageBackend {
        guard let credentials = try? KeychainService.load(for: destination.id) else { throw TrashError.noDestination }
        return StorageBackends.make(config: destination, credentials: credentials)
    }

    /// Everything under the destination's `.aktar-trash/`. History entries
    /// whose object is gone (emptied elsewhere, or the 30 days passed) are
    /// removed on the way.
    func listTrash(_ destination: DestinationConfig) async throws -> [BucketObject] {
        let provider = try trashProvider(destination)
        var objects: [BucketObject] = []
        var token: String?
        repeat {
            let page = try await provider.listRecursively(prefix: Trash.prefix, continuationToken: token)
            objects += page.objects
            token = page.nextContinuationToken
        } while token != nil
        let keys = Set(objects.map(\.key))
        let gone = trashedUploads(on: destination).filter { !keys.contains($0.trashKey ?? "") }
        let going = Set(gone.map(\.id))
        galleries.closeGaps(leaving: gone)
        for record in gone {
            forgetOnEdge(record, pageGone: pageLeavesTrash(with: record, alsoGoing: going), destination: destination, provider: provider)
            repository.delete(record)
        }
        return objects
    }

    /// The key a restore would write to and whether it's free; the view
    /// asks before restoring under another name.
    func restoreTarget(_ entry: Trash.Entry, destination: DestinationConfig) async throws -> (key: String, renamed: Bool) {
        let provider = try trashProvider(destination)
        guard try await provider.objectExists(key: entry.originalKey) else { return (entry.originalKey, false) }
        var number = 2
        while try await provider.objectExists(key: Trash.candidate(entry.originalKey, number: number)) {
            number += 1
        }
        return (Trash.candidate(entry.originalKey, number: number), true)
    }

    /// Restore: the object goes back to `key` (its original one, or a free
    /// name next to it), with its share page from the same trash folder
    /// and its history entries, and back into its galleries.
    func restoreFromTrash(_ entry: Trash.Entry, to key: String, destination: DestinationConfig) async throws {
        let provider = try trashProvider(destination)
        try await provider.move(from: entry.trashKey, to: key)
        let records = trashedUploads(on: destination).filter { $0.trashKey == entry.trashKey }
        // The page that went with it, at its own key (a renamed restore
        // keeps the page where the link points).
        let pageKeys = Set(records.compactMap(\.sharePageKey).filter { !SharePages.isGalleryKey($0) })
            .union([SharePages.pageKey(forFileKey: entry.originalKey)])
        for pageKey in pageKeys {
            for original in [pageKey, SharePages.closedKey(of: pageKey)] {
                guard let trashed = Trash.key(for: original, besides: entry.trashKey) else { continue }
                if (try? await provider.objectExists(key: trashed)) == true {
                    try? await provider.move(from: trashed, to: original)
                }
            }
        }
        // Its captions, back next to it.
        if let vtt = records.compactMap(\.transcriptKey).first,
           let trashed = Trash.key(for: vtt, besides: entry.trashKey) {
            let target = TranscriptEligibility.transcriptKey(forFileKey: key)
            if (try? await provider.move(from: trashed, to: target)) != nil {
                for record in records where record.transcriptKey != nil { record.transcriptKey = target }
            } else {
                for record in records { record.transcriptKey = nil; record.transcriptLang = nil }
            }
        }
        for record in records {
            record.trashedAt = nil
            record.trashKey = nil
            if key != entry.originalKey {
                record.objectKey = key
                if let url = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: key) {
                    record.publicURLString = url.absoluteString
                }
            }
        }
        repository.save()
        await galleries.update(restored: records.map { .init(recordID: $0.id, trashKey: entry.trashKey) })
    }

    /// Whether a record's page is gone once the record is: a gallery's isn't
    /// while another upload in the trash opens it.
    private func pageLeavesTrash(with record: UploadRecord, alsoGoing: Set<UUID>) -> Bool {
        if let gallery = record.ownGallery, galleries.isOpened(gallery, besides: alsoGoing) { return false }
        return pageGoesWith(record, alsoGoing: alsoGoing)
    }

    /// Delete for Good and Empty Trash: the objects (and the pages that
    /// went with them) and their history entries. A gallery's page goes with
    /// the last of its uploads.
    func deleteFromTrash(_ keys: [String], destination: DestinationConfig) async throws {
        guard !keys.isEmpty else { return }
        let provider = try trashProvider(destination)
        let gone = Set(keys)
        let records = trashedUploads(on: destination).filter { gone.contains($0.trashKey ?? "") }
        let pages = try await galleries.pagesLeaving(with: records, provider: provider)
        try await provider.delete(objectKeys: keys + pages.filter { !gone.contains($0) })
        let going = Set(records.map(\.id))
        galleries.closeGaps(leaving: records)
        for record in records {
            shortLinks.cleanUpAfterFileDeleted(uploadID: record.id, destination: destination, filename: record.localFilename)
            // What Edge kept about it under its own key goes too.
            forgetOnEdge(record, pageGone: pageLeavesTrash(with: record, alsoGoing: going), destination: destination, provider: provider)
            repository.delete(record)
        }
    }

    // MARK: - Emptying

    /// Sets the trash rule up in the bucket when the key can; otherwise
    /// the app sweeps (`sweepTrash`). Returns whether the rule is in place.
    @discardableResult
    func setUpTrashRule(for destination: DestinationConfig) async -> Bool {
        guard destination.usesTrash,
              let credentials = try? KeychainService.load(for: destination.id),
              let provider = StorageBackends.s3(config: destination, credentials: credentials, for: \.expiryRules) else {
            TrashRuleStore.shared.set(destination.id, active: false)
            return false
        }
        do {
            try await provider.ensureTrashRule()
            TrashRuleStore.shared.set(destination.id, active: true)
            return true
        } catch {
            TrashRuleStore.shared.set(destination.id, active: false)
            return false
        }
    }

    /// At launch and once a day: for each destination with Trash on and
    /// no rule, the `.aktar-trash/<date>/` folders more than 30 days old.
    func sweepTrash(now: Date = .now) async {
        for destination in destinationStore.destinations where destination.usesTrash && !TrashRuleStore.shared.isActive(destination.id) {
            guard destination.capabilities.list, let provider = try? trashProvider(destination),
                  let listing = try? await provider.list(prefix: Trash.prefix, continuationToken: nil) else { continue }
            for folder in Trash.expiredFolders(listing.folders, now: now) {
                var token: String?
                repeat {
                    guard let page = try? await provider.listRecursively(prefix: folder, continuationToken: token) else { break }
                    let keys = page.objects.map(\.key)
                    if !keys.isEmpty { try? await provider.delete(objectKeys: keys) }
                    token = page.nextContinuationToken
                } while token != nil
            }
        }
    }
}
