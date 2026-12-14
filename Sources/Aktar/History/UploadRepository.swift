import Foundation
import SwiftData
import UniformTypeIdentifiers

@MainActor
final class UploadRepository {
    let modelContainer: ModelContainer
    let modelContext: ModelContext

    init() {
        // ShortLink and the Library's models are models of their own, not
        // relationships, so adding them is a lightweight migration of the
        // existing store (docs/library.md, "Data model per platform").
        let schema = Self.schema
        let configuration = ModelConfiguration(schema: schema)
        do {
            modelContainer = try ModelContainer(for: schema, configurations: [configuration])
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
        modelContext = modelContainer.mainContext
        library = LibraryStore(modelContext: modelContext)
    }

    static let schema = Schema([UploadRecord.self, ShortLink.self, LibraryTag.self, LibraryCollection.self, LibraryMembership.self, LibraryGallery.self])

    /// Star, note, tags, collections and galleries.
    let library: LibraryStore

    /// Told when a record leaves history for good, so its text in the image
    /// index goes too (docs/library.md, "Privacy").
    var onRecordRemoved: ((UUID) -> Void)?
    /// Told of every new record with the file the upload was made from
    /// (the Finder extension's index, docs/checks-and-extras.md, part 5).
    var onRecorded: ((UploadRecord, URL) -> Void)?

    @discardableResult
    /// `uploadedFileURL` is the file that was actually sent when it isn't
    /// `input.fileURL` itself, such as the ZIP of a folder. `thumbnail` is
    /// the one made from it, nil when none could be made (or thumbnails
    /// are off for the destination).
    func record(result: UploadResult, input: UploadInput, destination: DestinationConfig, expiryDays: Int? = nil, uploadedFileURL: URL? = nil, contentHash: String? = nil, thumbnail: Data? = nil) -> UploadRecord {
        let fileURL = uploadedFileURL ?? input.fileURL
        // An imported file keeps the service's date (docs/aktar-edge.md, N4).
        let createdAt = input.imported?.createdAt ?? Date.now
        let record = UploadRecord(
            localFilename: input.originalFilename,
            objectKey: result.objectKey,
            publicURLString: result.publicURL.absoluteString,
            destinationID: destination.id,
            destinationName: destination.name,
            mimeType: ContentTypeResolver.resolve(for: fileURL),
            byteSize: result.byteSize,
            createdAt: createdAt,
            expiresAt: expiryDays.map { createdAt.addingTimeInterval(TimeInterval($0) * 86_400) },
            contentHash: contentHash,
            watchedFolderID: input.watch?.folderID,
            watchedFolderName: input.watch?.folderName
        )
        record.captureId = input.captureID?.uuidString
        record.edgeLimit = input.edgeLimit
        modelContext.insert(record)
        try? modelContext.save()
        onRecorded?(record, input.fileURL)
        if let thumbnail {
            ThumbnailStore.shared.store(thumbnail, for: record.id)
        } else if destination.thumbnailMode != .off {
            // Nothing could be made from the file itself; downloading it
            // again later wouldn't do better.
            ThumbnailStore.shared.markUnavailable(record.id)
        }
        return record
    }

    /// A replace (`UploadManager.replace`): the entry keeps its ID, key and
    /// link, and gets the new file's size, hash, type and thumbnail, a
    /// "Replaced" date, and, for an expiring key, a new expiry. Without an
    /// entry (a bucket object Aktar didn't upload, or one removed from
    /// history), the replace is added to history.
    @discardableResult
    func replace(recordID: UUID?, result: UploadResult, input: UploadInput, destination: DestinationConfig, expiryDays: Int?, uploadedFileURL: URL, contentHash: String?, thumbnail: Data?) -> UploadRecord {
        let now = Date.now
        guard let recordID, let record = record(id: recordID) else {
            let record = self.record(result: result, input: input, destination: destination, expiryDays: expiryDays, uploadedFileURL: uploadedFileURL, contentHash: contentHash, thumbnail: thumbnail)
            record.replacedAt = now
            try? modelContext.save()
            return record
        }
        record.byteSize = result.byteSize
        record.mimeType = ContentTypeResolver.resolve(for: uploadedFileURL)
        record.contentHash = contentHash
        record.replacedAt = now
        record.remoteDeletedAt = nil
        record.expiresAt = expiryDays.map { now.addingTimeInterval(TimeInterval($0) * 86_400) }
        try? modelContext.save()
        let store = ThumbnailStore.shared
        if let thumbnail {
            store.store(thumbnail, for: record.id)
        } else {
            store.remove(for: record.id)
            if destination.thumbnailMode != .off { store.markUnavailable(record.id) }
        }
        return record
    }

    func record(id: UUID) -> UploadRecord? {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.id == id })
        return try? modelContext.fetch(descriptor).first
    }

    func delete(_ record: UploadRecord) {
        let id = record.id
        modelContext.delete(record)
        try? modelContext.save()
        ThumbnailStore.shared.remove(for: id)
        // Its memberships are tombstoned; its star and note went with it.
        library.recordRemoved(id)
        onRecordRemoved?(id)
    }

    /// Turning a destination's thumbnails off removes the ones made for it.
    func removeThumbnails(destinationID: UUID) {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.destinationID == destinationID })
        ThumbnailStore.shared.remove(((try? modelContext.fetch(descriptor)) ?? []).map(\.id))
    }

    /// Keeps history in step with changes made from the bucket browser: an
    /// object that was deleted there drops out of history, and one that was
    /// renamed or moved gets its new key and link.
    func objectDeleted(key: String, destinationID: UUID) {
        for record in records(key: key, destinationID: destinationID) {
            delete(record)
        }
    }

    /// Moving a file out of its expiring prefix keeps it, and moving one into
    /// a prefix makes it expire (a copy counts from now), but only when
    /// `rulesActive`: without Aktar's rules in the bucket nothing deletes it,
    /// and a folder that happens to be called `tmp/7d/` is just a folder.
    func objectMoved(from oldKey: String, to newKey: String, destination: DestinationConfig, rulesActive: Bool) {
        for record in records(key: oldKey, destinationID: destination.id) {
            record.objectKey = newKey
            if let days = UploadExpiry.days(forKey: newKey) {
                if UploadExpiry.days(forKey: oldKey) == days {
                    // Renamed inside its folder: expires on the same day.
                } else if rulesActive {
                    record.expiresAt = Date.now.addingTimeInterval(TimeInterval(days) * 86_400)
                    record.expiryByApp = nil
                } else if record.expiryByApp != true {
                    record.expiresAt = nil
                }
            } else if record.expiryByApp != true {
                // Aktar deletes an app-mode upload itself, wherever it is.
                record.expiresAt = nil
            }
            // A share link follows its file; a key link is made again.
            if destination.capabilities.keyLinks, let url = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: newKey) {
                record.publicURLString = url.absoluteString
            }
        }
        try? modelContext.save()
    }

    /// Uploads to `destinationID` stop expiring: its bucket no longer has
    /// Aktar's rules, so those files stay for good, and neither the history
    /// nor the expiry sweep may treat them as due.
    /// Uploads set to be deleted by Aktar itself (`expiryByApp`, Delete
    /// After in app mode) aren't affected: they don't rely on the rules.
    func clearExpiry(destinationID: UUID) {
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.destinationID == destinationID && $0.expiresAt != nil }
        )
        for record in (try? modelContext.fetch(descriptor)) ?? [] where record.expiryByApp != true {
            record.expiresAt = nil
        }
        try? modelContext.save()
    }

    /// Expiring uploads whose time is up. The bucket's lifecycle rule usually
    /// deletes the object first; these are what the app still has to clean up.
    func expiredRecords(now: Date = .now) -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { record in
                if let expiresAt = record.expiresAt {
                    return expiresAt <= now
                } else {
                    return false
                }
            }
        )
        // One in the trash isn't at its key any more.
        return ((try? modelContext.fetch(descriptor)) ?? []).filter { $0.trashedAt == nil }
    }

    /// An earlier upload of the same bytes to the same destination whose
    /// link can be handed out again: not deleted, and expiring the same
    /// way the new upload would. Both never expire, or both are in the
    /// same `tmp/{N}d/` folder and the earlier one hasn't expired yet.
    /// Not one whose key something else was uploaded to later (a `{filename}`
    /// path gives the same key to different files): that link shows the
    /// newer file now. Whether the file is still in the bucket, unchanged,
    /// is up to the caller.
    func reusableRecord(destinationID: UUID, contentHash: String, expiryDays: Int?, now: Date = .now) -> UploadRecord? {
        let hash: String? = contentHash
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.destinationID == destinationID && $0.contentHash == hash && $0.remoteDeletedAt == nil && $0.trashedAt == nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return ((try? modelContext.fetch(descriptor)) ?? []).first { record in
            // A closed link isn't handed out again, nor a limited one (E2).
            if record.sharePageClosed == true || record.isEdgeLimited { return false }
            if let expiryDays {
                guard let expiresAt = record.expiresAt, expiresAt > now else { return false }
                guard UploadExpiry.days(forKey: record.objectKey) == expiryDays else { return false }
            } else if record.expiresAt != nil {
                return false
            }
            return !records(key: record.objectKey, destinationID: destinationID).contains {
                $0.createdAt > record.createdAt && $0.contentHash != record.contentHash
            }
        }
    }

    /// History entries whose link opens the page at `key` (one, or every
    /// file of a gallery).
    func records(sharePageKey key: String, destinationID: UUID) -> [UploadRecord] {
        let pageKey: String? = key
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.sharePageKey == pageKey && $0.destinationID == destinationID && $0.trashedAt == nil }
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// History entries of the object at `key`.
    func records(key: String, destinationID: UUID) -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.objectKey == key && $0.destinationID == destinationID && $0.trashedAt == nil }
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Whether history has a record of the object at `key` on the
    /// destination, one in the Trash included (it can be restored), and not
    /// one whose file was deleted. An import skips a file it already
    /// imported while this holds.
    func hasRecord(key: String, destinationID: UUID) -> Bool {
        var descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.objectKey == key && $0.destinationID == destinationID && $0.remoteDeletedAt == nil }
        )
        descriptor.fetchLimit = 1
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }

    /// A destination's uploads that are still there: not in the trash and
    /// not deleted.
    func records(destinationID: UUID) -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.destinationID == destinationID && $0.trashedAt == nil && $0.remoteDeletedAt == nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// History entries in a destination's trash (docs/trash.md).
    func trashedRecords(destinationID: UUID) -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.destinationID == destinationID && $0.trashedAt != nil }
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    func save() {
        try? modelContext.save()
    }

    /// The captures behind starred records, which "Keep captures for"
    /// never deletes (docs/capture-editor.md).
    func starredCaptureIDs() -> Set<UUID> {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.captureId != nil && $0.starredAt != nil })
        return Set(((try? modelContext.fetch(descriptor)) ?? []).compactMap { $0.captureId.flatMap(UUID.init(uuidString:)) })
    }

    /// The records made from a capture, newest first.
    func records(captureID: UUID) -> [UploadRecord] {
        let id: String? = captureID.uuidString
        var descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.captureId == id && $0.trashedAt == nil })
        descriptor.sortBy = [SortDescriptor(\.createdAt, order: .reverse)]
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Records with copies on mirror destinations (docs/mirror-destinations.md).
    func recordsWithMirrorCopies() -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.mirrorCopiesJSON != nil })
        return (try? modelContext.fetch(descriptor)) ?? []
    }
}

extension UploadRepository {
    /// ShareX history entries (docs/custom-uploaders.md, "ShareX history on
    /// the Mac"): adds the matches to the history, skipping ones already there (same
    /// destination and key), so importing twice is harmless. Returns how
    /// many were added.
    func importShareXHistory(_ matches: [ShareXHistory.Match], destinations: [DestinationConfig]) -> Int {
        var added = 0
        var seen: Set<String> = []
        for match in matches {
            guard let destination = destinations.first(where: { $0.id == match.destinationID }) else { continue }
            let id = match.destinationID.uuidString + "\n" + match.key
            guard seen.insert(id).inserted, records(key: match.key, destinationID: destination.id).isEmpty else { continue }
            let ext = (match.entry.fileName as NSString).pathExtension
            let record = UploadRecord(
                localFilename: match.entry.fileName,
                objectKey: match.key,
                publicURLString: match.entry.url,
                destinationID: destination.id,
                destinationName: destination.name,
                mimeType: UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream",
                byteSize: 0,
                createdAt: match.entry.date ?? .now
            )
            record.importSource = "sharex"
            if destination.kind == .http {
                record.deletionURL = match.entry.deletionURL
                record.thumbnailURL = match.entry.thumbnailURL
            }
            modelContext.insert(record)
            added += 1
        }
        save()
        return added
    }
}
