import Foundation
import SwiftData

@Model
final class UploadRecord: Identifiable {
    @Attribute(.unique) var id: UUID
    var localFilename: String
    var objectKey: String
    var publicURLString: String
    var destinationID: UUID
    var destinationName: String
    var mimeType: String
    var byteSize: Int
    var createdAt: Date
    var remoteDeletedAt: Date?
    /// When an expiring upload is due to be deleted; nil for a normal one.
    var expiresAt: Date?
    /// SHA-256 (lowercase hex) of the bytes that were uploaded, for
    /// reusing this upload's link when the same file comes up again. Nil
    /// for uploads from before it was recorded, or when it wasn't needed.
    var contentHash: String?
    /// The watched folder this file was picked up from, and its name at the
    /// time; nil for everything uploaded by hand.
    var watchedFolderID: UUID?
    var watchedFolderName: String?
    /// When a new file was last written over this upload at its key (Replace
    /// File); nil when it never was. `createdAt` stays the first upload.
    var replacedAt: Date?
    /// The key of the share page (or gallery) this upload's link opens; nil
    /// for an upload without one (docs/share-pages.md). Several records
    /// share a gallery's key.
    var sharePageKey: String?
    /// True while the owner closed the page's link (Close Link): the page
    /// key holds a "closed" page and the real one waits at
    /// `<sharePageKey>.closed`. Nil (never closed) reads as false.
    var sharePageClosed: Bool?
    /// While the upload is in the bucket's trash (docs/trash.md): when it
    /// was deleted and where the file is now. Hidden from the Library and
    /// the local API until it's restored; nil otherwise.
    var trashedAt: Date?
    var trashKey: String?
    /// An encrypted upload's key, base64url of the 32 raw (or password
    /// derived) bytes, so Replace File keeps the link working.
    var encryptionKey: String?
    /// A password-encrypted upload's salt, hex; nil when the key is in the
    /// link.
    var encryptionSalt: String?
    /// The file request this upload came in through, and its title then.
    var requestID: String?
    var requestTitle: String?
    /// The message its sender wrote on the request page.
    var requestNote: String?
    /// A custom uploader's deletion link (docs/custom-uploaders.md,
    /// "Deleting"): a secret, never logged or shown.
    var deletionURL: String?
    /// A custom uploader's own thumbnail of the file.
    var thumbnailURL: String?
    /// What the service answered that deleting needs (docs/more-destinations.md,
    /// "Shared changes"): see `UploadRemote`. Kept as three columns so the
    /// store gains them without a migration step; nil on older records.
    var remoteID: String?
    var remoteLinkID: String?
    var remoteCreated: Bool?
    /// Where an imported record came from: "sharex" for ShareX's history
    /// (docs/sharex-import.md, "History"); "shareOnce" for a text shared
    /// with Share Text Once (`ShareOnce.source`), which isn't an upload of a
    /// file; nil for Aktar's own uploads.
    var importSource: String?
    /// Library (docs/library.md, part 1): when it was starred (nil = not
    /// starred) and its note, each with the time it last changed, which a
    /// later history sync merges per field (last writer wins). Nil for
    /// records from before.
    var starredAt: Date?
    var starUpdatedAt: Date?
    var note: String?
    var noteUpdatedAt: Date?
    /// Delete After in app mode (part 3.6): Aktar deletes the file itself at
    /// `expiresAt`, whatever the destination's rules are. Nil reads as false.
    var expiryByApp: Bool?
    /// History sync (docs/history-sync.md, `file.v`): the id of the device
    /// that made the upload. Nil until sync first sees the record (then this
    /// Mac's own id).
    var origin: String?
    /// docs/mirror-destinations.md: the copies on the destination's mirrors
    /// as a JSON array of `MirrorCopy` (one column, so the store gains it
    /// without a migration step), and the name of the destination whose
    /// failed upload this one took over. Nil when there are none.
    var mirrorCopiesJSON: String?
    var fallbackFrom: String?
    /// docs/capture-editor.md: the capture in this Mac's captures folder
    /// the upload was made from (Edit Again), as a UUID string. History
    /// Sync carries it; another device without the folder hides Edit Again.
    var captureId: String?
    /// docs/local-transcripts.md: the key of the upload's WebVTT captions
    /// (`<objectKey>.vtt`, next to the file) and their language (BCP 47).
    /// Nil when it has none.
    var transcriptKey: String?
    var transcriptLang: String?
    /// docs/aktar-edge.md, E2: uploaded with a download limit of this many
    /// downloads (its key is under `aktar-limited/`); nil for a normal
    /// upload. On this Mac only.
    var edgeLimit: Int?
    /// docs/share-pages.md, "When a file of a gallery is deleted": the
    /// galleries that list the upload besides the one its link opens, and
    /// while it's in the trash its place in each, as a JSON array of
    /// `GalleryPlace`. On this Mac only.
    var galleryPlacesJSON: String?

    var isStarred: Bool { starredAt != nil }

    /// When the bytes in the bucket were written: the last replace, or the
    /// upload. What's compared with the object's date to tell whether the
    /// object is still this upload.
    var writtenAt: Date { replacedAt ?? createdAt }

    init(
        id: UUID = UUID(),
        localFilename: String,
        objectKey: String,
        publicURLString: String,
        destinationID: UUID,
        destinationName: String,
        mimeType: String,
        byteSize: Int,
        createdAt: Date = .now,
        expiresAt: Date? = nil,
        contentHash: String? = nil,
        watchedFolderID: UUID? = nil,
        watchedFolderName: String? = nil
    ) {
        self.id = id
        self.localFilename = localFilename
        self.objectKey = objectKey
        self.publicURLString = publicURLString
        self.destinationID = destinationID
        self.destinationName = destinationName
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.contentHash = contentHash
        self.watchedFolderID = watchedFolderID
        self.watchedFolderName = watchedFolderName
    }

    /// "Watched: Screenshots" for an upload from a watched folder,
    /// "Request: Logs" for one sent through a file request, "ShareX" for
    /// one imported from ShareX's history, "Share Once" for a text shared
    /// once.
    var sourceLabel: String? {
        if requestID != nil { return FileRequests.sourceLabel(title: requestTitle ?? "") }
        if importSource == "sharex" { return "ShareX" }
        if importSource == ShareOnce.source { return String(localized: "Share Once") }
        return watchedFolderName.map { String(localized: "Watched: \($0)") }
    }

    var isEncrypted: Bool { encryptionKey != nil }

    var mirrorCopies: [MirrorCopy] {
        get { MirrorCopy.decodeList(mirrorCopiesJSON) }
        set { mirrorCopiesJSON = MirrorCopy.encodeList(newValue) }
    }

    /// The service's ids for this upload, or nil when it kept none.
    var remote: UploadRemote? {
        get {
            let remote = UploadRemote(id: remoteID, linkId: remoteLinkID, created: remoteCreated)
            return remote.isEmpty ? nil : remote
        }
        set {
            remoteID = newValue?.id
            remoteLinkID = newValue?.linkId
            remoteCreated = newValue?.created
        }
    }

    /// The share page's (or gallery's) own address, without a fragment.
    var sharePageURL: URL? {
        guard let sharePageKey else { return nil }
        return SharePages.pageURL(fileURL: publicURL?.absoluteString ?? publicURLString, fileKey: objectKey, pageKey: sharePageKey)
    }

    /// The fragment an encrypted upload's link carries, `k=<key>`; nil for
    /// a password, which the link never carries.
    var encryptionFragment: String? {
        guard let encryptionKey, encryptionSalt == nil else { return nil }
        return "k=" + encryptionKey
    }

    /// What copying the upload gives: its page (with the key of an
    /// encrypted one), or the file itself.
    var shareURL: URL? {
        guard let page = sharePageURL else { return publicURL }
        return Self.appendingFragment(encryptionFragment, to: page)
    }

    var shareURLString: String { shareURL?.absoluteString ?? publicURLString }

    /// `url` with `#fragment`; the short link of an encrypted upload is
    /// made without it and gets it back here.
    static func appendingFragment(_ fragment: String?, to url: URL) -> URL {
        guard let fragment, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = fragment
        return components.url ?? url
    }

    /// Some destinations were saved with a schemeless base URL (e.g.
    /// "img.example.com") before URLs were normalized at resolve time;
    /// treat those as HTTPS rather than failing to load entirely.
    var publicURL: URL? {
        if let url = URL(string: publicURLString), url.scheme != nil { return url }
        return URL(string: "https://\(publicURLString)")
    }
}

/// The history entries other code asks for by what they point at. Entries
/// in the trash are left out unless it says so.
extension ModelContext {
    /// How many ids one fetch asks for (`uploads(ids:)`).
    static let idsPerFetch = 500

    func upload(id: UUID) -> UploadRecord? {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.id == id })
        return try? fetch(descriptor).first
    }

    /// The uploads with these ids, in this order; ones that are gone are
    /// left out. One at a time takes seconds for a few thousand.
    func uploads(ids: [UUID]) -> [UploadRecord] {
        guard ids.count > 1 else { return ids.compactMap(upload(id:)) }
        var found: [UUID: UploadRecord] = [:]
        for chunk in ids.chunked(by: Self.idsPerFetch) {
            let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { chunk.contains($0.id) })
            for record in (try? fetch(descriptor)) ?? [] { found[record.id] = record }
        }
        return ids.compactMap { found[$0] }
    }

    /// Whose link opens the page at `key` (one, or every file of a gallery).
    func uploads(sharePageKey key: String, destinationID: UUID) -> [UploadRecord] {
        let pageKey: String? = key
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.sharePageKey == pageKey && $0.destinationID == destinationID && $0.trashedAt == nil }
        )
        return (try? fetch(descriptor)) ?? []
    }

    /// Whether an earlier upload to the destination may be a file of
    /// `byteSize`, as far as its size says: the size in history is that of
    /// the bytes its hash is of. One without a size may be, and so may
    /// anything when the history can't be read.
    func mayHaveUploaded(byteSize: Int64, destinationID: UUID) -> Bool {
        let size = Int(byteSize)
        // Two short predicates and the rest here: CI's Xcode 26.3 can't
        // type-check all of it in one.
        let sameSize = #Predicate<UploadRecord> { record in
            record.destinationID == destinationID && record.byteSize == size && record.contentHash != nil
        }
        let noSize = #Predicate<UploadRecord> { record in
            record.destinationID == destinationID && record.byteSize <= 0 && record.contentHash != nil
        }
        for predicate in [sameSize, noSize] {
            guard let found = try? fetch(FetchDescriptor<UploadRecord>(predicate: predicate)) else { return true }
            if found.contains(where: { $0.remoteDeletedAt == nil && $0.trashedAt == nil }) { return true }
        }
        return false
    }

    /// Of the object at `key`.
    func uploads(key: String, destinationID: UUID) -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.objectKey == key && $0.destinationID == destinationID && $0.trashedAt == nil }
        )
        return (try? fetch(descriptor)) ?? []
    }

    /// Of the object at `key` on the storage that `isThere` tells by a
    /// destination's id. One that came by history sync keeps the id its own
    /// device has for that storage (docs/history-sync.md, "Destination
    /// references"), so asking for this Mac's id alone misses it.
    func uploads(key: String, where isThere: (UUID) -> Bool) -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.objectKey == key && $0.trashedAt == nil })
        return ((try? fetch(descriptor)) ?? []).filter { isThere($0.destinationID) }
    }

    /// In the trash of the storage that `isThere` tells, as above.
    func trashedUploads(where isThere: (UUID) -> Bool) -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.trashedAt != nil })
        return ((try? fetch(descriptor)) ?? []).filter { isThere($0.destinationID) }
    }
}

extension Array {
    /// The elements in order, `size` at a time.
    func chunked(by size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
