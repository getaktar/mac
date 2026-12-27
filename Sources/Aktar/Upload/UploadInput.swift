import Foundation

enum UploadSource {
    case finder
    case clipboard
    case dragDrop
    case filePicker
    case finderExtension
    /// Picked up from a watched folder, by its ID.
    case watchedFolder(UUID)
    /// A screenshot taken with Capture.
    case capture
    /// An upload whose link was copied before it finished, continued at
    /// launch; see `UploadOutbox`.
    case outbox
}

struct UploadInput: Sendable {
    let fileURL: URL
    var originalFilename: String
    let source: UploadSource
    /// Uploads to exactly this key instead of one generated from the
    /// destination's object path template (used by the bucket browser).
    var objectKey: String? = nil
    /// A file from a folder uploaded with its structure: its key, under the
    /// folder's own prefix. Unlike `objectKey`, "Delete after" still applies.
    var folderKey: String? = nil
    /// A file of a folder kept with its structure: its path in the folder,
    /// so a mirror can keep the structure under its own prefix.
    var folderPath: String? = nil
    /// The folder upload this file belongs to, so the links are copied
    /// together once the last one is done.
    var group: UploadGroup? = nil
    /// A file from a watched folder: where it came from and that folder's
    /// rules. Its uploads skip the usual clipboard copy, notification and
    /// closing the panel; the folder decides those.
    var watch: WatchUploadContext? = nil
    /// A folder always goes up as one ZIP, whatever the destination does
    /// with folders (one request of the local API, one Shortcuts action).
    var asZip = false
    /// Writes over an existing upload or object at `objectKey`, so its link
    /// keeps working; see `UploadManager.replace`.
    var replacing: ReplaceTarget? = nil
    /// Overrides the destination's Short Links for this upload (the local
    /// API's `short=1` / `short=0`): true makes one whatever the length,
    /// false makes none. Nil follows the destination.
    var shortLink: Bool? = nil
    /// Which link is copied for this upload instead of the destination's
    /// (Shift held while dropping, pasting or choosing files); nil follows
    /// the destination.
    var copiedLink: CopiedLink? = nil
    /// A link copied to the clipboard: the file is downloaded from it when
    /// the upload starts, into `fileURL`'s folder (`fileURL` itself is only
    /// a placeholder until then).
    var remote: RemoteSource? = nil
    /// A file sent through a file request: collected into history without
    /// a copied link, a notification or a share page.
    var request: RequestUploadContext? = nil
    /// Nobody is there to answer a prompt (the local API, Shortcuts):
    /// a password destination encrypts with the key in the link instead,
    /// and no share page is written.
    var isUnattended = false
    /// A capture from Aktar's own overlay or editor: its folder in the
    /// captures folder, kept on the record for Edit Again
    /// (docs/capture-editor.md).
    var captureID: UUID? = nil
    /// Already checked for sensitive info, or reviewed in the editor after
    /// the check (docs/capture-editor.md, "Sensitive info"): not asked again.
    var skipsSensitiveCheck = false
    /// A folder's files left out after the sensitive info check's **Leave
    /// Out These Files** (docs/checks-and-extras.md, part 1), by their
    /// path inside the folder.
    var leftOutPaths: Set<String> = []
    /// A screen recording's parts sent while it ran
    /// (docs/screen-recording.md, part 2): the job continues this session.
    var multipartSession: MultipartSession? = nil
    /// Move to another destination (the Storage map's Move to): the
    /// history entry this file was read back from, deleted once this
    /// upload is done. A failed or cancelled upload leaves it alone.
    var movingFrom: UUID? = nil
    /// Upload with a Download Limit (docs/aktar-edge.md, E2): `objectKey`
    /// is a new limited key and the Worker is told this many downloads
    /// before the link is copied. No share page, short link, early link,
    /// mirror or fallback.
    var edgeLimit: Int? = nil
    /// A file imported from another service (docs/aktar-edge.md, N4): like
    /// a file request's, it only goes into history (no copied link,
    /// notification, short link, share page or Delete After), with the
    /// service's date as the record's.
    var imported: ImportedUpload? = nil
    /// Written in New Note (docs/share-pages.md, part 9): gets a share page
    /// whatever the destination's Share Page says, when it can hold one.
    var isNote = false

    /// Collected rather than shared: a file request's file, or one
    /// imported from another service. Nothing is copied or announced.
    var isCollected: Bool { request != nil || imported != nil }

    /// The same upload with another file (a blurred or masked copy).
    func withFile(_ url: URL, filename: String) -> UploadInput {
        var copy = UploadInput(fileURL: url, originalFilename: filename, source: source)
        copy.objectKey = objectKey
        copy.folderKey = folderKey
        copy.folderPath = folderPath
        copy.group = group
        copy.watch = watch
        copy.asZip = asZip
        copy.replacing = replacing
        copy.shortLink = shortLink
        copy.copiedLink = copiedLink
        copy.remote = remote
        copy.request = request
        copy.isUnattended = isUnattended
        copy.captureID = captureID
        copy.skipsSensitiveCheck = skipsSensitiveCheck
        copy.movingFrom = movingFrom
        copy.edgeLimit = edgeLimit
        copy.imported = imported
        copy.isNote = isNote
        return copy
    }
}

struct RequestUploadContext: Sendable, Hashable {
    let id: String
    let title: String
    /// The sender's message, if they wrote one.
    var note: String? = nil
}

/// Where an imported file came from (docs/aktar-edge.md, N4).
struct ImportedUpload: Sendable, Hashable {
    /// The service's `createdAt`, the history record's date.
    let createdAt: Date
    /// "zipline", "chibisafe" or "xbackbone".
    let source: String
}

/// What a replace writes over: the history entry it updates, if there's
/// one (a bucket object can have none).
struct ReplaceTarget: Sendable, Hashable {
    let recordID: UUID?
}

struct WatchUploadContext: Sendable {
    /// The watcher's ID for this upload; see `WatchUploading`.
    let requestID: UUID
    let folderID: UUID
    let folderName: String
    /// The folder's own Object Path, or nil for the destination's.
    let pathTemplate: String?
    /// {subpath}: the subfolders the file is in, when the folder keeps its
    /// structure.
    let subpath: String
    let keepStructure: Bool
    /// The file's SHA-256 when the watcher already read it; the upload
    /// doesn't read the file for it again.
    var sha256: String? = nil
    /// The folder reacts to changes: the upload hashes the file in the pass
    /// it makes anyway, for the ledger.
    var wantsContentHash = false
    /// The inode the watcher checked. Something else at the path since (a
    /// symlink swapped in, say) isn't read.
    var fileID: UInt64? = nil

    /// Whether the file at `url` is still the regular file the watcher
    /// checked, not a link or another file put in its place.
    func isStillWatchedFile(at url: URL) -> Bool {
        guard let fileID else { return true }
        guard let facts = FileInspector.facts(at: url) else { return false }
        return facts.isRegularFile && !facts.isSymlink && facts.fileID == fileID
    }
}

/// A watched folder's file was replaced between the check and the upload;
/// it's checked again on the next try.
struct WatchedFileChangedError: Error, LocalizedError {
    var errorDescription: String? {
        String(localized: "The file changed before it could be uploaded. Aktar will try again.")
    }
}

struct UploadGroup: Sendable, Hashable {
    let id: UUID
    let name: String
    let index: Int
    let count: Int
    /// Files of one drop that "Use for" sent to different destinations,
    /// rather than the files of a folder: their links are still copied
    /// together, and each can reuse an earlier upload's link.
    var isDrop = false
    /// The files get one gallery page and one link instead of a link each
    /// (docs/share-pages.md, part 2).
    var isGallery = false
    /// A step capture's guide (docs/capture-editor.md, "Step capture"):
    /// the gallery gets its title, numbers and captions.
    var steps: StepsGuide? = nil
}
