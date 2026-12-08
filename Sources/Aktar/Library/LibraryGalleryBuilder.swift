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
        /// Its captions (docs/local-transcripts.md): the .vtt's key and
        /// language, nil when it has none.
        var transcriptKey: String? = nil
        var transcriptLang: String? = nil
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
        bucketThumbnail: @MainActor (Member) async -> URL?,
        captionLink: @MainActor (Member) async -> URL? = { _ in nil }
    ) async throws -> (files: [SharePage.File], expiries: [Date?]) {
        var files: [SharePage.File] = []
        var expiries: [Date?] = []
        for member in members {
            let url: String
            let thumb: String?
            var captions: [SharePage.Caption]?
            if usesKeyLink(member) {
                let (link, signedUntil) = try await keyLink(member)
                url = link.absoluteString
                thumb = await bucketThumbnail(member)?.absoluteString
                expiries.append(signedUntil)
                if member.transcriptKey != nil, let vtt = await captionLink(member) {
                    captions = [SharePage.Caption(url: vtt.absoluteString, lang: member.transcriptLang,
                                                  label: member.transcriptLang.map(TranscriptLanguage.label))]
                }
            } else {
                url = member.publicURL
                thumb = member.thumbnailURL
            }
            let type = SharePages.bareType(member.mimeType)
            files.append(SharePage.File(
                name: member.name, url: url, size: member.size, type: type, thumb: thumb,
                ogImage: SharePages.ogImage(type: type, size: member.size, url: url, thumb: thumb),
                captions: captions
            ))
            expiries.append(member.expiresAt)
        }
        return (files, expiries)
    }
}

/// Edit Gallery (docs/share-pages.md, part 7, "Edit a gallery"): the order
/// of a gallery's files while it's edited, and which records it gains or
/// loses on Save. The first file is the page's og:image and first tile,
/// so it's the cover.
enum GalleryEdit {
    /// `id` moved `offset` places (-1 up, +1 down), kept inside the list.
    static func moved(_ ids: [UUID], _ id: UUID, by offset: Int) -> [UUID] {
        guard let index = ids.firstIndex(of: id) else { return ids }
        let target = min(max(index + offset, 0), ids.count - 1)
        var result = ids
        result.remove(at: index)
        result.insert(id, at: target)
        return result
    }

    /// Set as Cover: `id` first, the rest in their order.
    static func settingCover(_ ids: [UUID], _ id: UUID) -> [UUID] {
        guard ids.contains(id) else { return ids }
        return [id] + ids.filter { $0 != id }
    }

    /// Add Uploads: the new ones at the end, each once, up to `limit`.
    static func adding(_ new: [UUID], to ids: [UUID], limit: Int) -> [UUID] {
        var result = ids
        for id in new where !result.contains(id) && result.count < limit {
            result.append(id)
        }
        return result
    }

    /// What Save changes: the records that left the gallery and the ones
    /// that joined it.
    static func changes(from old: [UUID], to new: [UUID]) -> (removed: [UUID], added: [UUID]) {
        (old.filter { !new.contains($0) }, new.filter { !old.contains($0) })
    }

    /// The gallery's records in the page's order: each file link of the
    /// page (public or presigned) matched to the upload whose key it ends
    /// with. The longest key wins, so `a/b.png` isn't taken for `b.png`.
    /// Records the page doesn't list follow, in the order given.
    static func ordered(_ records: [(id: UUID, key: String)], byPageFiles urls: [String], extra: [UUID] = []) -> [UUID] {
        var result: [UUID] = []
        // Longest key first; among equal ones (the same key uploaded again)
        // the one given first, so callers pass the newest first.
        let candidates = records.enumerated()
            .map { (index: $0.offset, id: $0.element.id, path: "/" + SharePages.encodePath($0.element.key)) }
            .sorted { $0.path.count != $1.path.count ? $0.path.count > $1.path.count : $0.index < $1.index }
        for url in urls {
            guard let path = URLComponents(string: url)?.percentEncodedPath else { continue }
            if let match = candidates.first(where: { path.hasSuffix($0.path) && !result.contains($0.id) }) {
                result.append(match.id)
            }
        }
        for id in extra where !result.contains(id) { result.append(id) }
        return result
    }
}
