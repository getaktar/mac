import AppKit
import Foundation
import Observation
import SwiftData

/// History sync in the app (docs/history-sync.md): owns the engine, runs it
/// on schedule (10 s after launch, every 15 minutes, 30 s after local
/// changes but at most 2 minutes after the first, on wake and when the
/// network comes back, Sync Now), keeps the status line, and answers the
/// rest of the app (which records' destinations are on this Mac, the key
/// for a QR transfer).
@MainActor
@Observable
final class SyncService {
    enum Problem: Equatable {
        case offline
        case storage(destination: String, message: String, retryMinutes: Int)
        case passphraseChanged(by: String?)
        case reset
        case removed(by: String?)
        case newer
        case newerHeader
        case damagedHeader(destination: String)
        case noKey
        case destinationGone
    }

    private(set) var isEnabled = false
    private(set) var isRunning = false
    /// "Merging N uploads from M devices..." during a first sync.
    private(set) var merging: (uploads: Int, devices: Int)?
    private(set) var lastSyncAt: Date?
    private(set) var problem: Problem?
    /// Notices from the last run, shown under the status.
    private(set) var clockAhead: [(name: String, hours: Int)] = []
    private(set) var damagedFrom: [String] = []
    private(set) var newerSeen = false
    private(set) var cloned = false
    private(set) var devices: [SyncDatabase.Device] = []
    private(set) var thisDeviceID: String?
    private(set) var destinationID: UUID?
    /// Bumped when the directory of destinations changes, so rows that
    /// resolve destinations update.
    private(set) var directoryRevision = 0

    @ObservationIgnored let db: SyncDatabase
    @ObservationIgnored let history: SyncHistory
    @ObservationIgnored let keyStore: any SyncKeyStore
    @ObservationIgnored private let repository: UploadRepository
    @ObservationIgnored private let destinationStore: DestinationStore
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var firstChangeAt: Date?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private let network = NetworkMonitor()
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// `destinationID` to (fingerprint, name) from the merged directory.
    @ObservationIgnored private var directory: [UUID: (fp: String, name: String)] = [:]
    @ObservationIgnored private var redirects: [UUID: UUID] = [:]

    static let launchDelay: Duration = .seconds(10)
    static let interval: Duration = .seconds(15 * 60)
    static let afterChange: TimeInterval = 30
    static let afterFirstChange: TimeInterval = 120
    static let backoffMinutes = [1, 5, 15]

    init(repository: UploadRepository, destinationStore: DestinationStore, db: SyncDatabase = SyncDatabase(), keyStore: any SyncKeyStore = KeychainSyncKeyStore()) {
        self.repository = repository
        self.destinationStore = destinationStore
        self.db = db
        self.keyStore = keyStore
        history = SyncHistory(modelContext: repository.modelContext, library: repository.library)
        isEnabled = db.string("enabled") == "1"
        UserDefaults.standard.set(isEnabled, forKey: LibraryStore.syncEnabledKey)
        history.onRecordRemoved = { [weak repository] id in
            ThumbnailStore.shared.remove(for: id)
            repository?.onRecordRemoved?(id)
        }
        history.onRecordRedirected = { [weak self] from, to in self?.redirects[from] = to }
        refreshState()
    }

    // MARK: - Schedule

    func start() {
        guard timer == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: 5) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: repository.modelContext, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.localChange() }
        })
        network.onCameOnline = { [weak self] in self?.syncSoon(after: 3) }
        timer = Task { [weak self] in
            try? await Task.sleep(for: Self.launchDelay)
            while !Task.isCancelled {
                await self?.sync()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    /// 30 s after the last change, at most 2 minutes after the first.
    private func localChange() {
        guard isEnabled, !isRunning else { return }
        let now = Date()
        if firstChangeAt == nil { firstChangeAt = now }
        let latest = firstChangeAt!.addingTimeInterval(Self.afterFirstChange)
        let wait = max(0, min(Self.afterChange, latest.timeIntervalSince(now)))
        syncSoon(after: wait)
    }

    private func syncSoon(after seconds: TimeInterval) {
        guard isEnabled else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// Sync Now: also resets the backoff.
    func syncNow() {
        failures = 0
        retry?.cancel()
        Task { await sync() }
    }

    /// Changes made here that haven't gone out yet.
    var hasPendingChanges: Bool {
        isEnabled && !isRunning && db.string("paused") == nil && (firstChangeAt != nil || db.dirtyCount > 0)
    }

    /// Best effort on quit.
    func flushOnQuit() async {
        guard hasPendingChanges else { return }
        await sync()
    }

    // MARK: - Running

    private func makeEngine() -> SyncEngine? {
        guard let id = db.string("destinationID").flatMap(UUID.init(uuidString:)),
              let destination = destinationStore.destinations.first(where: { $0.id == id }) else { return nil }
        let storage = Self.storage(for: destination)
        if let engine {
            engine.storage = storage
            return engine
        }
        let store = destinationStore
        let engine = SyncEngine(db: db, history: history, keyStore: keyStore, storage: storage,
                                destinations: { store.destinations }, deviceInfo: Self.deviceInfo)
        engine.onProgress = { [weak self] uploads, devices in self?.merging = (uploads, devices) }
        self.engine = engine
        return engine
    }

    static func storage(for destination: DestinationConfig) -> any SyncStorage {
        let credentials = (try? KeychainService.load(for: destination.id)) ?? StorageCredentials(accessKeyId: "", secretAccessKey: "", sessionToken: nil)
        return BackendSyncStorage(backend: StorageBackends.make(config: destination, credentials: credentials))
    }

    static func deviceInfo() -> (name: String, platform: String, app: String) {
        let name = Host.current().localizedName ?? "Mac"
        let app = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return (name, "macos", app)
    }

    /// One run; the lock is `isRunning`.
    func sync() async {
        guard isEnabled, !isRunning else { return }
        guard db.string("paused") == nil else { return }
        guard network.isOnline else {
            problem = .offline
            return
        }
        guard let engine = makeEngine() else {
            problem = .destinationGone
            return
        }
        isRunning = true
        firstChangeAt = nil
        debounce?.cancel()
        defer {
            isRunning = false
            merging = nil
            refreshState()
        }
        do {
            let report = try await engine.run()
            failures = 0
            problem = nil
            apply(report)
        } catch {
            handle(error)
        }
    }

    private func apply(_ report: SyncReport) {
        let names = Dictionary(db.devices().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        clockAhead = report.clockAhead.map { (names[$0.key].flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Another device"), $0.value) }
        damagedFrom = report.damaged.map { names[$0].flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "another device") }
        newerSeen = report.newer
        if report.clone { cloned = true }
    }

    private func handle(_ error: Error) {
        let failure = error as? SyncFailure ?? .storage(error.localizedDescription)
        switch failure {
        case .reset:
            problem = .reset
            turnOffLocally()
        case .removed(let by):
            turnOffLocally()
            problem = .removed(by: by)
        case .passphraseChanged(let by):
            db.set("paused", "passphrase")
            problem = .passphraseChanged(by: by)
        case .newerHeader:
            problem = .newerHeader
        case .damagedHeader:
            problem = .damagedHeader(destination: syncDestinationName)
        case .noKey:
            db.set("paused", "noKey")
            problem = .noKey
        case .notEnabled:
            problem = nil
        case .storage(let message):
            failures += 1
            let minutes = Self.backoffMinutes[min(failures, Self.backoffMinutes.count) - 1]
            problem = network.isOnline ? .storage(destination: syncDestinationName, message: message, retryMinutes: minutes) : .offline
            retry?.cancel()
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                await self?.sync()
            }
        default:
            problem = .storage(destination: syncDestinationName, message: error.localizedDescription, retryMinutes: 1)
        }
    }

    private func refreshState() {
        isEnabled = db.string("enabled") == "1"
        UserDefaults.standard.set(isEnabled, forKey: LibraryStore.syncEnabledKey)
        lastSyncAt = db.int("lastSyncAt").map(SyncHistory.date)
        thisDeviceID = db.string("deviceID")
        destinationID = db.string("destinationID").flatMap(UUID.init(uuidString:))
        devices = db.devices().filter { !$0.removed }.sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
        if db.string("paused") == "passphrase", problem == nil { problem = .passphraseChanged(by: nil) }
        if db.string("paused") == "noKey", problem == nil { problem = .noKey }
        if isEnabled, keyStore.load() == nil, problem == nil { problem = .noKey }
        var directory: [UUID: (String, String)] = [:]
        for entity in db.entities(type: "destination") {
            guard let id = UUID(uuidString: entity.id), let info = entity.parts["info"]?.v,
                  let fp = info["fp"]?.stringValue else { continue }
            directory[id] = (fp, info["name"]?.stringValue ?? "")
        }
        self.directory = directory
        directoryRevision += 1
    }

    var syncDestination: DestinationConfig? {
        guard let destinationID else { return nil }
        return destinationStore.destinations.first { $0.id == destinationID }
    }

    var syncDestinationName: String { syncDestination?.name ?? "" }

    // MARK: - Turning on

    /// Turn On, step 2 and 3: the probe, then what `sync.json` says (nil:
    /// no group yet, Start; a header: Join).
    func prepare(destination: DestinationConfig) async throws -> SyncHeader? {
        let engine = SyncEngine(db: db, history: history, keyStore: keyStore, storage: Self.storage(for: destination),
                                destinations: { [] }, deviceInfo: Self.deviceInfo)
        try await engine.probe()
        return try await engine.readHeader()
    }

    /// Start or Join, then the first sync.
    func turnOn(destination: DestinationConfig, passphrase: String?, creating: Bool, transferredKey: SyncKeyMaterial? = nil) async throws {
        engine = nil
        guard let engine = makeEngine(for: destination) else { throw SyncFailure.notEnabled }
        isRunning = true
        defer {
            isRunning = false
            merging = nil
            refreshState()
        }
        problem = nil
        cloned = false
        do {
            let report: SyncReport
            if creating, let passphrase {
                report = try await engine.create(passphrase: passphrase, destinationID: destination.id)
            } else {
                report = try await engine.join(passphrase: passphrase, transferredKey: transferredKey, destinationID: destination.id)
            }
            apply(report)
        } catch let failure as SyncFailure {
            // A group that was set up but whose first sync failed stays on
            // and retries; anything refused before leaves nothing behind.
            if db.string("enabled") == "1", case .storage = failure {
                handle(failure)
                return
            }
            throw failure
        }
    }

    private func makeEngine(for destination: DestinationConfig) -> SyncEngine? {
        let store = destinationStore
        let engine = SyncEngine(db: db, history: history, keyStore: keyStore, storage: Self.storage(for: destination),
                                destinations: { store.destinations }, deviceInfo: Self.deviceInfo)
        engine.onProgress = { [weak self] uploads, devices in self?.merging = (uploads, devices) }
        self.engine = engine
        return engine
    }

    /// Rejoin after a passphrase change elsewhere, or after the key went
    /// missing (then as a new device).
    func enterPassphrase(_ passphrase: String) async throws {
        guard let engine = makeEngine() else { throw SyncFailure.notEnabled }
        isRunning = true
        defer {
            isRunning = false
            refreshState()
        }
        let report: SyncReport
        if keyStore.load() == nil || db.string("paused") == "noKey" {
            report = try await engine.rejoinAsNewDevice(passphrase: passphrase)
        } else {
            report = try await engine.rejoin(passphrase: passphrase)
        }
        db.set("paused", nil as String?)
        problem = nil
        apply(report)
    }

    func changePassphrase(current: String, new: String) async throws {
        guard let engine = makeEngine() else { throw SyncFailure.notEnabled }
        isRunning = true
        defer {
            isRunning = false
            refreshState()
        }
        try await engine.changePassphrase(current: current, new: new)
        problem = nil
    }

    func removeDevice(_ id: String) {
        guard let engine = makeEngine() else { return }
        engine.removeDevice(id)
        refreshState()
        syncSoon(after: 1)
    }

    /// Turn Off (this device): `device.aks` says it left, local state goes,
    /// history stays.
    func turnOff() async {
        if let engine = makeEngine() {
            await engine.turnOff()
        } else {
            keyStore.delete()
            db.wipe()
        }
        turnOffLocally()
    }

    private func turnOffLocally() {
        keyStore.delete()
        db.wipe()
        engine = nil
        retry?.cancel()
        debounce?.cancel()
        refreshState()
    }

    /// Delete Sync Data: everything under `.aktar/sync/`, then off here.
    func reset() async throws {
        guard let engine = makeEngine() else { throw SyncFailure.notEnabled }
        try await engine.reset()
        problem = nil
        turnOffLocally()
    }

    func clearNotices() {
        cloned = false
        if case .reset = problem { problem = nil }
        if case .removed = problem { problem = nil }
    }

    // MARK: - For the rest of the app

    /// The key for a QR transfer of `destination`, when it's the sync
    /// destination (docs/history-sync.md, "With a QR transfer").
    func transferKey(for destination: DestinationConfig) -> SyncKeyMaterial? {
        guard isEnabled, destination.id == destinationID, let material = keyStore.load(), material.syncID == db.string("syncID") else { return nil }
        return material
    }

    /// The destination of this Mac that a record's files are on: by id,
    /// else by fingerprint through the merged directory (several: the same
    /// name, else the default, else the first by id); nil when it isn't
    /// here (docs/history-sync.md, "Destination references").
    func resolve(_ destinationID: UUID, destinations: [DestinationConfig], defaultID: UUID?) -> DestinationConfig? {
        if let local = destinations.first(where: { $0.id == destinationID }) { return local }
        guard let entry = directory[destinationID] else { return nil }
        let matches = destinations.filter { SyncFingerprint.fingerprint($0) == entry.fp }
        guard !matches.isEmpty else { return nil }
        if let named = matches.first(where: { $0.name == entry.name }) { return named }
        if let defaultID, let preferred = matches.first(where: { $0.id == defaultID }) { return preferred }
        return matches.min { $0.id.uuidString < $1.id.uuidString }
    }

    /// The record that `id` was merged into, if it was.
    func survivor(of id: UUID) -> UUID? {
        if let target = redirects[id] { return target }
        guard let target = db.rows(type: "record", id: id.uuidString)["deleted"]?.part.v?["mergedInto"]?.stringValue else { return nil }
        return UUID(uuidString: target)
    }

    /// The name of the device that made an upload, nil for this Mac's.
    func originName(_ origin: String?) -> String? {
        guard let origin, origin != thisDeviceID else { return nil }
        let name = devices.first { $0.id == origin }?.name ?? db.device(origin)?.name
        return (name?.isEmpty ?? true) ? String(localized: "Another device") : name
    }

    // MARK: - Status line

    var statusText: String {
        if isRunning {
            if let merging {
                return String(localized: "Merging \(merging.uploads.formatted()) uploads from \(merging.devices) devices\u{2026}")
            }
            return String(localized: "Syncing\u{2026}")
        }
        if let problem { return Self.text(for: problem) }
        if let lastSyncAt { return Self.syncedText(lastSyncAt) }
        return String(localized: "Not synced yet")
    }

    /// Notes under the status: clock, damage, newer, clone.
    var notices: [String] {
        var notes: [String] = []
        for (name, hours) in clockAhead {
            notes.append(String(localized: "\(name)\u{2019}s clock is ahead by about \(hours) hours; its changes may win over newer ones until it\u{2019}s fixed."))
        }
        for name in damagedFrom {
            notes.append(String(localized: "Some sync data from \(name) couldn\u{2019}t be read."))
        }
        if newerSeen {
            notes.append(String(localized: "Another device uses a newer version of Aktar. Update Aktar here to sync everything."))
        }
        if cloned {
            notes.append(String(localized: "This device now syncs as a new device (its data was copied from another one)."))
        }
        return notes
    }

    var hasWarning: Bool {
        problem != nil || !notices.isEmpty
    }

    static func syncedText(_ date: Date, now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return String(localized: "Synced just now") }
        if seconds < 3600 {
            let minutes = Int(seconds / 60)
            return String(localized: "Synced \(minutes) minutes ago")
        }
        let time = date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
        return String(localized: "Synced at \(time)")
    }

    static func text(for problem: Problem) -> String {
        switch problem {
        case .offline:
            return String(localized: "Waiting for the network")
        case .storage(let destination, let message, let minutes):
            return String(localized: "Can\u{2019}t reach \(destination): \(message). Retrying in \(minutes) minutes.")
        case .passphraseChanged(let by):
            if let by { return String(localized: "The sync passphrase was changed on \(by). Enter the new passphrase.") }
            return String(localized: "The sync passphrase was changed on another device. Enter the new passphrase.")
        case .reset:
            return String(localized: "Sync was reset on another device.")
        case .removed(let by):
            if let by { return String(localized: "This device was removed from History Sync on \(by).") }
            return String(localized: "This device was removed from History Sync on another device.")
        case .newer, .newerHeader:
            return String(localized: "This sync was set up by a newer version of Aktar. Update Aktar to use it.")
        case .damagedHeader(let destination):
            return String(localized: "The sync data in \(destination) is damaged.")
        case .noKey:
            return String(localized: "Enter the sync passphrase to sync this Mac again.")
        case .destinationGone:
            return String(localized: "The sync destination was removed from this device. Turn sync on again to pick another.")
        }
    }

    static func message(for failure: Error, destination: String) -> String {
        switch failure as? SyncFailure {
        case .wrongPassphrase?:
            return String(localized: "That passphrase doesn\u{2019}t match the one set on your other devices.")
        case .newerHeader?:
            return text(for: .newerHeader)
        case .damagedHeader?:
            return text(for: .damagedHeader(destination: destination))
        case .storage(let message)?:
            return String(localized: "Aktar can\u{2019}t write to \(destination): \(message).")
        case .reset?, .noGroup?:
            return text(for: .reset)
        case .groupExists?:
            return String(localized: "Another device set up History Sync here first. Join it instead.")
        case .passphraseChanged?:
            return text(for: .passphraseChanged(by: nil))
        default:
            return failure.localizedDescription
        }
    }
}
