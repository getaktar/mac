import Foundation

/// Aktar's own folders in the app's temporary directory. Each job or
/// request works in a folder of its own (a UUID) inside one of these, and
/// removes it when done; whatever a crash or a quit left behind goes at
/// the next launch.
enum TempFiles {
    static let clipboard = "AktarClipboard"
    static let localAPI = "AktarLocalAPI"
    static let zip = "AktarZip"
    static let processing = "AktarProcessing"
    static let metadata = "AktarMetadata"
    /// Files downloaded from a bucket to make their thumbnails.
    static let thumbnails = "AktarThumbnails"
    /// Files handed over by a Shortcuts action.
    static let intents = "AktarIntents"
    /// Encrypted copies of files on their way up.
    static let encrypting = "AktarEncrypting"
    /// Files collected from file requests, until they're in history.
    static let requests = "AktarRequests"
    /// Uploads read back for a copy or move to another destination.
    static let copies = "AktarCopies"

    private static let owned = [clipboard, localAPI, zip, processing, metadata, thumbnails, intents, encrypting, requests, copies]

    static func folder(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    }

    /// A new, empty folder of its own inside `name`.
    static func newFolder(in name: String) throws -> URL {
        let directory = folder(name).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Where a file whose name comes from elsewhere (a Shortcuts action's
    /// file) is written inside `folder`: one safe path segment, so a name
    /// such as "../../x" can't put it anywhere else. Nil when it would still
    /// end up outside `folder`.
    static func fileURL(named name: String, in folder: URL) -> URL? {
        let safe = ObjectKeyGenerator.sanitizedFilename((name as NSString).lastPathComponent)
        let url = folder.appendingPathComponent(safe)
        guard url.standardizedFileURL.path.hasPrefix(folder.standardizedFileURL.path + "/") else { return nil }
        return url
    }

    /// Empties Aktar's temporary folders. Only called at launch, before any
    /// upload or request could be using them.
    static func purgeAtLaunch() {
        let manager = FileManager.default
        for name in owned {
            try? manager.removeItem(at: folder(name))
        }
        // Clipboard images of versions before 0.13 sat at the top level.
        let leftovers = (try? manager.contentsOfDirectory(atPath: manager.temporaryDirectory.path)) ?? []
        for name in leftovers where name.hasPrefix("clipboard-") && name.hasSuffix(".png") {
            try? manager.removeItem(at: manager.temporaryDirectory.appendingPathComponent(name))
        }
    }

    /// Deletes the file Aktar made for an upload (a clipboard image, a file
    /// collected from a request, one read back for a copy) along with its folder. Any other file is
    /// left alone.
    static func removeIfOwned(_ url: URL) {
        let path = url.standardizedFileURL.path
        for name in [clipboard, requests, copies] {
            let root = folder(name).standardizedFileURL.path + "/"
            guard path.hasPrefix(root) else { continue }
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return
        }
    }
}
