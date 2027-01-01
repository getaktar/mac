import Foundation

/// When an upload has to know its file's SHA-256 before it starts, and when
/// it can be read while the bytes go up.
struct HashTiming: Sendable {
    /// The path has {md5} or {sha256}.
    var inPath: Bool
    /// The watcher keeps the hash, and may move the file afterwards.
    var isWatched: Bool
    var isReplace: Bool
    /// A multipart upload is recognized by it when it's resumed.
    var isMultipart: Bool
    /// Whether the storage can be asked for an earlier file and its size.
    /// Where it can't (a custom uploader), the history alone decides.
    var canAskStorage: Bool
    /// An earlier upload there may be this very file.
    var mayBeThere: Bool

    var waits: Bool { inPath || isWatched || isReplace || isMultipart || !canAskStorage || mayBeThere }
}

/// What a file looked like at one moment: one written to since has another.
struct FileStamp: Equatable, Sendable {
    private let device: Int32
    private let inode: UInt64
    private let size: Int64
    private let modified: [Int]
    private let changed: [Int]

    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }
}

/// A file's SHA-256, read while it's uploaded.
struct ParallelHash: Sendable {
    private let url: URL
    private let before: FileStamp?
    private let task: Task<String?, Never>

    /// Made before the first byte is sent.
    init(of url: URL) {
        self.url = url
        let stamp = FileStamp(url)
        before = stamp
        task = Task.detached(priority: .utility) {
            stamp == nil ? nil : try? ContentHasher.hashes(of: url, md5: false, sha256: true).sha256
        }
    }

    /// Asked once the last byte is sent. Nil when the file was written to
    /// meanwhile: what was hashed may not be what was sent.
    func value() async -> String? {
        guard let hash = await task.value else { return nil }
        return FileStamp(url) == before ? hash : nil
    }

    func cancel() { task.cancel() }
}
