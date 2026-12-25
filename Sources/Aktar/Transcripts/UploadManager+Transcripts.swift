import Foundation

/// The storage side of local transcripts (docs/local-transcripts.md): the
/// `.vtt` next to its file, the page's `files[].captions`, and the .vtt
/// following its file on delete, trash, restore and moves.
extension UploadManager {
    /// Whether a destination can hold captions: it addresses files by key
    /// and makes their links from it, so `<key>.vtt` sits next to the file.
    nonisolated static func supportsTranscripts(_ destination: DestinationConfig) -> Bool {
        destination.capabilities.keys && destination.capabilities.keyLinks
    }

    /// What keeps a record from a transcript now, or nil.
    func transcriptProblem(_ record: UploadRecord) -> TranscriptEligibility.Problem? {
        let destination = destinationStore.destination(for: record)
        return TranscriptEligibility.problem(
            mimeType: record.mimeType, filename: record.localFilename, isEncrypted: record.isEncrypted,
            isRequestFile: record.requestID != nil, isShareOnce: record.importSource == ShareOnce.source,
            isTrashed: record.trashedAt != nil,
            destinationSupports: destination.map(Self.supportsTranscripts) ?? false
        )
    }

    private func transcriptContext(_ record: UploadRecord) throws -> (DestinationConfig, any StorageBackend) {
        guard let destination = destinationStore.destination(for: record) else {
            throw StorageError.unknown(String(localized: "This upload's destination was removed."))
        }
        return (destination, StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id)))
    }

    /// The file itself, into `target`, for an older upload's transcript.
    func downloadForTranscript(_ record: UploadRecord, to target: URL) async throws {
        let (_, provider) = try transcriptContext(record)
        guard try await provider.download(key: record.objectKey, to: target, maxBytes: 16 * 1024 * 1024 * 1024) else {
            throw StorageError.unknown(String(localized: "The file isn\u{2019}t in the bucket any more."))
        }
    }

    /// Uploads the captions as `<file key>.vtt`, records them, and adds them
    /// to the record's page when it has one.
    func attachTranscript(_ record: UploadRecord, vtt: String, lang: String) async throws {
        let (destination, provider) = try transcriptContext(record)
        let key = TranscriptEligibility.transcriptKey(forFileKey: record.objectKey)
        try await provider.putObject(data: Data(vtt.utf8), objectKey: key, contentType: WebVTT.contentType, cacheControl: SharePages.cacheControl)
        record.transcriptKey = key
        record.transcriptLang = lang
        repository.save()
        await updatePageCaptions(record, destination: destination, provider: provider)
    }

    /// Remove Captions: the .vtt goes and the page loses them.
    func removeCaptions(_ record: UploadRecord) async throws {
        let (destination, provider) = try transcriptContext(record)
        if let key = record.transcriptKey {
            try await provider.delete(objectKey: key)
        }
        record.transcriptKey = nil
        record.transcriptLang = nil
        repository.save()
        await updatePageCaptions(record, destination: destination, provider: provider)
    }

    /// A replaced file's old captions no longer match it: they go, and the
    /// page (rewritten by the replace) has none until it's transcribed again.
    func dropStaleTranscript(_ record: UploadRecord) async {
        guard let key = record.transcriptKey else { return }
        record.transcriptKey = nil
        record.transcriptLang = nil
        repository.save()
        guard let (destination, provider) = try? transcriptContext(record) else { return }
        try? await provider.delete(objectKey: key)
        // A gallery isn't rewritten by Replace File: take the captions out.
        if record.sharePageKey.map(SharePages.isGalleryKey) == true {
            await updatePageCaptions(record, destination: destination, provider: provider)
        }
    }

    /// The captions' text, from the bucket; nil when they can't be read.
    func downloadTranscript(_ record: UploadRecord) async -> String? {
        guard let key = record.transcriptKey, let (_, provider) = try? transcriptContext(record),
              let object = try? await provider.getObject(key: key, maxBytes: 16 * 1024 * 1024) else { return nil }
        return String(decoding: object.data, as: UTF8.self)
    }

    /// Writes the record's page again with its captions as the record has
    /// them (the same page data rewrite Edit Gallery's pages go through:
    /// the rest of the page unchanged), at the key it's written to while
    /// closed, and purges it.
    func updatePageCaptions(_ record: UploadRecord, destination: DestinationConfig, provider: any StorageBackend) async {
        guard let pageKey = record.sharePageKey else { return }
        await galleries.exclusively(GalleryID(destinationID: record.destinationID, pageKey: pageKey)) {
            await writePageCaptions(record, pageKey: pageKey, destination: destination, provider: provider)
        }
    }

    private func writePageCaptions(_ record: UploadRecord, pageKey: String, destination: DestinationConfig, provider: any StorageBackend) async {
        let writeKey = pageWriteKey(pageKey, destinationID: destination.id)
        guard let object = try? await provider.getObject(key: writeKey, maxBytes: 4 * 1024 * 1024) else { return }
        var captions: [SharePage.Caption]?
        if let key = record.transcriptKey, let (url, _) = try? await link(toKey: key, destination: destination, provider: provider) {
            captions = [SharePage.Caption(url: url.absoluteString, lang: record.transcriptLang,
                                          label: record.transcriptLang.map(TranscriptLanguage.label))]
        }
        guard let html = SharePages.settingCaptions(captions, forFileKey: record.objectKey,
                                                    inPageHTML: String(decoding: object.data, as: UTF8.self)) else { return }
        do {
            try await provider.putObject(data: Data(html.utf8), objectKey: writeKey, contentType: SharePages.contentType, cacheControl: SharePages.cacheControl)
        } catch {
            return
        }
        if writeKey == pageKey, let credentials = try? KeychainService.load(for: destination.id) {
            await purgePage(pageKey, destination: destination, credentials: credentials, filename: record.localFilename)
        }
    }

    // MARK: - Following the file

    /// After the file was deleted for good: its captions too.
    func deleteTranscriptFile(of record: UploadRecord, provider: any StorageBackend) async {
        guard let key = record.transcriptKey else { return }
        try? await provider.delete(objectKey: key)
    }

    /// The captions of the object at `oldKey` follow it to `newKey`.
    func moveTranscripts(from oldKey: String, to newKey: String, destination: DestinationConfig, provider: any StorageBackend) async {
        let records = repository.records(key: oldKey, destinationID: destination.id).filter { $0.transcriptKey != nil }
        guard let oldVTT = records.first?.transcriptKey else { return }
        let newVTT = TranscriptEligibility.transcriptKey(forFileKey: newKey)
        guard (try? await provider.move(from: oldVTT, to: newVTT)) != nil else { return }
        for record in records { record.transcriptKey = newVTT }
        repository.save()
    }
}
