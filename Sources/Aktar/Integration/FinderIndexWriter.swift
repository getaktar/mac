import AppKit
import Foundation
import SwiftData

/// Keeps the Finder extension's index (docs/checks-and-extras.md, part 5):
/// which files on this Mac were uploaded (and are still in history) or are
/// uploading, with their links. Upload records don't keep the file they
/// came from, so the path of each upload of a file in the user's home is
/// kept here (Application Support/Aktar/FinderPaths.json).
@MainActor
final class FinderIndexWriter {
    private let repository: UploadRepository
    private let uploadManager: UploadManager
    private let destinations: DestinationStore
    private let watchService: WatchService
    /// Record ID to the path it was uploaded from.
    private var paths: [UUID: String] = [:]
    private var pending: Task<Void, Never>?
    private var lastWritten: Data?
    private var observer: NSObjectProtocol?

    private static let pathsURL: URL = {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Aktar", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("FinderPaths.json")
    }()

    init(repository: UploadRepository, uploadManager: UploadManager, destinations: DestinationStore, watchService: WatchService) {
        self.repository = repository
        self.uploadManager = uploadManager
        self.destinations = destinations
        self.watchService = watchService
        if let data = try? Data(contentsOf: Self.pathsURL),
           let stored = try? JSONDecoder().decode([String: String].self, from: data) {
            for (key, path) in stored {
                if let id = UUID(uuidString: key) { paths[id] = path }
            }
        }
    }

    func start() {
        observeJobs()
        // Deleted, trashed or new short links: history was saved.
        NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: repository.modelContext, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleWrite() }
        }
        observer = DistributedNotificationCenter.default().addObserver(forName: FinderRequest.notification, object: nil, queue: .main) { [weak self] notification in
            guard let string = notification.object as? String, let request = FinderRequest(string) else { return }
            MainActor.assumeIsolated { self?.handle(request) }
        }
        scheduleWrite()
    }

    /// The user's real home folder (the sandbox's home is its container).
    static var realHome: String {
        guard let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir else { return NSHomeDirectory() }
        return String(cString: dir)
    }

    /// Only a file the user has in their home: not the app's own temporary
    /// copies (clipboard, captures, ZIPs) or its container.
    static func isTracked(_ path: String, home: String = realHome, container: String = NSHomeDirectory()) -> Bool {
        let path = (path as NSString).standardizingPath
        guard path.hasPrefix(home + "/") else { return false }
        if path.hasPrefix(home + "/Library/Containers/") || path.hasPrefix(home + "/Library/Group Containers/") { return false }
        if path.hasPrefix(container + "/") { return false }
        return true
    }

    /// An upload finished: `fileURL` is what the user picked.
    func recorded(_ record: UploadRecord, fileURL: URL) {
        let path = fileURL.standardizedFileURL.path
        guard Self.isTracked(path) else { return }
        paths[record.id] = path
        savePaths()
        scheduleWrite()
    }

    func removed(_ id: UUID) {
        guard paths.removeValue(forKey: id) != nil else { return }
        savePaths()
        scheduleWrite()
    }

    private func savePaths() {
        let stored = Dictionary(uniqueKeysWithValues: paths.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(stored) { try? data.write(to: Self.pathsURL, options: .atomic) }
    }

    /// The jobs change while uploading: the clocks follow them.
    private func observeJobs() {
        withObservationTracking {
            for job in uploadManager.jobs { _ = job.state }
            _ = watchService.folders
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.scheduleWrite()
                self?.observeJobs()
            }
        }
    }

    /// Writes within a second of the last change.
    func scheduleWrite() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.write()
        }
    }

    private func write() {
        guard let url = FinderIndex.url else { return }
        var entries: [FinderIndex.Entry] = []
        let ids = Set(paths.keys)
        let records = ((try? repository.modelContext.fetch(FetchDescriptor<UploadRecord>())) ?? []).filter { ids.contains($0.id) }
        let shortLinks = (try? repository.modelContext.fetch(FetchDescriptor<ShortLink>())) ?? []
        var gone = ids
        for record in records {
            gone.remove(record.id)
            guard record.remoteDeletedAt == nil, record.trashedAt == nil, let path = paths[record.id] else { continue }
            if let expires = record.expiresAt, expires < .now { continue }
            let short = shortLinks.first { $0.uploadID == record.id && $0.status == .active && !ShortLinkRules.isPastExpiry($0.snapshot) }
            // A limited key never gets one (docs/aktar-edge.md, E2).
            let temporary = record.isEncrypted || record.isEdgeLimited ? false : (destinations.destination(for: record)?.capabilities.temporaryLinks ?? false)
            entries.append(FinderIndex.Entry(path: path, state: .uploaded, id: record.id.uuidString,
                                             link: record.shareURL?.absoluteString ?? record.publicURLString, shortLink: short?.shortUrl,
                                             temporaryLinks: temporary, date: record.writtenAt))
        }
        if !gone.isEmpty {
            // Removed from history while the app wasn't told.
            gone.forEach { paths.removeValue(forKey: $0) }
            savePaths()
        }
        for job in uploadManager.jobs {
            switch job.state {
            case .waiting, .uploading, .offline:
                let path = job.input.fileURL.standardizedFileURL.path
                if Self.isTracked(path) {
                    entries.append(FinderIndex.Entry(path: path, state: .pending, date: .now))
                }
            default:
                break
            }
        }
        let watched = watchService.folders.filter(\.enabled).map(\.path)
        let index = FinderIndex.make(entries: entries, watched: watched)
        var comparable = index
        comparable.updatedAt = .distantPast
        let check = comparable.data()
        guard check != lastWritten, let data = index.data() else { return }
        do {
            try data.write(to: url, options: .atomic)
            lastWritten = check
            DistributedNotificationCenter.default().postNotificationName(FinderRequest.indexChanged, object: nil, userInfo: nil, deliverImmediately: true)
        } catch {
            // The App Group isn't there (an unsigned build): no badges.
        }
    }

    // MARK: - Requests from the extension

    /// Only while Finder is in front: the user right-clicked there. Any app
    /// can post the notification.
    private func handle(_ request: FinderRequest) {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder",
              let record = repository.record(id: request.id) else { return }
        switch request.action {
        case .copyTemporaryLink:
            guard let duration = TemporaryLinkDuration(rawValue: request.seconds) else { return }
            Task {
                do {
                    let url = try await uploadManager.temporaryURL(for: record, validFor: duration)
                    ClipboardService.copy(url.absoluteString)
                } catch {
                    NSSound.beep()
                }
            }
        case .show:
            LibraryNavigator.show(record.id)
        }
    }
}

/// Opens the Library with a record selected (Show in Aktar).
@MainActor
enum LibraryNavigator {
    static let notification = Notification.Name("aktarShowRecord")

    static func show(_ id: UUID) {
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.post(name: .aktarOpenWindow, object: "library")
        // After the window is there to take it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NotificationCenter.default.post(name: notification, object: id)
        }
    }
}
