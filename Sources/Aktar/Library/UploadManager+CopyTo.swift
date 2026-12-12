import Foundation
import OSLog

private let copyLog = Logger(subsystem: "com.getaktar.mac", category: "CopyTo")

/// Copy to another destination (the Library's Board, dragging a card onto
/// another destination's column) and Move to another destination (the
/// Storage map's "Free up" card).
///
/// Each upload's file is read back through its destination (a custom
/// uploader's through its public link) into a folder of its own in
/// `TempFiles.copies`, then uploaded to the other destination like any
/// file: it gets that destination's key, link, share page and copies, and
/// a new history entry. A move then deletes the original once its new
/// upload is done (`UploadInput.movingFrom`), through the destination's
/// trash where that's on; a failed or cancelled upload leaves the original
/// where it was. Links change either way.
extension UploadManager {
    /// Files bigger than this aren't read back for a copy.
    nonisolated static let copyLimit: Int64 = 8 * 1024 * 1024 * 1024

    /// Reads `record`'s file back and queues it to `destination`; with
    /// `moving`, the original goes once the new upload is done.
    func copy(_ record: UploadRecord, to destination: DestinationConfig, moving: Bool) async throws {
        let file = try await readBack(record)
        var input = UploadInput(fileURL: file, originalFilename: record.localFilename, source: .filePicker)
        // It went up once already; it isn't checked again.
        input.skipsSensitiveCheck = true
        if moving { input.movingFrom = record.id }
        upload([input], to: destination)
    }

    /// The upload's file, exactly the bytes that went up, in a folder of
    /// its own (deleted with the new upload, or at the next launch).
    private func readBack(_ record: UploadRecord) async throws -> URL {
        guard let destination = destinationStore.destination(for: record) else {
            throw StorageError.unknown(String(localized: "This upload\u{2019}s destination was removed."))
        }
        let folder = try TempFiles.newFolder(in: TempFiles.copies)
        do {
            guard let target = TempFiles.fileURL(named: record.localFilename, in: folder) else {
                throw StorageError.unknown(String(localized: "The file isn\u{2019}t there any more."))
            }
            if destination.capabilities.keys {
                let provider = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
                guard try await provider.download(key: record.objectKey, to: target, maxBytes: Self.copyLimit) else {
                    throw StorageError.unknown(String(localized: "The file isn\u{2019}t there any more."))
                }
            } else {
                try await Self.fetch(record.publicURL, to: target)
            }
            return target
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// A custom uploader's file, through its public link.
    private static func fetch(_ url: URL?, to target: URL) async throws {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw StorageError.unknown(String(localized: "There\u{2019}s no link to fetch these files from."))
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        let (temp, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw StorageError.unknown(http.statusCode == 404
                ? String(localized: "The file isn\u{2019}t there any more.")
                : String(localized: "The download failed (HTTP \(http.statusCode))."))
        }
        let size = Int64((try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard size <= copyLimit else { throw StorageError.unknown(String(localized: "This file is too large to copy (over 8 GB).")) }
        try FileManager.default.moveItem(at: temp, to: target)
    }

    /// A moved file is in its new place: the history entry it came from
    /// goes, with its file (to the trash where that's on). A failure is
    /// only logged; the original then stays where it was.
    func deleteMovedOriginal(of job: UploadJob, newRecordID: UUID) {
        guard let originalID = job.input.movingFrom, originalID != newRecordID,
              let original = repository.record(id: originalID) else { return }
        Task { @MainActor [weak self] in
            do {
                try await self?.deleteRemote(original, toTrash: true)
            } catch {
                copyLog.warning("Could not delete the moved file's original: \(BulkReport.shortReason(error), privacy: .public)")
            }
        }
    }
}
