import Foundation
import ImageIO
import IOKit.ps
import Observation
import SwiftData

/// Reads the text in uploaded images, one at a time in the background
/// (docs/library.md, part 5, "The queue"). The queue is the index's
/// `pending` rows, so it survives a quit. New uploads are read from an
/// APFS clone of the bytes that were uploaded; older ones are downloaded
/// through their destination.
@MainActor
@Observable
final class TextIndexQueue {
    nonisolated static let enabledKey = "searchTextInImages"
    /// The staging folder is capped; past it, new items are read by
    /// downloading them like older uploads.
    nonisolated static let stagingCap: Int64 = 2 * 1024 * 1024 * 1024
    static let engine = "vision"

    @ObservationIgnored let index: TextIndex
    @ObservationIgnored private let repository: UploadRepository
    @ObservationIgnored private let destinationStore: DestinationStore
    @ObservationIgnored let stagingFolder: URL

    private(set) var indexedCount = 0
    private(set) var pendingCount = 0
    private(set) var isRunning = false
    private(set) var pausedReason: TextIndexThrottle.Reason?
    /// Bumped when the index changes, so search results refresh.
    private(set) var revision = 0

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Failed once this run: retried on the next launch, not now.
    @ObservationIgnored private var triedThisRun: Set<UUID> = []

    var isEnabled: Bool {
        get {
            access(keyPath: \.isEnabled)
            return UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.isEnabled) {
                UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            }
            if newValue { start() } else { refreshCounts() }
        }
    }

    init(repository: UploadRepository, destinationStore: DestinationStore, index: TextIndex = TextIndex()) {
        self.repository = repository
        self.destinationStore = destinationStore
        self.index = index
        stagingFolder = index.url.deletingLastPathComponent()
            .appendingPathComponent("TextIndex", isDirectory: true)
            .appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
        refreshCounts()
    }

    func refreshCounts() {
        indexedCount = index.count([.done, .none])
        pendingCount = index.count([.pending])
        revision += 1
    }

    // MARK: - New uploads

    /// Before the upload's temporary file goes: an APFS clone of the bytes
    /// that were uploaded, when the record will be read. Nil when it won't
    /// be, or when staging is full (it's then downloaded later).
    nonisolated static func stage(_ fileURL: URL, in folder: URL) -> URL? {
        guard (UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true) else { return nil }
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        guard size <= TextIndexEligibility.maxBytes, folderSize(folder) + size <= stagingCap else { return nil }
        let target = folder.appendingPathComponent("tmp-" + UUID().uuidString)
        if clonefile(fileURL.path, target.path, 0) == 0 { return target }
        return (try? FileManager.default.copyItem(at: fileURL, to: target)) != nil ? target : nil
    }

    nonisolated private static func folderSize(_ folder: URL) -> Int64 {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return items.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// A just-uploaded file for `record`, cloned by `stage` before its
    /// temporary file went: queued when it's one to read.
    /// `replaced`: Replace File, read again from the new bytes.
    func uploaded(_ record: UploadRecord, staged: URL?, replaced: Bool) {
        guard isEnabled, record.importSource == nil,
              TextIndexEligibility.isIndexable(mimeType: record.mimeType, filename: record.localFilename, byteSize: Int64(record.byteSize),
                                               isEncrypted: record.isEncrypted, isTrashed: record.trashedAt != nil) else {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            if replaced { index.delete(record.id); removeStaged(record.id) }
            return
        }
        removeStaged(record.id)
        if let staged {
            try? FileManager.default.moveItem(at: staged, to: stagedURL(record.id))
        }
        index.enqueue([record.id], requeue: replaced)
        refreshCounts()
        start()
    }

    private func stagedURL(_ id: UUID) -> URL {
        stagingFolder.appendingPathComponent(id.uuidString)
    }

    private func removeStaged(_ id: UUID) {
        try? FileManager.default.removeItem(at: stagedURL(id))
    }

    /// The record left history: its text goes.
    func recordRemoved(_ id: UUID) {
        index.delete(id)
        removeStaged(id)
        refreshCounts()
    }

    // MARK: - Older uploads, rebuild, clear

    /// Image uploads that still exist and aren't in the index.
    func olderCandidates() -> [UploadRecord] {
        let known = index.allIDs()
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.trashedAt == nil && $0.remoteDeletedAt == nil })
        return ((try? repository.modelContext.fetch(descriptor)) ?? []).filter { record in
            !known.contains(record.id) && isReadable(record)
        }
    }

    private func isReadable(_ record: UploadRecord) -> Bool {
        TextIndexEligibility.isIndexable(mimeType: record.mimeType, filename: record.localFilename, byteSize: Int64(record.byteSize),
                                         isEncrypted: record.isEncrypted, isTrashed: record.trashedAt != nil)
            && destinationStore.destinations.contains { $0.id == record.destinationID }
    }

    func indexOlder(_ records: [UploadRecord]) {
        index.enqueue(records.map(\.id))
        refreshCounts()
        start()
    }

    /// Clears the index and queues every image upload that still exists.
    func rebuild() {
        index.clear()
        triedThisRun = []
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.trashedAt == nil && $0.remoteDeletedAt == nil })
        let records = ((try? repository.modelContext.fetch(descriptor)) ?? []).filter(isReadable)
        index.enqueue(records.map(\.id), requeue: true)
        refreshCounts()
        start()
    }

    /// Deletes all of it and the staging folder.
    func clear() {
        task?.cancel()
        task = nil
        isRunning = false
        index.clear()
        try? FileManager.default.removeItem(at: stagingFolder)
        try? FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
        refreshCounts()
    }

    // MARK: - Running

    func start() {
        guard task == nil else { return }
        task = Task(priority: .utility) { [weak self] in
            await self?.run()
            self?.task = nil
            self?.isRunning = false
        }
    }

    private func currentThrottle() -> TextIndexThrottle.Reason? {
        let battery = Self.batteryState()
        return TextIndexThrottle.reason(
            enabled: isEnabled,
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            thermal: ProcessInfo.processInfo.thermalState,
            onBattery: battery.onBattery,
            batteryPercent: battery.percent
        )
    }

    private func run() async {
        while !Task.isCancelled {
            let reason = currentThrottle()
            pausedReason = reason
            if reason == .off { break }
            // With nothing to read there's nothing to wait for: no waking
            // up every minute to look at the battery.
            guard let id = index.pending(limit: 200).first(where: { !triedThisRun.contains($0) }) else { break }
            if reason != nil {
                isRunning = false
                try? await Task.sleep(for: .seconds(60))
                continue
            }
            isRunning = true
            await read(id)
            refreshCounts()
        }
        isRunning = false
    }

    private func read(_ id: UUID) async {
        guard let record = repository.record(id: id) else {
            index.delete(id)
            removeStaged(id)
            return
        }
        guard record.trashedAt == nil, !record.isEncrypted,
              TextIndexEligibility.isImage(mimeType: record.mimeType, filename: record.localFilename) else {
            index.setStatus(id, .skipped)
            removeStaged(id)
            return
        }
        let staged = stagedURL(id)
        var file: URL? = FileManager.default.fileExists(atPath: staged.path) ? staged : nil
        var downloaded: URL?
        if file == nil {
            downloaded = await download(record)
            file = downloaded
        }
        guard let file else {
            fail(id)
            return
        }
        let text: String? = await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), !ImagePixelLimit.isTooLarge(source) else { return nil }
            return TextRecognition.text(in: file, languages: Locale.preferredLanguages)
        }.value
        if let downloaded { try? FileManager.default.removeItem(at: downloaded) }
        guard let text else {
            index.setStatus(id, .skipped)
            removeStaged(id)
            return
        }
        // Still in history after the read?
        guard repository.record(id: id) != nil else {
            index.delete(id)
            removeStaged(id)
            return
        }
        index.store(id, text: text, engine: Self.engine)
        removeStaged(id)
    }

    private func fail(_ id: UUID) {
        triedThisRun.insert(id)
        index.recordFailure(id)
        if index.row(id)?.status == .failed { removeStaged(id) }
    }

    /// The file through its destination (custom uploaders: its public
    /// link), into a temporary file; nil when that fails.
    private func download(_ record: UploadRecord) async -> URL? {
        guard let destination = destinationStore.destination(for: record),
              let credentials = try? KeychainService.load(for: destination.id) else { return nil }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("aktar-ocr-" + UUID().uuidString)
            .appendingPathExtension((record.localFilename as NSString).pathExtension)
        if destination.capabilities.keys {
            let provider = StorageBackends.make(config: destination, credentials: credentials)
            guard (try? await provider.download(key: record.objectKey, to: target, maxBytes: TextIndexEligibility.maxBytes)) == true else { return nil }
            return target
        }
        guard let url = record.publicURL else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        guard let (temp, response) = try? await PreviewDownload.session.download(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              Int64((try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= TextIndexEligibility.maxBytes else { return nil }
        try? FileManager.default.moveItem(at: temp, to: target)
        return target
    }

    nonisolated static func batteryState() -> (onBattery: Bool, percent: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (false, nil) }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let onBattery = description[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            let current = description[kIOPSCurrentCapacityKey] as? Int
            let max = description[kIOPSMaxCapacityKey] as? Int
            let percent = current.flatMap { current in max.map { $0 > 0 ? current * 100 / $0 : current } }
            return (onBattery, percent)
        }
        return (false, nil)
    }

    // MARK: - Search

    /// The image text matches for a query, merged into the list's search.
    func matches(for query: LibraryQuery) -> LibraryTextMatches {
        _ = revision
        guard query.usesImageText else { return .none }
        let needsWithText = query.clauses.contains { $0.term == .hasText }
        return index.matches(words: query.clauses.compactMap { if case .word(let word) = $0.term { return word } else { return nil } }, needsWithText: needsWithText)
    }
}
