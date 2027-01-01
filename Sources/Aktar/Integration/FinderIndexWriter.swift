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
    private var changes = ChangeDebounce(quiet: .seconds(1), most: .seconds(5))
    private var pendingPaths: Task<Void, Never>?
    private var pathsChanged = false
    /// A hash of the last index: the file is left alone while it's the same.
    private var lastWritten: Int?
    private var observer: NSObjectProtocol?

    nonisolated private static let pathsURL: URL = {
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
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.savePathsNow() }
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

    /// Once for everything that changes within a moment: the file has the
    /// paths of all uploads, and removing a few hundred wrote it each time.
    private func savePaths() {
        pathsChanged = true
        guard pendingPaths == nil else { return }
        pendingPaths = Task { [weak self] in
            while let self, pathsChanged {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                pathsChanged = false
                let paths = paths
                await Task.detached(priority: .utility) { Self.write(paths) }.value
            }
            self?.pendingPaths = nil
        }
    }

    /// The app quits.
    private func savePathsNow() {
        guard pathsChanged else { return }
        pendingPaths?.cancel()
        pathsChanged = false
        Self.write(paths)
    }

    nonisolated private static func write(_ paths: [UUID: String]) {
        let stored = Dictionary(uniqueKeysWithValues: paths.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(stored) { try? data.write(to: pathsURL, options: .atomic) }
    }

    /// Uploads start and end: the clocks follow them.
    private func observeJobs() {
        withObservationTracking {
            for job in uploadManager.jobs { _ = job.phase }
            _ = watchService.folders
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.scheduleWrite()
                self?.observeJobs()
            }
        }
    }

    /// Writes a second after the last change, and every five while they keep
    /// coming (a watched folder with thousands of files). One at a time, and
    /// one that started isn't stopped by what changes meanwhile: that's in
    /// the next.
    func scheduleWrite() {
        changes.changed()
        guard pending == nil else { return }
        pending = Task { [weak self] in
            while let self, let due = changes.due {
                if due > .now {
                    try? await Task.sleep(until: due, clock: .continuous)
                } else {
                    changes.take()
                    await write()
                }
            }
            self?.pending = nil
        }
    }

    /// The history is read and the file written in the background: with
    /// thousands of uploads that held the app up after every one of them.
    private func write() async {
        guard let url = FinderIndex.url else { return }
        let paths = paths
        let found = await HistoryDigest.read(repository.modelContext.container) { HistoryDigest.localFiles(paths, in: $0) }
        forget(found.missing)
        var canLink: [UUID: Bool] = [:]
        var entries = found.files.map { file in
            var entry = file.entry
            if let id = file.destinationID {
                let can = canLink[id] ?? destinations.destination(id: id)?.capabilities.temporaryLinks ?? false
                canLink[id] = can
                entry.temporaryLinks = can
            }
            return entry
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
        let last = lastWritten
        let written = await Task.detached(priority: .utility) { [entries] in
            Self.write(FinderIndex.make(entries: entries, watched: watched), to: url, unless: last)
        }.value
        guard let written else { return }
        lastWritten = written
        DistributedNotificationCenter.default().postNotificationName(FinderRequest.indexChanged, object: nil, userInfo: nil, deliverImmediately: true)
    }

    /// Removed from history while the app wasn't told. Only what was saved
    /// is read in the background, so a new upload may just not be in it yet.
    private func forget(_ missing: Set<UUID>) {
        guard !missing.isEmpty else { return }
        let gone = missing.subtracting(repository.records(ids: Array(missing)).map(\.id))
        guard !gone.isEmpty else { return }
        gone.forEach { paths.removeValue(forKey: $0) }
        savePaths()
    }

    /// The hash of the index it wrote; nil when it's the one that's there,
    /// or the App Group isn't (an unsigned build: no badges).
    nonisolated private static func write(_ index: FinderIndex, to url: URL, unless last: Int?) -> Int? {
        var hasher = Hasher()
        hasher.combine(index.folders)
        hasher.combine(index.entries)
        let hash = hasher.finalize()
        guard hash != last, let data = index.data() else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return hash
        } catch {
            return nil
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
