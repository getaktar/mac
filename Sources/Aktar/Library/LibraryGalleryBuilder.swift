import Foundation

/// Share as Gallery from uploads that already exist (docs/library.md, 3.4):
/// one gallery page (share-pages.md part 2: the same frozen template, writer
/// and data version 1) with `files[]` built exactly as `finishGallery`
/// builds them. Records aren't changed.
enum LibraryGalleryBuilder {
    /// One file of the gallery.
    struct Member: Sendable {
        var id: UUID
        var name: String
        var size: Int64
        var mimeType: String
        /// Nil when the upload's destination is gone (left out earlier).
        var destination: BulkDestination?
        var objectKey: String
        /// The link history keeps.
        var publicURL: String
        /// A custom uploader's own thumbnail.
        var thumbnailURL: String?
        var expiresAt: Date?
    }

    /// `galleries/<22-char code>.gallery.html` at the host's root, or under
    /// `tmp/{N}d/` with Delete after. Not next to a file: the files may be
    /// on several destinations.
    static func pageKey(code: String = ShortCode.make(length: 22), deleteAfterDays: Int?) -> String {
        UploadExpiry.key("galleries/" + code + ".gallery.html", days: deleteAfterDays.flatMap { $0 > 0 ? $0 : nil })
    }

    /// "<first> +N"
    static func title(_ members: [Member]) -> String {
        guard let first = members.first else { return "" }
        return members.count == 1 ? first.name : "\(first.name) +\(members.count - 1)"
    }

    /// Whether the member's link is made from its key (`link(toKey:)`, public
    /// or presigned), or is the one history keeps (a custom uploader's, a
    /// share link).
    static func usesKeyLink(_ member: Member) -> Bool {
        guard let destination = member.destination else { return false }
        return destination.capabilities.keys && destination.capabilities.keyLinks
    }

    /// The page's files in list order, and the dates that bound its
    /// `expires` (the files' own expiry and their links' signatures).
    /// `keyLink` signs or resolves a keyed member's link; `bucketThumbnail`
    /// gives its bucket thumbnail's link when it has one.
    @MainActor
    static func files(
        _ members: [Member],
        keyLink: @MainActor (Member) async throws -> (URL, Date?),
        bucketThumbnail: @MainActor (Member) async -> URL?
    ) async throws -> (files: [SharePage.File], expiries: [Date?]) {
        var files: [SharePage.File] = []
        var expiries: [Date?] = []
        for member in members {
            let url: String
            let thumb: String?
            if usesKeyLink(member) {
                let (link, signedUntil) = try await keyLink(member)
                url = link.absoluteString
                thumb = await bucketThumbnail(member)?.absoluteString
                expiries.append(signedUntil)
            } else {
                url = member.publicURL
                thumb = member.thumbnailURL
            }
            let type = SharePages.bareType(member.mimeType)
            files.append(SharePage.File(
                name: member.name, url: url, size: member.size, type: type, thumb: thumb,
                ogImage: SharePages.ogImage(type: type, size: member.size, url: url, thumb: thumb)
            ))
            expiries.append(member.expiresAt)
        }
        return (files, expiries)
    }
}
