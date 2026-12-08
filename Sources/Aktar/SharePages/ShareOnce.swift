import Foundation

/// Share Text Once (docs/share-pages.md, part 7, "Share Once"): a text
/// encrypted like an encrypted link, behind a page that shows it once and
/// then deletes itself and the file with presigned DELETEs.
enum ShareOnce {
    /// 1 hour, 1 day, 7 days: presigned URLs last at most 7 days.
    static let durations: [TimeInterval] = [3600, 86_400, 7 * 86_400]
    static let defaultDuration: TimeInterval = 86_400

    /// The encrypted file's metadata name and type.
    static let filename = "message.txt"
    static let contentType = "text/plain; charset=utf-8"

    /// The page shows decrypted text up to 1 MB as text (above that it
    /// offers a download), so a message stays below it.
    static let maxTextBytes = 1_000_000

    /// Pages and files are sent with this, so no cache in front of the
    /// bucket can serve them after they're burned.
    static let cacheControl = "no-store"

    /// `UploadRecord.importSource` of a Share Once record; its source in
    /// history is "Share Once".
    static let source = "shareOnce"

    /// Delete after for the lifecycle prefix: the chosen time rounded up to
    /// whole days (an hour goes under `tmp/1d/`). The page's `expires`
    /// stays exact.
    static func lifecycleDays(forSeconds seconds: TimeInterval) -> Int {
        max(1, Int((seconds / 86_400).rounded(.up)))
    }

    /// The metadata sealed with the text (record 0).
    static func metadata(textBytes: Int) -> ShareEncryption.Metadata {
        ShareEncryption.Metadata(name: filename, type: contentType, size: Int64(textBytes))
    }

    /// The page: kind `encrypted` with the key in the link, an exact
    /// `expires`, and `burn.delete` with the file's and the page's DELETEs.
    static func page(lang: String, created: Date, expires: Date, fileURL: String, encryptedSize: Int64, deleteURLs: [String]) -> SharePage {
        var page = SharePage(
            kind: .encrypted, lang: lang, created: created, expires: expires,
            encrypted: .init(url: fileURL, size: encryptedSize, password: false)
        )
        page.burn = deleteURLs
        return page
    }

    /// The bucket's CORS rule only matters when the page and the DELETEs
    /// (sent to the S3 endpoint) are on different origins.
    static func needsCORS(pageOrigin: String?, deleteOrigin: String?) -> Bool {
        guard let pageOrigin, let deleteOrigin else { return false }
        return pageOrigin != deleteOrigin
    }

    static func durationLabel(_ seconds: TimeInterval) -> String {
        FileRequests.durationLabel(seconds)
    }
}
