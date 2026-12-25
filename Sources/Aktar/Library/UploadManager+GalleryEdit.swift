import Foundation

/// A gallery being edited (docs/share-pages.md, part 7, "Edit a gallery"):
/// the files of an upload group's gallery (records that share one
/// `.gallery.html` page key), or of one made with Share as Gallery.
struct GalleryEditTarget: Identifiable {
    enum Source: Equatable {
        /// Records whose `sharePageKey` is the page.
        case uploads
        /// A `LibraryGallery`, by its id.
        case library(UUID)
    }

    let id = UUID()
    let source: Source
    let destinationID: UUID
    let pageKey: String
    /// The files in the page's order.
    let members: [UUID]
    let title: String
}

extension UploadManager {
    /// Whether a record's link is a gallery that can be edited.
    func isEditableGallery(_ record: UploadRecord) -> Bool {
        guard let key = record.sharePageKey, SharePages.isGalleryKey(key) else { return false }
        return destinationStore.destination(id: record.destinationID) != nil
    }

    /// The gallery a record belongs to, its files in the page's order (read
    /// back from the page; history's order when it can't be read).
    func galleryEditTarget(for record: UploadRecord) async -> GalleryEditTarget? {
        guard isEditableGallery(record), let pageKey = record.sharePageKey,
              let destination = destinationStore.destination(id: record.destinationID) else { return nil }
        let owners = repository.records(sharePageKey: pageKey, destinationID: destination.id).sorted { $0.createdAt < $1.createdAt }
        var members = owners.map(\.id)
        if let (_, provider) = try? galleryContext(destination.id),
           let data = await readPage(pageWriteKey(pageKey, destinationID: destination.id), provider: provider) {
            // The page also lists files that kept their own link (a reused
            // upload), so every upload of the destination is a candidate.
            let candidates = repository.records(destinationID: destination.id).map { (id: $0.id, key: $0.objectKey) }
            members = GalleryEdit.ordered(candidates, byPageFiles: data.fileURLs, extra: members)
        }
        let title = galleryTitle(members)
        return GalleryEditTarget(source: .uploads, destinationID: destination.id, pageKey: pageKey, members: members, title: title)
    }

    func galleryEditTarget(for gallery: LibraryGallery) -> GalleryEditTarget {
        let members = gallery.members.filter { repository.record(id: $0) != nil }
        return GalleryEditTarget(source: .library(gallery.id), destinationID: gallery.destinationID, pageKey: gallery.pageKey,
                                 members: members, title: gallery.title)
    }

    /// Add Uploads: the destination's other uploads that can be in a
    /// gallery, newest first.
    func galleryAddCandidates(_ target: GalleryEditTarget, excluding: [UUID]) -> [UploadRecord] {
        let records = repository.records(destinationID: target.destinationID)
            .filter { !excluding.contains($0.id) && $0.importSource != ShareOnce.source }
        let eligible = Set(split(records, for: .shareGallery).eligible.map(\.id))
        return records.filter { eligible.contains($0.id) }
    }

    /// Save: the page is written again at the same key (same link), with the
    /// same `created` and `expires`, and purged like Replace File does. A
    /// gallery left with no files is closed instead. Removed uploads stay;
    /// their records lose the page.
    func saveGallery(_ target: GalleryEditTarget, members: [UUID]) async throws {
        let page = GalleryID(destinationID: target.destinationID, pageKey: target.pageKey)
        try await galleries.make(page, of: members) { try await writeGallery(target, page: page, members: members) }
    }

    private func writeGallery(_ target: GalleryEditTarget, page id: GalleryID, members: [UUID]) async throws {
        let (destination, provider) = try galleryContext(target.destinationID)
        let library = target.source.libraryID.flatMap { id in repository.library.galleries().first { $0.id == id } }
        let isClosed: Bool
        switch target.source {
        case .uploads: isClosed = pageWriteKey(target.pageKey, destinationID: destination.id) != target.pageKey
        case .library: isClosed = library?.closed == true
        }
        let writeKey = isClosed ? SharePages.closedKey(of: target.pageKey) : target.pageKey
        let old = members.isEmpty ? nil : await readPage(writeKey, provider: provider)
        // One deleted while the sheet was open is gone from the page already.
        let records = members.compactMap { repository.record(id: $0) }.filter { $0.trashedAt == nil }
        let ids = records.map(\.id)

        if ids.isEmpty {
            try await writePage(SharePage(kind: .closed, lang: Self.pageLanguage, created: .now, expires: nil),
                                key: target.pageKey, provider: provider, destination: destination)
        } else {
            let created = old?.created ?? library?.createdAt ?? records.map(\.createdAt).min() ?? .now
            let expires = old.map(\.expires) ?? library?.expiresAt ?? Self.pageExpiry(records.map(\.expiresAt))
            let files = try await galleryFiles(records, host: (destination, provider))
            let page = SharePage(kind: .gallery, lang: Self.pageLanguage, created: created, expires: expires, files: files)
            try await writePage(page, key: writeKey, provider: provider, destination: destination)
        }

        // By their ids: history may have let go of one meanwhile.
        let title = galleryTitle(ids)
        switch target.source {
        case .uploads:
            let (removed, added) = GalleryEdit.changes(from: target.members, to: members)
            for record in removed.compactMap({ repository.record(id: $0) }) {
                if record.sharePageKey == target.pageKey {
                    record.sharePageKey = nil
                    record.sharePageClosed = nil
                }
                record.setGalleryPlace(nil, in: id)
            }
            // An added upload with a page of its own keeps it (as a reused
            // file of a group does); the page lists it either way.
            for record in ids.compactMap({ repository.record(id: $0) }) {
                if record.sharePageKey == nil, added.contains(record.id) {
                    record.sharePageKey = target.pageKey
                    record.sharePageClosed = isClosed ? true : nil
                }
                record.markShown(in: id, isMember: false)
            }
            repository.save()
        case .library:
            if let library {
                repository.library.updateGallery(library, memberIDs: ids, title: ids.isEmpty ? library.title : title)
                if ids.isEmpty { repository.library.setGalleryClosed(library, closed: true) }
            }
        }
        if !isClosed || ids.isEmpty, let credentials = try? KeychainService.load(for: destination.id) {
            await purgePage(target.pageKey, destination: destination, credentials: credentials, filename: title)
        }
    }

    // MARK: - Helpers

    private func galleryContext(_ destinationID: UUID) throws -> (DestinationConfig, any StorageBackend) {
        guard let destination = destinationStore.destination(id: destinationID) else {
            throw StorageError.unknown(String(localized: "This upload's destination was removed."))
        }
        return (destination, StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id)))
    }

    private func readPage(_ key: String, provider: any StorageBackend) async -> (created: Date, expires: Date?, fileURLs: [String])? {
        guard let object = try? await provider.getObject(key: key, maxBytes: 4 * 1024 * 1024) else { return nil }
        return SharePages.pageData(fromHTML: String(decoding: object.data, as: UTF8.self))
    }

    /// "<first> +N", as the Library names galleries.
    private func galleryTitle(_ ids: [UUID]) -> String {
        let names = ids.compactMap { repository.record(id: $0)?.localFilename }
        guard let first = names.first else { return "" }
        return names.count == 1 ? first : "\(first) +\(names.count - 1)"
    }

    /// The page's files as Share as Gallery builds them, each linked
    /// through its own destination.
    private func galleryFiles(_ records: [UploadRecord], host: (DestinationConfig, any StorageBackend)) async throws -> [SharePage.File] {
        let members = records.map { record in
            LibraryGalleryBuilder.Member(
                id: record.id, name: record.localFilename, size: Int64(record.byteSize), mimeType: record.mimeType,
                destination: bulkDestination(record.destinationID), objectKey: record.objectKey,
                publicURL: record.publicURL?.absoluteString ?? record.publicURLString,
                thumbnailURL: record.thumbnailURL, expiresAt: record.expiresAt,
                transcriptKey: record.transcriptKey, transcriptLang: record.transcriptLang
            )
        }
        var providers: [UUID: (DestinationConfig, any StorageBackend)] = [host.0.id: host]
        func provider(_ id: UUID) throws -> (DestinationConfig, any StorageBackend) {
            if let cached = providers[id] { return cached }
            let made = try galleryContext(id)
            providers[id] = made
            return made
        }
        return try await LibraryGalleryBuilder.files(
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
        ).files
    }
}

private extension GalleryEditTarget.Source {
    var libraryID: UUID? {
        if case .library(let id) = self { return id }
        return nil
    }
}
