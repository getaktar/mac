import Foundation
import Observation

enum UploadJobState: Equatable {
    case waiting
    case uploading(progress: Double)
    case succeeded(publicURLString: String)
    case failed(String)
    /// Failed for want of a connection; tried again when the network comes
    /// back, and every so often until then (see `UploadManager.retryOffline`).
    case offline(String)
    case cancelled
}

private extension UploadJobState {
    var phase: UploadJob.Phase {
        switch self {
        case .waiting: return .waiting
        case .uploading: return .uploading
        case .succeeded: return .succeeded
        case .failed: return .failed
        case .offline: return .offline
        case .cancelled: return .cancelled
        }
    }
}

@Observable
final class UploadJob: Identifiable {
    let id: UUID
    let input: UploadInput
    /// The destination as it was set up when the job was made; Retry
    /// takes it as it is now (`UploadManager.refreshDestination`).
    var destination: DestinationConfig
    /// Days until the upload is deleted, or nil to keep it. A fallback try
    /// keeps it only where the fallback has the rule for it.
    var expiryDays: Int?
    var state: UploadJobState = .waiting {
        didSet { if phase != state.phase { phase = state.phase } }
    }
    /// `state` without its progress. What follows this is only told when
    /// the upload starts, ends or waits, not several times a second.
    private(set) var phase = Phase.waiting
    var task: Task<Void, Never>?
    /// Continuing a multipart upload started earlier, rather than from
    /// the start.
    var resuming = false
    /// Finished by reusing the link of the same file uploaded before.
    var reused = false
    /// The multipart upload this job is sending, kept after a failure so
    /// Retry continues it and Cancel can abort it.
    var multipartSession: MultipartSession?
    /// SHA-256 of the file as it is on disk, when the upload hashed the
    /// original bytes (for a watched folder's ledger).
    var originalContentHash: String?
    /// The history entry the job made or updated (or reused), once it
    /// has succeeded.
    var recordID: UUID?
    /// Why its short link couldn't be made (the original link was copied
    /// instead), for whoever waits for the upload.
    var shortLinkError: String?

    /// The upload (one drop, paste, capture...) this job is part of, for
    /// Undo and Upload and Paste; nil for a watched folder's files.
    var actionID: UUID?
    /// The link copied before the upload finished; see `EarlyLink`.
    var earlyLink: EarlyLink?
    /// The early link was dropped because the destination changed: the
    /// next link copied says so.
    var linkChangedWithDestination = false
    /// Kept in `UploadOutbox`, so it goes on after a restart.
    var isInOutbox = false
    /// A copied link's file, once downloaded (`input.remote`).
    var downloaded: RemoteDownloader.Result?
    /// Downloading `input.remote` right now.
    var isDownloading = false
    /// When the first try started.
    var firstAttemptAt: Date?
    /// Tries made while offline, for the wait before the next.
    var offlineRetries = 0
    var nextRetryAt: Date?
    /// Someone (the local API, a Shortcuts action) waits for the outcome:
    /// a failure is reported to them instead of waiting for the network.
    var isWaitedFor = false
    /// The password typed for an encrypted upload, until its key is made.
    var password: String?
    /// An encrypted upload's key, kept for its retries.
    var encryptionKeys: ShareEncryption.KeyMaterial?
    /// Set while the destination's fallback is trying the upload after it
    /// failed at `primary` (docs/mirror-destinations.md).
    var fallbackTry: FallbackTry?
    /// A long private link (docs/aktar-edge.md, E3) copied for this upload,
    /// listed under its record once that exists.
    var edgeLongLink: EdgeLinkEntry?

    enum Phase {
        case waiting, uploading, succeeded, failed, offline, cancelled
    }

    struct FallbackTry {
        /// The destination the upload was meant for, as it was then.
        let primary: DestinationConfig
        let primaryError: String
        /// The link copied early for the primary: the fallback's link
        /// takes its place only while the clipboard still holds it.
        let earlyCopiedText: String?
    }

    /// The file's size on disk, read once (the panel's "12.4 of 29.6 MB").
    @ObservationIgnored private var cachedSize: Int64??
    var fileSize: Int64? {
        if let cachedSize { return cachedSize }
        let size = (try? input.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        cachedSize = .some(size)
        return size
    }

    /// Waiting or uploading: its file is still needed.
    var isActive: Bool {
        switch phase {
        case .waiting, .uploading: return true
        case .succeeded, .failed, .offline, .cancelled: return false
        }
    }

    /// Not finished yet: going, waiting to go, or waiting for the network.
    var isPending: Bool {
        switch phase {
        case .waiting, .uploading, .offline: return true
        case .succeeded, .failed, .cancelled: return false
        }
    }

    /// The name the upload goes by: a downloaded file's own, unless the
    /// upload was renamed (then with the download's extension when the new
    /// name has none).
    var displayName: String {
        guard let downloaded, let remote = input.remote else { return input.originalFilename }
        if remote.suggestedName == input.originalFilename { return downloaded.filename }
        let ext = (downloaded.filename as NSString).pathExtension
        guard (input.originalFilename as NSString).pathExtension.isEmpty, !ext.isEmpty else { return input.originalFilename }
        return input.originalFilename + "." + ext
    }

    init(id: UUID = UUID(), input: UploadInput, destination: DestinationConfig, expiryDays: Int? = nil) {
        self.id = id
        self.input = input
        self.destination = destination
        self.expiryDays = expiryDays
    }
}
