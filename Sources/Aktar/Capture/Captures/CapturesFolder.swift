import CoreGraphics
import Foundation
import ImageIO

/// The captures folder (docs/capture-editor.md, "Captures folder and
/// editable captures"): every capture Aktar takes, and every image opened
/// in the editor, in `Captures/<id>/` in Application Support:
///
/// - `original.png`: the untouched capture;
/// - `document.json`: the editor's document, absent until edited;
/// - `rendered.png`: what was last exported;
/// - `recording.mp4`: a screen recording (docs/screen-recording.md); its
///   `original.png` is then the first frame, for thumbnails;
/// - `edits.json` and `edited.mp4`: the trim editor's edit list and its
///   last export (docs/recording-tools.md, part 3); `rendered.png` is
///   then the export's first frame;
/// - `recording.gif`: a recording made with Format GIF (docs/recording-
///   tools.md, part 1): what goes up; the MP4 stays as its source;
/// - `thumbnail.png`: a small copy of how it looks now, made when needed.
///
/// Kept on this Mac only; the bucket only ever gets the flat image.
struct CapturesFolder: Sendable {
    static let originalName = "original.png"
    static let documentName = "document.json"
    static let renderedName = "rendered.png"
    static let recordingName = "recording.mp4"
    static let editsName = "edits.json"
    static let editedName = "edited.mp4"
    static let gifName = "recording.gif"
    static let thumbnailName = "thumbnail.png"
    /// Longest side: the quick access card, the biggest one shown.
    static let thumbnailPixels = 480

    let root: URL

    /// `Application Support/Aktar/Captures`.
    static var standard: CapturesFolder {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CapturesFolder(root: support.appendingPathComponent("Aktar/Captures", isDirectory: true))
    }

    struct Capture: Equatable, Sendable, Identifiable {
        let id: UUID
        let folder: URL
        /// When it was taken (the original's creation date).
        let createdAt: Date
        /// The newest change to any of its files.
        let changedAt: Date
        let hasDocument: Bool
        let hasRendered: Bool
        var isRecording = false
        /// A recording edited in the trim editor (`edited.mp4` exists).
        var hasEditedVideo = false
        /// Recorded as a GIF: `recording.gif` is what goes up.
        var hasGIF = false

        /// The untouched recording.
        var recordingURL: URL { folder.appendingPathComponent(CapturesFolder.recordingName) }
        var editedVideoURL: URL { folder.appendingPathComponent(CapturesFolder.editedName) }
        var editsURL: URL { folder.appendingPathComponent(CapturesFolder.editsName) }
        /// The recording as it is now: the trim editor's export, else the
        /// recording.
        var currentVideoURL: URL { hasEditedVideo ? editedVideoURL : recordingURL }
        var gifURL: URL { folder.appendingPathComponent(CapturesFolder.gifName) }
        /// What a recording's upload, Copy, Save and drag use.
        var outputURL: URL { hasGIF ? gifURL : currentVideoURL }
        var originalURL: URL { folder.appendingPathComponent(CapturesFolder.originalName) }
        var documentURL: URL { folder.appendingPathComponent(CapturesFolder.documentName) }
        var renderedURL: URL { folder.appendingPathComponent(CapturesFolder.renderedName) }
        /// What it looks like now: the last export, else the original.
        var currentImageURL: URL { hasRendered ? renderedURL : originalURL }
    }

    func folder(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func exists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: folder(for: id).appendingPathComponent(Self.originalName).path)
    }

    /// Saves a new capture's PNG; returns it.
    @discardableResult
    func add(png: Data, id: UUID = UUID()) throws -> Capture {
        let folder = folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appendingPathComponent(Self.originalName), options: .atomic)
        guard let capture = capture(id) else { throw CocoaError(.fileWriteUnknown) }
        return capture
    }

    /// A finished recording: the MP4 moved in, its first frame as the
    /// original (for thumbnails).
    @discardableResult
    func add(recording: URL, poster: Data, id: UUID) throws -> Capture {
        let folder = folder(for: id)
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(Self.recordingName)
        if recording.standardizedFileURL != target.standardizedFileURL {
            try? manager.removeItem(at: target)
            try manager.moveItem(at: recording, to: target)
        }
        try poster.write(to: folder.appendingPathComponent(Self.originalName), options: .atomic)
        guard let capture = capture(id) else { throw CocoaError(.fileWriteUnknown) }
        return capture
    }

    func capture(_ id: UUID) -> Capture? {
        let folder = folder(for: id)
        let manager = FileManager.default
        let original = folder.appendingPathComponent(Self.originalName)
        guard let attributes = try? manager.attributesOfItem(atPath: original.path) else { return nil }
        var created = (attributes[.creationDate] as? Date) ?? (attributes[.modificationDate] as? Date) ?? .distantPast
        var changed = (attributes[.modificationDate] as? Date) ?? created
        var hasDocument = false, hasRendered = false, isRecording = false, hasEdited = false, hasGIF = false
        for name in [Self.documentName, Self.renderedName, Self.recordingName, Self.editedName, Self.gifName] {
            guard let other = try? manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path) else { continue }
            switch name {
            case Self.documentName: hasDocument = true
            case Self.renderedName: hasRendered = true
            case Self.editedName: hasEdited = true
            case Self.gifName: hasGIF = true
            default: isRecording = true
            }
            if let date = other[.modificationDate] as? Date, date > changed { changed = date }
            // A recording was taken when it started (its file's creation
            // date), which also names its upload.
            if name == Self.recordingName, let started = other[.creationDate] as? Date { created = started }
        }
        return Capture(id: id, folder: folder, createdAt: created, changedAt: max(changed, created), hasDocument: hasDocument, hasRendered: hasRendered, isRecording: isRecording, hasEditedVideo: hasEdited && isRecording, hasGIF: hasGIF && isRecording)
    }

    /// Every capture, newest first.
    func all() -> [Capture] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap(UUID.init(uuidString:)).compactMap(capture).sorted { $0.createdAt > $1.createdAt }
    }

    /// The last `limit` captures, for Recent Captures. Only the newest
    /// folders are looked into: a capture is made as its folder is (a
    /// recording when it starts), never later than a moment after it.
    func recent(limit: Int = 20) -> [Capture] {
        var newest: [Capture] = []
        for (id, made) in folders() {
            if newest.count >= limit, newest[limit - 1].createdAt > made.addingTimeInterval(Self.folderMargin) { break }
            guard let capture = capture(id) else { continue }
            let index = newest.firstIndex { $0.createdAt < capture.createdAt } ?? newest.endIndex
            newest.insert(capture, at: index)
        }
        return Array(newest.prefix(limit))
    }

    /// How much later than its folder a capture's date may be.
    private static let folderMargin: TimeInterval = 60

    /// The captures' folders and when they were made, newest first, from
    /// one read of the folder.
    private func folders() -> [(id: UUID, made: Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return urls.compactMap { url in
            // No date: looked into first, so nothing is missed.
            UUID(uuidString: url.lastPathComponent).map { ($0, (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantFuture) }
        }.sorted { $0.1 > $1.1 }
    }

    // MARK: - Thumbnails

    /// The capture's small copy, longest side 480. Read from
    /// `thumbnail.png` when that's of the image as it is now (it has the
    /// same modification date); else, with `making`, made from the whole
    /// image and kept, which takes a while for a big one: not on the main
    /// thread.
    func thumbnail(_ capture: Capture, making: Bool) -> CGImage? {
        let source = capture.currentImageURL
        let url = capture.folder.appendingPathComponent(Self.thumbnailName)
        guard let changed = Self.modified(source) else { return nil }
        if let made = Self.modified(url), abs(made.timeIntervalSince(changed)) < 0.001, let image = CaptureImageIO.load(url) { return image }
        guard making, let image = CaptureImageIO.thumbnail(source, maxPixels: Self.thumbnailPixels) else { return nil }
        // Written aside, so it never carries the wrong date.
        let temporary = capture.folder.appendingPathComponent("making-\(UUID().uuidString).png")
        do {
            try CaptureImageIO.write(image, to: temporary)
            try FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: temporary.path)
            guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
        }
        return image
    }

    /// Makes the thumbnail if it's missing or of an older version.
    func makeThumbnail(_ capture: Capture) {
        guard let changed = Self.modified(capture.currentImageURL) else { return }
        let made = Self.modified(capture.folder.appendingPathComponent(Self.thumbnailName))
        if let made, abs(made.timeIntervalSince(changed)) < 0.001 { return }
        _ = thumbnail(capture, making: true)
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func document(_ id: UUID) -> CaptureDocument? {
        guard let data = try? Data(contentsOf: folder(for: id).appendingPathComponent(Self.documentName)) else { return nil }
        return try? CaptureDocument.parse(data)
    }

    /// The images of a document's `image` items (Combine,
    /// docs/checks-and-extras.md, part 4), by `src`, from the capture's
    /// `layers` folder.
    func layers(_ id: UUID, document: CaptureDocument?) -> [String: CGImage] {
        guard let document else { return [:] }
        var result: [String: CGImage] = [:]
        for src in document.layerSources where result[src] == nil {
            let url = folder(for: id).appendingPathComponent(src)
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                result[src] = image
            }
        }
        return result
    }

    /// Saves an edit: the document and what was exported.
    func save(document: CaptureDocument, rendered: Data, for id: UUID) throws {
        let folder = folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try document.data().write(to: folder.appendingPathComponent(Self.documentName), options: .atomic)
        try rendered.write(to: folder.appendingPathComponent(Self.renderedName), options: .atomic)
    }

    func videoEdits(_ id: UUID) -> VideoEdits? {
        guard let data = try? Data(contentsOf: folder(for: id).appendingPathComponent(Self.editsName)) else { return nil }
        return VideoEdits.parse(data)
    }

    /// Saves a trim: the edit list, the exported video (moved in) and its
    /// first frame. Unchanged edits remove all three, so the recording is
    /// the result again.
    func save(videoEdits: VideoEdits, exported: URL?, poster: Data?, for id: UUID) throws {
        let folder = folder(for: id)
        let manager = FileManager.default
        let edited = folder.appendingPathComponent(Self.editedName)
        let rendered = folder.appendingPathComponent(Self.renderedName)
        let edits = folder.appendingPathComponent(Self.editsName)
        guard let exported, !videoEdits.isUnchanged else {
            for url in [edited, rendered, edits] { try? manager.removeItem(at: url) }
            return
        }
        if exported.standardizedFileURL != edited.standardizedFileURL {
            try? manager.removeItem(at: edited)
            try manager.moveItem(at: exported, to: edited)
        }
        try videoEdits.data().write(to: edits, options: .atomic)
        if let poster { try poster.write(to: rendered, options: .atomic) } else { try? manager.removeItem(at: rendered) }
    }

    func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(for: id))
    }

    // MARK: - Keep captures for

    /// The captures to delete: last changed more than `days` ago (0 keeps
    /// them forever), unless a starred record was made from them.
    static func expired(_ captures: [Capture], days: Int, starred: Set<UUID>, now: Date) -> [Capture] {
        guard days > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-TimeInterval(days) * 86_400)
        return captures.filter { $0.changedAt < cutoff && !starred.contains($0.id) }
    }

    /// Deletes what `expired` picks; returns their ids.
    @discardableResult
    func purge(days: Int, starred: Set<UUID>, now: Date = .now) -> [UUID] {
        let gone = Self.expired(all(), days: days, starred: starred, now: now)
        for capture in gone { remove(capture.id) }
        return gone.map(\.id)
    }
}
