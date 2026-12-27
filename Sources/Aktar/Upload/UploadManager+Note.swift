import Foundation

/// Sharing a note (docs/share-pages.md, part 9).
extension UploadManager {
    /// The upload a draft was shared as, while its link can still be
    /// updated: in history, not encrypted, its destination still there.
    func noteRecord(of draft: NoteDraft) -> UploadRecord? {
        guard let id = draft.recordID, let record = repository.record(id: id), !record.isEncrypted,
              destinationStore.destination(for: record) != nil else { return nil }
        return record
    }

    /// Shares a note: a new upload with a share page of its own (whatever
    /// the destination's Share Page says, when it can hold pages), or, once
    /// shared, its file and page written again at the same link. The link
    /// is copied either way. Nil when the sensitive info check was
    /// answered with Cancel.
    func shareNote(_ draft: NoteDraft, to destination: DestinationConfig) async throws -> (record: UploadRecord, link: URL)? {
        let existing = noteRecord(of: draft)
        let filename = existing?.localFilename ?? draft.filename
        guard let folder = try? TempFiles.newFolder(in: TempFiles.clipboard),
              let file = TempFiles.fileURL(named: filename, in: folder) else { throw StorageError.unknown(String(localized: "The note couldn\u{2019}t be saved for its upload.")) }
        try Data(draft.text.utf8).write(to: file)
        let result: UploadWaitResult
        if let existing {
            result = await replaceAndWait(existing, with: file)
        } else {
            let input = UploadInput(fileURL: file, originalFilename: filename, source: .clipboard, isNote: true)
            guard var checked = SensitiveCheck.isEnabled ? await SensitiveCheck.review([input]).first : input else { return nil }
            checked.skipsSensitiveCheck = true
            result = await noteAndWait(checked, to: destination)
        }
        switch result {
        case .succeeded(let record, _, _):
            // The same text was already up without a page.
            if record.sharePageKey == nil, !record.isEncrypted { _ = try? await ensureSharePage(for: record) }
            guard let link = record.shareURL ?? record.publicURL else { throw StorageError.invalidPublicBaseURL }
            ClipboardService.copy(link.absoluteString)
            // Kept here too: the window may have closed meanwhile.
            var kept = NoteDraft.load()
            kept.name = record.localFilename
            kept.recordID = record.id
            kept.sharedText = draft.text
            kept.save()
            return (record, link)
        case .failed(let message): throw StorageError.unknown(message)
        case .cancelled: return nil
        }
    }

    private func noteAndWait(_ input: UploadInput, to destination: DestinationConfig) async -> UploadWaitResult {
        upload([input], to: destination)
        guard let job = jobs.first(where: { $0.input.fileURL == input.fileURL }) else {
            // A password prompt was cancelled.
            return .cancelled
        }
        job.isWaitedFor = true
        return await settle(job)
    }
}
