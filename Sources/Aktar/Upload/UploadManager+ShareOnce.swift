import Foundation

/// Share Text Once (docs/share-pages.md, part 7, "Share Once"): the text is
/// encrypted on this Mac, uploaded with a page that shows it once and then
/// deletes both with presigned DELETEs.
extension UploadManager {
    struct ShareOnceResult {
        /// The page link with `#k=<key>`, as copied.
        let link: URL
        let recordID: UUID
        let expiresAt: Date
    }

    enum ShareOnceError: LocalizedError {
        case empty
        case tooLong
        /// The bucket doesn't let pages on `origin` send DELETEs to it.
        case cors(origin: String, hint: String?)

        var errorDescription: String? {
            switch self {
            case .empty:
                return String(localized: "Write the text to share first.")
            case .tooLong:
                return String(localized: "The text is too long to share once (1 MB at most).")
            case .cors(let origin, let hint):
                let message = String(localized: "This bucket doesn\u{2019}t let the page delete the message after it\u{2019}s read. Allow DELETE from \(origin) in its CORS settings, then try again.")
                return hint.map { message + "\n\n" + $0 } ?? message
            }
        }
    }

    /// Destinations that can share once: S3 ones, which presign the
    /// DELETEs and can hold pages.
    func shareOnceDestinations() -> [DestinationConfig] {
        destinationStore.destinations.filter { $0.capabilities.temporaryLinks && $0.capabilities.sharePages }
    }

    /// Encrypts `text`, uploads it with its page and keeps a history record
    /// (source "Share Once"). Nothing is left in the bucket when a step
    /// fails. `corsDoneByHand`: the user added the CORS rule in the
    /// provider's dashboard (a key that can't read or write CORS).
    func shareTextOnce(_ text: String, duration: TimeInterval, destination: DestinationConfig, corsDoneByHand: Bool = false) async throws -> ShareOnceResult {
        let bytes = Data(text.utf8)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShareOnceError.empty }
        guard bytes.count <= ShareOnce.maxTextBytes else { throw ShareOnceError.tooLong }
        let credentials = try KeychainService.load(for: destination.id)
        guard let provider = StorageBackends.s3(config: destination, credentials: credentials, for: \.temporaryLinks) else {
            throw StorageError.unsupported
        }
        guard PublicURLResolver.isValidBaseURL(destination.publicBaseURL) else { throw StorageError.invalidPublicBaseURL }

        // Presigned URLs last at most 7 days, so the link can't outlive them.
        let seconds = Int64(min(duration, 7 * 86_400))
        let now = Date.now
        let expires = now.addingTimeInterval(TimeInterval(seconds))
        // Under the lifecycle prefix only where the bucket has that rule;
        // Aktar deletes it at the exact time either way (`expiryByApp`).
        let days = ShareOnce.lifecycleDays(forSeconds: TimeInterval(seconds))
        let fileKey = SharePages.encryptedKey(expiryDays: ExpiryRuleStore.shared.durations(destination.id).contains(days) ? days : nil)
        let pageKey = SharePages.pageKey(forFileKey: fileKey)

        if !corsDoneByHand {
            try await ensureBurnCORS(destination: destination, provider: provider, pageKey: pageKey, fileKey: fileKey)
        }

        // Sealed as a file, as every encrypted upload is.
        let keys = ShareEncryption.KeyMaterial.newLinkKey()
        let folder = try TempFiles.newFolder(in: TempFiles.encrypting)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plain = folder.appendingPathComponent("message.txt")
        let sealed = folder.appendingPathComponent("sealed.bin")
        try bytes.write(to: plain)
        let metadata = ShareOnce.metadata(textBytes: bytes.count)
        try await Task.detached(priority: .userInitiated) {
            try ShareEncryption.encrypt(file: plain, to: sealed, metadata: metadata, keys: keys)
        }.value
        let sealedData = try Data(contentsOf: sealed)

        try await provider.putObject(data: sealedData, objectKey: fileKey, contentType: "application/octet-stream", cacheControl: ShareOnce.cacheControl)
        let pageLink: URL
        do {
            // A temporary-link destination signs both for the chosen time.
            let fileLink: URL
            if destination.temporaryLink != nil {
                fileLink = try await provider.temporaryURL(for: fileKey, expiresIn: seconds)
                pageLink = try await provider.temporaryURL(for: pageKey, expiresIn: seconds)
            } else {
                guard let file = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: fileKey),
                      let page = PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: pageKey) else {
                    throw StorageError.invalidPublicBaseURL
                }
                fileLink = file
                pageLink = page
            }
            let deletes = [
                try await provider.presignedDELETE(for: fileKey, expiresIn: seconds).absoluteString,
                try await provider.presignedDELETE(for: pageKey, expiresIn: seconds).absoluteString,
            ]
            let page = ShareOnce.page(
                lang: Self.pageLanguage, created: now, expires: expires, fileURL: fileLink.absoluteString,
                encryptedSize: Int64(sealedData.count), deleteURLs: deletes
            )
            try await writePage(page, key: pageKey, provider: provider, destination: destination, cacheControl: ShareOnce.cacheControl)
        } catch {
            // The file can't be opened without its page.
            try? await provider.delete(objectKey: fileKey)
            throw error
        }

        let record = UploadRecord(
            localFilename: ShareOnce.filename,
            objectKey: fileKey,
            publicURLString: PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: fileKey)?.absoluteString ?? "",
            destinationID: destination.id,
            destinationName: destination.name,
            mimeType: "text/plain",
            byteSize: sealedData.count,
            createdAt: now,
            expiresAt: expires
        )
        record.sharePageKey = pageKey
        record.encryptionKey = ShareEncryption.base64URL(keys.key)
        record.importSource = ShareOnce.source
        record.expiryByApp = true
        repository.modelContext.insert(record)
        repository.save()
        ThumbnailStore.shared.markUnavailable(record.id)
        // Never shortened: the link carries the key.
        return ShareOnceResult(link: UploadRecord.appendingFragment(keys.fragment, to: pageLink), recordID: record.id, expiresAt: expires)
    }

    /// Undo: both objects go, and the record.
    func undoShareOnce(recordID: UUID) async throws {
        guard let record = repository.record(id: recordID) else { return }
        try await deleteRemote(record, toTrash: false)
    }

    /// The page sends its DELETEs to the S3 endpoint, so when it's served
    /// from another origin the bucket's CORS rule must allow DELETE from it
    /// (the file request rule, which has DELETE). The browser's own
    /// preflight is asked first; then Aktar adds the rule; a key that can't
    /// do either stops here with what to add by hand.
    private func ensureBurnCORS(destination: DestinationConfig, provider: S3Provider, pageKey: String, fileKey: String) async throws {
        let pageOrigin = destination.temporaryLink != nil
            ? SharePages.origin(of: try provider.endpointURL(for: pageKey).absoluteString)
            : SharePages.origin(of: destination.publicBaseURL)
        let deleteOrigin = SharePages.origin(of: try provider.endpointURL(for: fileKey).absoluteString)
        guard ShareOnce.needsCORS(pageOrigin: pageOrigin, deleteOrigin: deleteOrigin), let pageOrigin else { return }
        if await provider.allowsBrowserDELETE(from: pageOrigin, objectKey: fileKey) { return }
        do {
            try await provider.ensureCORSRule(origin: pageOrigin)
        } catch {
            throw ShareOnceError.cors(origin: pageOrigin, hint: CORSPreflight.hint(for: error, destination: destination))
        }
        if var current = destinationStore.destinations.first(where: { $0.id == destination.id }) {
            current.requestCorsOrigin = pageOrigin
            destinationStore.update(current)
        }
    }
}
