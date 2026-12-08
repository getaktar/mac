import CoreGraphics
import Foundation

/// The captures folder (docs/capture-editor.md, "Captures folder and
/// editable captures"): every capture Aktar takes, and every image opened
/// in the editor, in `Captures/<id>/` in Application Support:
///
/// - `original.png`: the untouched capture;
/// - `document.json`: the editor's document, absent until edited;
/// - `rendered.png`: what was last exported.
///
/// Kept on this Mac only; the bucket only ever gets the flat image.
struct CapturesFolder: Sendable {
    static let originalName = "original.png"
    static let documentName = "document.json"
    static let renderedName = "rendered.png"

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

    func capture(_ id: UUID) -> Capture? {
        let folder = folder(for: id)
        let manager = FileManager.default
        let original = folder.appendingPathComponent(Self.originalName)
        guard let attributes = try? manager.attributesOfItem(atPath: original.path) else { return nil }
        let created = (attributes[.creationDate] as? Date) ?? (attributes[.modificationDate] as? Date) ?? .distantPast
        var changed = (attributes[.modificationDate] as? Date) ?? created
        var hasDocument = false, hasRendered = false
        for name in [Self.documentName, Self.renderedName] {
            guard let other = try? manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path) else { continue }
            if name == Self.documentName { hasDocument = true } else { hasRendered = true }
            if let date = other[.modificationDate] as? Date, date > changed { changed = date }
        }
        return Capture(id: id, folder: folder, createdAt: created, changedAt: max(changed, created), hasDocument: hasDocument, hasRendered: hasRendered)
    }

    /// Every capture, newest first.
    func all() -> [Capture] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap(UUID.init(uuidString:)).compactMap(capture).sorted { $0.createdAt > $1.createdAt }
    }

    /// The last `limit` captures, for Recent Captures.
    func recent(limit: Int = 20) -> [Capture] {
        Array(all().prefix(limit))
    }

    func document(_ id: UUID) -> CaptureDocument? {
        guard let data = try? Data(contentsOf: folder(for: id).appendingPathComponent(Self.documentName)) else { return nil }
        return try? CaptureDocument.parse(data)
    }

    /// Saves an edit: the document and what was exported.
    func save(document: CaptureDocument, rendered: Data, for id: UUID) throws {
        let folder = folder(for: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try document.data().write(to: folder.appendingPathComponent(Self.documentName), options: .atomic)
        try rendered.write(to: folder.appendingPathComponent(Self.renderedName), options: .atomic)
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
