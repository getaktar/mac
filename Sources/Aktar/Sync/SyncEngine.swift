import Foundation

/// What stopped a sync, or what a setup step found (docs/history-sync.md,
/// "Running a sync" and "Status line").
enum SyncFailure: Error, Equatable {
    /// `sync.json` is gone or has another id: sync was reset elsewhere.
    case reset
    /// The passphrase was changed on another device (the epoch moved, or
    /// the check differs). `by` is that device's name when known.
    case passphraseChanged(by: String?)
    /// Another device removed this one.
    case removed(by: String?)
    /// `sync.json` was written by a newer version.
    case newerHeader
    /// `sync.json` can't be read.
    case damagedHeader
    /// The passphrase (or a transferred key) doesn't match.
    case wrongPassphrase
    /// Start found a group that's already there (another device made it
    /// first): join it instead.
    case groupExists
    /// Join found no group.
    case noGroup
    /// The probe or a storage request failed.
    case storage(String)
    /// The key isn't in the Keychain (a restored backup): ask for the
    /// passphrase and join as a new device.
    case noKey
    case notEnabled
}

/// What a sync run noticed besides its result.
struct SyncReport: Equatable, Sendable {
    /// Devices whose clock is ahead, with about how many hours.
    var clockAhead: [String: Int] = [:]
    /// Devices some of whose files couldn't be read.
    var damaged: Set<String> = []
    /// Another device uses a newer version.
    var newer = false
    /// This device took a new id (its data was copied from another one).
    var clone = false
    var recordsAdded = 0
    var filesRead = 0
    var filesWritten = 0
}

/// One sync group's engine (docs/history-sync.md): reads the other devices'
/// files, merges them into `sync_parts` and the history, writes this
/// device's changes, snapshots and `device.aks`, compacts. One run at a
/// time (`SyncService` holds the lock).
@MainActor
final class SyncEngine {
    let db: SyncDatabase
    let history: SyncHistory
    let keyStore: any SyncKeyStore
    var storage: any SyncStorage
    /// This Mac's destinations (for the directory and the fingerprint).
    var destinations: () -> [DestinationConfig]
    var deviceInfo: () -> (name: String, platform: String, app: String)
    var now: () -> Date = { Date() }
    /// "Merging N uploads from M devices..." on a first sync.
    var onProgress: ((_ uploads: Int, _ devices: Int) -> Void)?
    /// sync.json written without a conditional write is read back after
    /// this long to see whether another device won.
    var readBackDelay: Duration = .seconds(2)

    /// A snapshot after this many own segments since the last one.
    var segmentsPerSnapshot = 200
    static let snapshotInterval: TimeInterval = 7 * 86_400
    static let keepCoveredSegments: TimeInterval = 14 * 86_400
    static let damagedSkipAge: TimeInterval = 3600
    static let staleDeviceFolder: TimeInterval = 30 * 86_400

    init(db: SyncDatabase, history: SyncHistory, keyStore: any SyncKeyStore, storage: any SyncStorage,
         destinations: @escaping () -> [DestinationConfig], deviceInfo: @escaping () -> (name: String, platform: String, app: String)) {
        self.db = db
        self.history = history
        self.keyStore = keyStore
        self.storage = storage
        self.destinations = destinations
        self.deviceInfo = deviceInfo
    }

    // MARK: - State

    var isEnabled: Bool { db.string("enabled") == "1" }
    var syncID: String? { db.string("syncID") }
    var epoch: Int { Int(db.int("epoch") ?? 1) }
    var deviceID: String? { db.string("deviceID") }
    var destinationID: UUID? { db.string("destinationID").flatMap(UUID.init(uuidString:)) }
    private var lastSeq: Int { Int(db.int("lastSeq") ?? 0) }
    private var nowMS: Int64 { SyncHistory.ms(now()) }

    private var clock: SyncClock {
        get { SyncClock(lastU: db.int("lastU") ?? 0) }
        set { db.set("lastU", newValue.lastU) }
    }

    private func context() -> SyncHistory.Context {
        SyncHistory.Context(db: db, deviceID: deviceID ?? "", clock: clock, now: nowMS, destinations: destinations())
    }

    private func save(_ context: SyncHistory.Context) {
        clock = context.clock
    }

    // MARK: - Setup

    /// Turn On's probe: put, get, list and delete a file under
    /// `.aktar/sync/`.
    func probe() async throws {
        let key = SyncLayout.rootPrefix + "probe-" + ShortCode.make(length: 8)
        let body = Data("aktar".utf8)
        do {
            try await storage.put(key: key, data: body, onlyIfNew: false)
            guard try await storage.get(key: key, maxBytes: 1024)?.data == body else {
                throw SyncFailure.storage(String(localized: "The file Aktar wrote couldn\u{2019}t be read back."))
            }
            _ = try await storage.list(prefix: SyncLayout.rootPrefix)
            try await storage.delete(keys: [key])
        } catch let failure as SyncFailure {
            throw failure
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
    }

    /// `sync.json`, or nil when there's none.
    func readHeader() async throws -> SyncHeader? {
        let file: (data: Data, lastModified: Date?)?
        do {
            file = try await storage.get(key: SyncLayout.headerKey, maxBytes: SyncHeader.maxSize)
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        guard let file else { return nil }
        do {
            return try SyncHeader.decode(file.data)
        } catch SyncHeader.ReadError.newer {
            throw SyncFailure.newerHeader
        } catch {
            throw SyncFailure.damagedHeader
        }
    }

    /// Start: a new group with this passphrase, then the first sync.
    func create(passphrase: String, destinationID: UUID) async throws -> SyncReport {
        guard SyncCrypto.isLongEnough(passphrase) else { throw SyncFailure.wrongPassphrase }
        let syncID = SyncLayout.makeSyncID()
        let salt = SyncCrypto.randomBytes(SyncCrypto.saltLength)
        let key = await Self.deriveKey(passphrase: passphrase, salt: salt, iterations: SyncCrypto.iterations, syncID: syncID)
        let now = nowMS
        let header = SyncHeader(id: syncID, epoch: 1, salt: salt, check: SyncCrypto.checkValue(key: key, syncID: syncID, epoch: 1), createdAt: now, changedAt: now)
        try await writeHeader(header, creating: true)
        try begin(syncID: syncID, epoch: 1, key: key, destinationID: destinationID)
        return try await run()
    }

    /// Join with the passphrase (or a key from a QR transfer), then the
    /// first sync as a new device.
    func join(passphrase: String?, transferredKey: SyncKeyMaterial? = nil, destinationID: UUID) async throws -> SyncReport {
        guard let header = try await readHeader() else { throw SyncFailure.noGroup }
        let key: Data
        if let transferredKey, transferredKey.syncID == header.id, transferredKey.epoch == header.epoch,
           SyncCrypto.checkMatches(key: transferredKey.key, syncID: header.id, epoch: header.epoch, check: header.check) {
            key = transferredKey.key
        } else if let passphrase {
            key = await Self.deriveKey(passphrase: passphrase, salt: header.salt, iterations: header.iterations, syncID: header.id)
            guard SyncCrypto.checkMatches(key: key, syncID: header.id, epoch: header.epoch, check: header.check) else { throw SyncFailure.wrongPassphrase }
        } else {
            throw SyncFailure.wrongPassphrase
        }
        try begin(syncID: header.id, epoch: header.epoch, key: key, destinationID: destinationID)
        return try await run()
    }

    /// Verifies a passphrase against the group without joining.
    func verify(passphrase: String) async throws -> (header: SyncHeader, key: Data) {
        guard let header = try await readHeader() else { throw SyncFailure.reset }
        let key = await Self.deriveKey(passphrase: passphrase, salt: header.salt, iterations: header.iterations, syncID: header.id)
        guard SyncCrypto.checkMatches(key: key, syncID: header.id, epoch: header.epoch, check: header.check) else { throw SyncFailure.wrongPassphrase }
        return (header, key)
    }

    private func begin(syncID: String, epoch: Int, key: Data, destinationID: UUID) throws {
        db.wipe()
        try keyStore.save(SyncKeyMaterial(key: key, syncID: syncID, epoch: epoch))
        db.set("syncID", syncID)
        db.set("epoch", Int64(epoch))
        db.set("deviceID", SyncLayout.makeDeviceID())
        db.set("destinationID", destinationID.uuidString)
        db.set("lastSeq", 0)
        db.set("firstSync", "1")
        db.set("needsSnapshot", "1")
        db.set("enabled", "1")
        db.set("lastU", max(clock.lastU, 0))
    }

    /// Rejoin after a passphrase change elsewhere: the new key, a full
    /// snapshot in the new epoch, then on as before.
    func rejoin(passphrase: String) async throws -> SyncReport {
        let (header, key) = try await verify(passphrase: passphrase)
        guard header.id == syncID else { throw SyncFailure.reset }
        try keyStore.save(SyncKeyMaterial(key: key, syncID: header.id, epoch: header.epoch))
        db.set("epoch", Int64(header.epoch))
        db.set("needsSnapshot", "1")
        db.set("deviceInfoHash", nil as String?)
        db.set("paused", nil as String?)
        return try await run()
    }

    /// The key isn't here any more (a restored backup): join again as a
    /// new device, keeping the history.
    func rejoinAsNewDevice(passphrase: String) async throws -> SyncReport {
        guard let destinationID else { throw SyncFailure.notEnabled }
        return try await join(passphrase: passphrase, destinationID: destinationID)
    }

    static func deriveKey(passphrase: String, salt: Data, iterations: Int, syncID: String) async -> Data {
        await Task.detached(priority: .userInitiated) {
            SyncCrypto.dataKey(passphrase: passphrase, salt: salt, iterations: iterations, syncID: syncID)
        }.value
    }

    /// Writes `sync.json`. Creating: a conditional write where the storage
    /// has one (412: another device made it first); elsewhere exists, put,
    /// and a read back after 2 seconds.
    private func writeHeader(_ header: SyncHeader, creating: Bool) async throws {
        let data = header.encode()
        do {
            if creating, storage.conditionalWrites {
                do {
                    try await storage.put(key: SyncLayout.headerKey, data: data, onlyIfNew: true)
                } catch StorageError.alreadyExists {
                    throw SyncFailure.groupExists
                }
                return
            }
            if creating, try await storage.get(key: SyncLayout.headerKey, maxBytes: SyncHeader.maxSize) != nil {
                throw SyncFailure.groupExists
            }
            try await storage.put(key: SyncLayout.headerKey, data: data, onlyIfNew: false)
            try await Task.sleep(for: readBackDelay)
            guard let back = try await storage.get(key: SyncLayout.headerKey, maxBytes: SyncHeader.maxSize),
                  let read = try? SyncHeader.decode(back.data) else { throw SyncFailure.damagedHeader }
            if read.id != header.id || read.epoch != header.epoch || read.check != header.check {
                throw creating ? SyncFailure.groupExists : SyncFailure.passphraseChanged(by: nil)
            }
        } catch let failure as SyncFailure {
            throw failure
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
    }

    // MARK: - A run

    private struct DeviceFiles {
        var segments: [Int: [Int: BucketObject]] = [:]
        var snapshots: [Int: [Int: BucketObject]] = [:]
        var device: BucketObject?
        var folderKeys: [String] = []
        var allKeys: [String] = []
        var newest: Date?
    }

    /// `sync.json` is missing or has another id. A real reset deletes
    /// everything under `.aktar/sync/`, this device's own folder too, so
    /// when that folder still has files the storage we reach just isn't
    /// showing the group's header (a wrong endpoint or bucket, a proxy, a
    /// half-restored bucket): a storage error, never a reset
    /// (docs/history-sync.md, "Running a sync", step 1).
    private func confirmReset(syncID: String, deviceID: String) async throws {
        let own: [BucketObject]
        do {
            own = try await storage.list(prefix: SyncLayout.devicePrefix(syncID, deviceID))
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        guard own.isEmpty else {
            throw SyncFailure.storage(String(localized: "sync.json is missing there, but this device\u{2019}s sync files are still there. Check the destination\u{2019}s settings"))
        }
    }

    /// One sync (docs/history-sync.md, "Running a sync").
    func run() async throws -> SyncReport {
        guard isEnabled, let syncID, let deviceID else { throw SyncFailure.notEnabled }
        guard let material = keyStore.load(), material.syncID == syncID else { throw SyncFailure.noKey }
        let key = material.key
        var report = SyncReport()

        // 1. Header.
        guard let header = try await readHeader(), header.id == syncID else {
            try await confirmReset(syncID: syncID, deviceID: deviceID)
            throw SyncFailure.reset
        }
        if header.epoch != epoch || !SyncCrypto.checkMatches(key: key, syncID: syncID, epoch: header.epoch, check: header.check) {
            if material.epoch == header.epoch, SyncCrypto.checkMatches(key: material.key, syncID: syncID, epoch: header.epoch, check: header.check) {
                // Our own change landed but the state didn't: take it.
                db.set("epoch", Int64(header.epoch))
            } else {
                db.set("paused", "passphrase")
                throw SyncFailure.passphraseChanged(by: nil)
            }
        }
        let epoch = self.epoch

        // 2. List.
        let objects: [BucketObject]
        do {
            objects = try await storage.list(prefix: SyncLayout.groupPrefix(syncID))
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        var folders: [String: DeviceFiles] = [:]
        for object in objects {
            if object.key.hasSuffix("/") {
                let rest = object.key.dropFirst(SyncLayout.groupPrefix(syncID).count)
                if let device = rest.split(separator: "/").first, !device.isEmpty {
                    folders[String(device), default: DeviceFiles()].folderKeys.append(object.key)
                }
                continue
            }
            guard let (device, name) = SyncLayout.split(key: object.key, syncID: syncID) else { continue }
            var files = folders[device] ?? DeviceFiles()
            files.allKeys.append(object.key)
            if let modified = object.lastModified, modified > (files.newest ?? .distantPast) { files.newest = modified }
            switch SyncLayout.parse(name: name) {
            case .segment(let fileEpoch, let seq)?: files.segments[fileEpoch, default: [:]][seq] = object
            case .snapshot(let fileEpoch, let seq)?: files.snapshots[fileEpoch, default: [:]][seq] = object
            case .device?: files.device = object
            case nil: break
            }
            folders[device] = files
        }

        // 3. Clone check: a segment of ours above the last one we wrote,
        // other than a retry of the one being written.
        var myID = deviceID
        let ownMax = folders[myID]?.segments[epoch]?.keys.max() ?? 0
        let writing = Int(db.int("writingSeq") ?? -1)
        if ownMax > lastSeq && !(ownMax == lastSeq + 1 && writing == ownMax) {
            let oldID = myID
            myID = SyncLayout.makeDeviceID()
            db.set("deviceID", myID)
            // The other installation is now a device like any other; we
            // have its data up to what we wrote.
            db.setSeen(device: oldID, epoch: epoch, seq: lastSeq)
            db.set("lastSeq", 0)
            db.set("writingSeq", nil as String?)
            db.set("needsSnapshot", "1")
            db.set("lastSnapshotSeq", nil as String?)
            db.set("deviceInfoHash", nil as String?)
            report.clone = true
        }

        // Local changes first, so an edit made here is stamped before the
        // others' are merged over it.
        try readingHistory {
            try history.checkStore(db: db)
            try history.projectPending(db: db, deviceID: myID)
        }
        var context = context()
        do {
            try await history.detectChangesInBackground(&context)
        } catch is SyncHistory.DatabaseChanged {
            // A device was removed, or sync turned off, while reading.
            guard isEnabled, self.syncID == syncID, self.deviceID == myID else { throw SyncFailure.notEnabled }
            context = self.context()
            try readingHistory { try history.detectChanges(&context) }
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        save(context)

        // Removed by another device?
        if let removal = db.rows(type: "device", id: myID)["deleted"] {
            throw SyncFailure.removed(by: db.device(removal.part.d)?.name)
        }

        // Device info of the others.
        for (device, files) in folders where device != myID {
            var known = db.device(device) ?? SyncDatabase.Device(id: device, name: "", platform: "", app: "", lastSeen: nil, left: false, removed: false, infoAt: nil)
            known.lastSeen = files.newest
            if let file = files.device {
                let stamp = file.lastModified.map(SyncHistory.ms) ?? -1
                if known.infoAt != stamp || known.name.isEmpty {
                    let path = SyncLayout.path(syncID: syncID, deviceID: device, name: SyncLayout.deviceName)
                    if let data = try? await storage.get(key: file.key, maxBytes: SyncCrypto.maxDeviceFile)?.data,
                       let opened = try? SyncCrypto.open(key: key, path: path, bytes: data, expectType: .device),
                       let info = try? SyncDeviceInfo.decode(opened.plaintext) {
                        known.name = info.name
                        known.platform = info.platform
                        known.app = info.app
                        known.left = info.left
                        known.infoAt = stamp
                    }
                }
            }
            if db.rows(type: "device", id: device)["deleted"] != nil { known.removed = true }
            db.putDevice(known)
        }

        // 4. Read the other devices.
        let isFirstSync = db.string("firstSync") == "1"
        let others = folders.keys.filter { $0 != myID && db.rows(type: "device", id: $0)["deleted"] == nil }.sorted()
        if isFirstSync || db.allSeen(epoch: epoch).isEmpty {
            onProgress?(recordCount(), others.count)
            // The newest snapshot of the whole group first: its covers
            // say what it already holds.
            var newest: (device: String, seq: Int, object: BucketObject)?
            for device in others {
                for (seq, object) in folders[device]?.snapshots[epoch] ?? [:]
                where (object.lastModified ?? .distantPast) > (newest?.object.lastModified ?? .distantPast) || newest == nil {
                    newest = (device, seq, object)
                }
            }
            if let newest {
                _ = await readFile(newest.object, device: newest.device, name: .snapshot(epoch: epoch, seq: newest.seq), key: key, syncID: syncID, epoch: epoch, report: &report, coversAsSeen: true, myID: myID)
            }
        }
        for device in others {
            guard let files = folders[device] else { continue }
            await readDevice(device, files: files, key: key, syncID: syncID, epoch: epoch, report: &report, myID: myID)
            if isFirstSync { onProgress?(recordCount(), others.count) }
        }
        if let removal = db.rows(type: "device", id: myID)["deleted"] {
            throw SyncFailure.removed(by: db.device(removal.part.d)?.name)
        }

        // Same-name tags and collections; the first sync's dedupe.
        context = self.context()
        var touched = history.mergeSameNameGroups(&context)
        if isFirstSync { touched += history.dedupe(&context) }
        save(context)
        // Everything merged (and what waited for an upload or group that
        // has arrived since) into the history.
        _ = touched
        try readingHistory { try history.projectPending(db: db, deviceID: myID) }
        history.rememberStore(db: db)

        // 5. Write.
        let ownFiles = folders[myID] ?? DeviceFiles()
        if let snapshotSeq = db.int("lastSnapshotSeq"), Int(db.int("lastSnapshotEpoch") ?? 0) == epoch,
           ownFiles.snapshots[epoch]?[Int(snapshotSeq)] == nil {
            // Self-healing: our latest snapshot is gone.
            db.set("needsSnapshot", "1")
        }
        var compacted = false
        if db.string("needsSnapshot") == "1" || isFirstSync {
            // A full snapshot, not segments.
            try await writeSnapshot(key: key, syncID: syncID, epoch: epoch, deviceID: myID, report: &report)
            compacted = true
        } else {
            try await writeSegments(key: key, syncID: syncID, epoch: epoch, deviceID: myID, report: &report)
        }

        // 6. device.aks, compaction, clean up.
        try await writeDeviceInfoIfDue(key: key, syncID: syncID, epoch: epoch, deviceID: myID, present: ownFiles.device != nil, left: false)
        if compactionDue() {
            try await writeSnapshot(key: key, syncID: syncID, epoch: epoch, deviceID: myID, report: &report)
            compacted = true
        }
        if compacted {
            await cleanUp(folders: folders, syncID: syncID, epoch: epoch, deviceID: myID)
        }

        db.set("firstSync", nil as String?)
        db.set("paused", nil as String?)
        db.set("lastSyncAt", nowMS)
        db.set("lastError", nil as String?)
        return report
    }

    /// The history on this Mac couldn't be read or saved: the run stops
    /// before anything is stamped or written, and is tried again later like
    /// one whose storage couldn't be reached.
    private func readingHistory(_ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
    }

    private func recordCount() -> Int {
        db.index(type: "record").values.filter { !$0.deleted }.count
    }

    private func readDevice(_ device: String, files: DeviceFiles, key: Data, syncID: String, epoch: Int, report: inout SyncReport, myID: String) async {
        let segments = files.segments[epoch] ?? [:]
        let snapshots = files.snapshots[epoch] ?? [:]
        var seen = db.seen(device: device, epoch: epoch)?.seq
        let sortedSeqs = segments.keys.sorted()
        // Unknown, or the first needed segment is gone (compacted away):
        // the device's newest snapshot first.
        let firstNeeded = sortedSeqs.first { $0 > (seen ?? 0) }
        if seen == nil || (firstNeeded != nil && firstNeeded! != seen! + 1) || (firstNeeded == nil && (snapshots.keys.max() ?? -1) > (seen ?? -1)) {
            if let snapshotSeq = snapshots.keys.max(), snapshotSeq > (seen ?? -1), let object = snapshots[snapshotSeq] {
                switch await readFile(object, device: device, name: .snapshot(epoch: epoch, seq: snapshotSeq), key: key, syncID: syncID, epoch: epoch, report: &report, coversAsSeen: false, myID: myID) {
                case .ok, .skipped: seen = snapshotSeq
                case .newer: return
                case .damaged: break
                }
            }
            if seen == nil { seen = 0 }
        }
        for seq in sortedSeqs where seq > (seen ?? 0) {
            guard let object = segments[seq] else { continue }
            switch await readFile(object, device: device, name: .segment(epoch: epoch, seq: seq), key: key, syncID: syncID, epoch: epoch, report: &report, coversAsSeen: false, myID: myID) {
            case .ok, .skipped:
                seen = seq
            case .newer:
                return
            case .damaged:
                let age = now().timeIntervalSince(object.lastModified ?? now())
                guard age > Self.damagedSkipAge, sortedSeqs.contains(where: { $0 > seq }) else { return }
                // Skipped for good: the device's snapshot if it covers it,
                // else carry on and remember the gap.
                report.damaged.insert(device)
                db.set("damaged:\(device)", "1")
                if let snapshotSeq = snapshots.keys.filter({ $0 >= seq }).max(), let snapshot = snapshots[snapshotSeq],
                   await readFile(snapshot, device: device, name: .snapshot(epoch: epoch, seq: snapshotSeq), key: key, syncID: syncID, epoch: epoch, report: &report, coversAsSeen: false, myID: myID) == .ok {
                    seen = snapshotSeq
                } else {
                    db.setSeen(device: device, epoch: epoch, seq: seq)
                    seen = seq
                }
            }
        }
        if db.string("damaged:\(device)") == "1" {
            // Until the device writes a snapshot that covers the gap.
            if let snapshotSeq = snapshots.keys.max(), snapshotSeq >= (seen ?? 0), db.seen(device: device, epoch: epoch)?.snapshot == snapshotSeq {
                db.set("damaged:\(device)", nil as String?)
            } else {
                report.damaged.insert(device)
            }
        }
    }

    private enum ReadOutcome: Equatable { case ok, skipped, newer, damaged }

    /// Downloads, opens and merges one file in one transaction with its
    /// `seen` advance. A failure leaves `seen` where it was.
    private func readFile(_ object: BucketObject, device: String, name: SyncLayout.FileName, key: Data, syncID: String, epoch: Int,
                          report: inout SyncReport, coversAsSeen: Bool, myID: String) async -> ReadOutcome {
        let fileName: String
        let seq: Int
        let max: Int
        switch name {
        case .segment(_, let s): fileName = SyncLayout.segmentName(epoch: epoch, seq: s); seq = s; max = SyncCrypto.maxSegmentFile
        case .snapshot(_, let s): fileName = SyncLayout.snapshotName(epoch: epoch, seq: s); seq = s; max = SyncCrypto.maxSnapshotFile
        case .device: return .skipped
        }
        let path = SyncLayout.path(syncID: syncID, deviceID: device, name: fileName)
        guard object.size <= Int64(max) else { return .damaged }
        let data: Data
        do {
            guard let file = try await storage.get(key: object.key, maxBytes: max) else { return .damaged }
            data = file.data
        } catch {
            return .damaged
        }
        report.filesRead += 1
        let contents: SyncFileContents
        do {
            let opened = try SyncCrypto.open(key: key, path: path, bytes: data, expectType: name.type, expectEpoch: epoch)
            if case .segment = name, opened.plaintext.count > SyncCrypto.maxSegmentPlaintext { return .damaged }
            contents = try SyncFileContents.decode(opened.plaintext, expectType: name.type == .segment ? "segment" : "snapshot", device: device, seq: seq, epoch: epoch)
        } catch SyncCrypto.OpenError.notAktar {
            db.setSeen(device: device, epoch: epoch, seq: seq)
            return .skipped
        } catch SyncCrypto.OpenError.newer {
            report.newer = true
            return .newer
        } catch {
            return .damaged
        }
        let entities = SyncMergeState.parse(contents.entities)
        let isSnapshot = name.type == .snapshot
        let db = self.db
        let (changed, stamps) = db.merge(entities, remote: true) {
            db.setSeen(device: device, epoch: epoch, seq: seq, snapshot: isSnapshot ? seq : nil)
            if coversAsSeen {
                for (other, covered) in contents.covers where other != myID {
                    db.setSeen(device: other, epoch: epoch, seq: covered)
                }
            }
        }
        var clock = self.clock
        let nowMS = self.nowMS
        for stamp in stamps where !clock.observe(stamp.u, now: nowMS) {
            let hours = Int(((Double(stamp.u - nowMS) / 3_600_000)).rounded())
            report.clockAhead[stamp.d] = Swift.max(report.clockAhead[stamp.d] ?? 0, hours)
        }
        self.clock = clock
        // What can't be brought into the history now stays pending; the run
        // tries once more after the last file, and stops when that fails.
        let added = try? history.project(changed, db: db, deviceID: myID)
        report.recordsAdded += added?.count ?? 0
        return .ok
    }

    // MARK: - Writing

    private func ownPath(_ syncID: String, _ deviceID: String, _ name: String) -> (key: String, path: String) {
        (SyncLayout.devicePrefix(syncID, deviceID) + name, SyncLayout.path(syncID: syncID, deviceID: deviceID, name: name))
    }

    private static func group(_ entities: [SyncEntity]) -> [String: [SyncJSON]] {
        var out: [String: [SyncJSON]] = [:]
        for entity in entities { out[entity.type, default: []].append(entity.json) }
        return out
    }

    /// The dirty parts as segments of at most 1 MiB of plaintext each.
    private func writeSegments(key: Data, syncID: String, epoch: Int, deviceID: String, report: inout SyncReport) async throws {
        let dirty = db.dirtyEntities()
        guard !dirty.isEmpty else { return }
        var chunks: [[SyncEntity]] = [[]]
        var size = 0
        let budget = SyncCrypto.maxSegmentPlaintext - 4096
        for entity in dirty {
            let entitySize = entity.json.canonicalData.count + 1
            if size + entitySize > budget, !chunks[chunks.count - 1].isEmpty {
                chunks.append([])
                size = 0
            }
            chunks[chunks.count - 1].append(entity)
            size += entitySize
        }
        for chunk in chunks {
            let seq = lastSeq + 1
            db.set("writingSeq", Int64(seq))
            let contents = SyncFileContents(type: "segment", device: deviceID, seq: seq, epoch: epoch, at: nowMS, covers: [:], entities: Self.group(chunk))
            let name = SyncLayout.segmentName(epoch: epoch, seq: seq)
            let (objectKey, path) = ownPath(syncID, deviceID, name)
            let sealed = try SyncCrypto.seal(key: key, path: path, type: .segment, epoch: epoch, json: contents.json())
            do {
                try await storage.put(key: objectKey, data: sealed, onlyIfNew: false)
            } catch {
                throw SyncFailure.storage(error.localizedDescription)
            }
            db.set("lastSeq", Int64(seq))
            db.set("writingSeq", nil as String?)
            db.clearDirty(chunk)
            db.set("segmentsSinceSnapshot", (db.int("segmentsSinceSnapshot") ?? 0) + 1)
            db.set("wroteSinceSnapshot", "1")
            report.filesWritten += 1
        }
    }

    /// A snapshot of everything this device knows, named after its last
    /// segment.
    private func writeSnapshot(key: Data, syncID: String, epoch: Int, deviceID: String, report: inout SyncReport) async throws {
        let entities = db.allEntities()
        let dirty = db.dirtyEntities()
        var covers = db.allSeen(epoch: epoch)
        covers[deviceID] = lastSeq
        let seq = lastSeq
        let contents = SyncFileContents(type: "snapshot", device: deviceID, seq: seq, epoch: epoch, at: nowMS, covers: covers, entities: Self.group(entities))
        let name = SyncLayout.snapshotName(epoch: epoch, seq: seq)
        let (objectKey, path) = ownPath(syncID, deviceID, name)
        let json = contents.json()
        let sealed = try await Task.detached(priority: .utility) {
            try SyncCrypto.seal(key: key, path: path, type: .snapshot, epoch: epoch, json: json)
        }.value
        guard sealed.count <= SyncCrypto.maxSnapshotFile else {
            throw SyncFailure.storage(String(localized: "The history is too large to sync."))
        }
        do {
            try await storage.put(key: objectKey, data: sealed, onlyIfNew: false)
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        db.clearDirty(dirty)
        db.set("lastSnapshotSeq", Int64(seq))
        db.set("lastSnapshotEpoch", Int64(epoch))
        db.set("lastSnapshotAt", nowMS)
        db.set("lastSnapshotKey", objectKey)
        db.set("segmentsSinceSnapshot", 0)
        db.set("wroteSinceSnapshot", nil as String?)
        db.set("needsSnapshot", nil as String?)
        report.filesWritten += 1
    }

    private func compactionDue() -> Bool {
        if db.string("needsSnapshot") == "1" { return true }
        if (db.int("segmentsSinceSnapshot") ?? 0) >= Int64(segmentsPerSnapshot) { return true }
        if db.string("wroteSinceSnapshot") == "1", let at = db.int("lastSnapshotAt"),
           now().timeIntervalSince(SyncHistory.date(at)) > Self.snapshotInterval { return true }
        return false
    }

    /// `device.aks` when it's missing, a day old, or what it says changed.
    private func writeDeviceInfoIfDue(key: Data, syncID: String, epoch: Int, deviceID: String, present: Bool, left: Bool) async throws {
        let info = deviceInfo()
        let hash = "\(info.name)|\(info.platform)|\(info.app)|\(left)|\(epoch)"
        let lastAt = db.int("deviceInfoAt").map(SyncHistory.date) ?? .distantPast
        guard !present || db.string("deviceInfoHash") != hash || now().timeIntervalSince(lastAt) > 86_400 else { return }
        let device = SyncDeviceInfo(name: info.name, platform: info.platform, app: info.app, at: nowMS, left: left)
        let (objectKey, path) = ownPath(syncID, deviceID, SyncLayout.deviceName)
        let sealed = try SyncCrypto.seal(key: key, path: path, type: .device, epoch: epoch, json: device.json())
        do {
            try await storage.put(key: objectKey, data: sealed, onlyIfNew: false)
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        db.set("deviceInfoHash", hash)
        db.set("deviceInfoAt", nowMS)
    }

    // MARK: - Clean up

    /// After a snapshot: its predecessors, covered segments older than 14
    /// days, files of older epochs, and the folders of devices that left or
    /// were removed once covered, or that have had nothing in this epoch for
    /// 30 days. Failures are left for next time.
    private func cleanUp(folders: [String: DeviceFiles], syncID: String, epoch: Int, deviceID: String) async {
        guard let snapshotKey = db.string("lastSnapshotKey"), Int(db.int("lastSnapshotEpoch") ?? 0) == epoch else { return }
        let snapshotSeq = Int(db.int("lastSnapshotSeq") ?? 0)
        var doomed: [String] = []
        let now = now()
        if let own = folders[deviceID] {
            for (fileEpoch, snapshots) in own.snapshots {
                for (_, object) in snapshots where object.key != snapshotKey && fileEpoch <= epoch {
                    doomed.append(object.key)
                }
            }
            for (fileEpoch, segments) in own.segments {
                for (seq, object) in segments {
                    if fileEpoch < epoch {
                        doomed.append(object.key)
                    } else if fileEpoch == epoch, seq <= snapshotSeq,
                              now.timeIntervalSince(object.lastModified ?? now) > Self.keepCoveredSegments {
                        doomed.append(object.key)
                    }
                }
            }
        }
        let seen = db.allSeen(epoch: epoch)
        for (device, files) in folders where device != deviceID {
            let known = db.device(device)
            let gone = known?.left == true || known?.removed == true || db.rows(type: "device", id: device)["deleted"] != nil
            let lastSegment = files.segments[epoch]?.keys.max() ?? 0
            let covered = (seen[device] ?? -1) >= lastSegment
            let hasCurrent = files.segments[epoch] != nil || files.snapshots[epoch] != nil
            let stale = !hasCurrent && now.timeIntervalSince(files.newest ?? now) > Self.staleDeviceFolder
            if (gone && covered) || stale {
                doomed += files.allKeys + files.folderKeys + [SyncLayout.devicePrefix(syncID, device)]
                if stale || gone { db.removeDevice(device) }
            }
        }
        guard !doomed.isEmpty else { return }
        try? await storage.delete(keys: Array(Set(doomed)))
    }

    // MARK: - Managing

    /// Settings > Sync > Change Passphrase (docs/history-sync.md,
    /// "Changing the passphrase").
    func changePassphrase(current: String, new newPassphrase: String) async throws {
        guard SyncCrypto.isLongEnough(newPassphrase) else { throw SyncFailure.wrongPassphrase }
        guard let syncID, let deviceID else { throw SyncFailure.notEnabled }
        let (header, _) = try await verify(passphrase: current)
        guard header.id == syncID else { throw SyncFailure.reset }
        var report = SyncReport()
        _ = try await run()
        let newEpoch = header.epoch + 1
        let salt = SyncCrypto.randomBytes(SyncCrypto.saltLength)
        let key = await Self.deriveKey(passphrase: newPassphrase, salt: salt, iterations: SyncCrypto.iterations, syncID: syncID)
        try await writeSnapshot(key: key, syncID: syncID, epoch: newEpoch, deviceID: deviceID, report: &report)
        try await writeDeviceInfoIfDue(key: key, syncID: syncID, epoch: newEpoch, deviceID: deviceID, present: false, left: false)
        let newHeader = SyncHeader(id: syncID, epoch: newEpoch, salt: salt, check: SyncCrypto.checkValue(key: key, syncID: syncID, epoch: newEpoch),
                                   createdAt: header.createdAt, changedAt: nowMS)
        try await writeHeader(newHeader, creating: false)
        try keyStore.save(SyncKeyMaterial(key: key, syncID: syncID, epoch: newEpoch))
        db.set("epoch", Int64(newEpoch))
        db.set("lastSnapshotEpoch", Int64(newEpoch))
        // Every file of an older epoch, in every device folder.
        if let objects = try? await storage.list(prefix: SyncLayout.groupPrefix(syncID)) {
            let old = objects.filter { object in
                guard let (_, name) = SyncLayout.split(key: object.key, syncID: syncID) else { return false }
                switch SyncLayout.parse(name: name) {
                case .segment(let fileEpoch, _)?, .snapshot(let fileEpoch, _)?: return fileEpoch < newEpoch
                default: return false
                }
            }.map(\.key)
            if !old.isEmpty { try? await storage.delete(keys: old) }
        }
    }

    /// Remove: a `device` tombstone in this device's next segment.
    func removeDevice(_ id: String) {
        var context = context()
        history.writeDeleted(type: "device", id: id, v: .object([:]), context: &context)
        save(context)
        if var device = db.device(id) {
            device.removed = true
            db.putDevice(device)
        }
    }

    /// Turn Off here: `device.aks` says `left`, then everything local goes
    /// (key, ids, seen table, stamps); the history stays.
    func turnOff(announce: Bool = true) async {
        if announce, let syncID, let deviceID, let material = keyStore.load() {
            var report = SyncReport()
            try? await writeSegments(key: material.key, syncID: syncID, epoch: epoch, deviceID: deviceID, report: &report)
            try? await writeDeviceInfoIfDue(key: material.key, syncID: syncID, epoch: epoch, deviceID: deviceID, present: false, left: true)
        }
        forget()
    }

    /// Local state only.
    func forget() {
        keyStore.delete()
        db.wipe()
    }

    /// Delete Sync Data: everything under `.aktar/sync/`, for good (never
    /// through the trash), then off here.
    func reset() async throws {
        let objects: [BucketObject]
        do {
            objects = try await storage.list(prefix: SyncLayout.rootPrefix)
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        var keys = objects.map(\.key).filter(SyncLayout.isSyncKey)
        // The header last, so other devices see "reset" only once the rest is gone.
        keys.removeAll { $0 == SyncLayout.headerKey }
        let folders = Set(keys.compactMap { key -> String? in
            guard !key.hasSuffix("/"), let slash = key.lastIndex(of: "/") else { return nil }
            return String(key[...slash])
        })
        do {
            try await storage.delete(keys: keys + Array(folders))
            try await storage.delete(keys: [SyncLayout.headerKey])
            try? await storage.delete(keys: [SyncLayout.rootPrefix])
        } catch {
            throw SyncFailure.storage(error.localizedDescription)
        }
        forget()
    }
}
