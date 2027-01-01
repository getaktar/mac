import CryptoKit
import Foundation
import SwiftData

/// The bridge between sync parts and the history (docs/history-sync.md,
/// "Entities and parts"): what each part's `v` is for a record, tag,
/// collection, membership and destination of this Mac, finding local
/// changes, and bringing merged parts into the history.
///
/// Local changes are found by comparison rather than by stamping every
/// write site: each part row keeps `k`, the hash of the history's value when
/// the part was last written or applied here. A history value whose hash
/// differs was changed here since, and gets a new stamp. That catches every
/// way the history changes (uploads, Replace File, moves, the trash,
/// sweeps, the Library) without touching each of them.
@MainActor
final class SyncHistory {
    let modelContext: ModelContext
    let library: LibraryStore?
    /// A record went from the history because of a merged tombstone: its
    /// local thumbnail and image text go too.
    var onRecordRemoved: ((UUID) -> Void)?
    /// `mergedInto`: the record `from` is now `to`.
    var onRecordRedirected: ((UUID, UUID) -> Void)?

    init(modelContext: ModelContext, library: LibraryStore?) {
        self.modelContext = modelContext
        self.library = library
        openedStore = (try? HistoryStoreMark.read(modelContext.container))?.id
    }

    // MARK: - A history that was replaced

    /// The store `modelContext` has open, as its file said at launch.
    private var openedStore: String?

    /// Before the history is compared: is it still the one `db` knows? When
    /// it isn't (its file was missing or empty at launch, or came back from
    /// an older backup), what it lacks wasn't deleted here. Every part is
    /// then applied again, which brings the history back, instead of each
    /// missing upload going to the other devices as a deletion
    /// (docs/history-sync.md, "A history that was replaced").
    ///
    /// Throws when the file can't be read, or was swapped while it's open:
    /// what the app has open is then not what the next launch finds.
    func checkStore(db: SyncDatabase) throws {
        guard let mark = try HistoryStoreMark.read(modelContext.container) else { return }
        guard mark.id == openedStore ?? mark.id else { throw CocoaError(.fileReadNoSuchFile) }
        openedStore = mark.id
        let replaced: Bool
        if let id = db.string("historyStore") {
            replaced = !mark.continues(HistoryStoreMark(id: id, lastRow: db.int("historyLastRow")))
        } else {
            // Synced before marks were kept: only an empty history tells.
            try beforeFetch?(UploadRecord.self)
            replaced = try modelContext.fetchCount(FetchDescriptor<UploadRecord>()) == 0
                && db.index(type: "record").values.contains { !$0.deleted && ($0.k["file"] ?? nil) != nil }
        }
        db.transaction {
            if replaced { db.applyAgain() }
            remember(mark, db: db)
        }
    }

    /// After merged uploads went into the history: the rows they got.
    func rememberStore(db: SyncDatabase) {
        guard let mark = try? HistoryStoreMark.read(modelContext.container), mark.id == openedStore else { return }
        db.transaction { remember(mark, db: db) }
    }

    private func remember(_ mark: HistoryStoreMark, db: SyncDatabase) {
        if db.string("historyStore") != mark.id { db.set("historyStore", mark.id) }
        if db.int("historyLastRow") != mark.lastRow { db.set("historyLastRow", mark.lastRow) }
    }

    // MARK: - Field mapping

    /// `file.v`'s fields (docs/history-sync.md, the table under `record`).
    nonisolated static let fileFields: [String] = [
        "localFilename", "objectKey", "publicURL", "destinationID", "destinationName", "mimeType", "byteSize", "createdAt",
        "expiresAt", "remoteDeletedAt", "replacedAt", "contentHash", "sharePageKey", "sharePageClosed", "trashedAt", "trashKey",
        "encryptionKey", "encryptionSalt", "watchedFolderID", "watchedFolderName", "requestID", "requestTitle", "requestNote",
        "importSource", "deletionURL", "thumbnailURL", "origin", "mirrorCopies", "fallbackFrom", "captureId",
        "transcriptKey", "transcriptLang",
    ]

    nonisolated static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1000) }

    nonisolated static func fileValue(_ record: UploadRecord) -> SyncJSON {
        var object: [String: SyncJSON] = [
            "localFilename": .string(record.localFilename),
            "objectKey": .string(record.objectKey),
            "publicURL": .string(record.publicURLString),
            "destinationID": .string(record.destinationID.uuidString),
            "destinationName": .string(record.destinationName),
            "mimeType": .string(record.mimeType),
            "byteSize": .int(Int64(record.byteSize)),
            "createdAt": .int(ms(record.createdAt)),
        ]
        func put(_ key: String, _ value: String?) { if let value { object[key] = .string(value) } }
        func put(_ key: String, _ value: Date?) { if let value { object[key] = .int(ms(value)) } }
        put("expiresAt", record.expiresAt)
        put("remoteDeletedAt", record.remoteDeletedAt)
        put("replacedAt", record.replacedAt)
        put("contentHash", record.contentHash)
        put("sharePageKey", record.sharePageKey)
        if let closed = record.sharePageClosed { object["sharePageClosed"] = .bool(closed) }
        put("trashedAt", record.trashedAt)
        put("trashKey", record.trashKey)
        put("encryptionKey", record.encryptionKey)
        put("encryptionSalt", record.encryptionSalt)
        put("watchedFolderID", record.watchedFolderID?.uuidString)
        put("watchedFolderName", record.watchedFolderName)
        put("requestID", record.requestID)
        put("requestTitle", record.requestTitle)
        put("requestNote", record.requestNote)
        put("importSource", record.importSource)
        put("deletionURL", record.deletionURL)
        put("thumbnailURL", record.thumbnailURL)
        put("origin", record.origin)
        // docs/mirror-destinations.md: informational, so older apps that
        // keep the raw `v` lose nothing.
        let copies = record.mirrorCopies
        if !copies.isEmpty { object["mirrorCopies"] = .array(copies.map(mirrorCopyValue)) }
        put("fallbackFrom", record.fallbackFrom)
        put("captureId", record.captureId)
        put("transcriptKey", record.transcriptKey)
        put("transcriptLang", record.transcriptLang)
        return .object(object)
    }

    /// The required fields of `file.v`, or nil when it can't be shown.
    struct FileRequired {
        var objectKey: String
        var publicURL: String
        var destinationID: UUID
        var createdAt: Int64
    }

    static func required(_ v: SyncJSON?) -> FileRequired? {
        guard let v, let objectKey = v["objectKey"]?.stringValue, let publicURL = v["publicURL"]?.stringValue,
              let destination = v["destinationID"]?.stringValue.flatMap(UUID.init(uuidString:)),
              let createdAt = v["createdAt"]?.intValue else { return nil }
        return FileRequired(objectKey: objectKey, publicURL: publicURL, destinationID: destination, createdAt: createdAt)
    }

    /// Writes `file.v` into a record. Every field but the required ones:
    /// a wrong type means unset.
    static func apply(file v: SyncJSON, to record: UploadRecord, required: FileRequired) {
        func string(_ key: String) -> String? { v[key]?.stringValue }
        func date(_ key: String) -> Date? { v[key]?.intValue.map(Self.date) }
        record.objectKey = required.objectKey
        record.publicURLString = required.publicURL
        record.destinationID = required.destinationID
        record.createdAt = Self.date(required.createdAt)
        record.localFilename = string("localFilename") ?? (required.objectKey as NSString).lastPathComponent
        record.destinationName = string("destinationName") ?? ""
        record.mimeType = string("mimeType") ?? "application/octet-stream"
        record.byteSize = v["byteSize"]?.intValue.map { Int(clamping: $0) } ?? 0
        record.expiresAt = date("expiresAt")
        record.remoteDeletedAt = date("remoteDeletedAt")
        record.replacedAt = date("replacedAt")
        record.contentHash = string("contentHash")
        record.sharePageKey = string("sharePageKey")
        record.sharePageClosed = v["sharePageClosed"]?.boolValue
        record.trashedAt = date("trashedAt")
        record.trashKey = string("trashKey")
        record.encryptionKey = string("encryptionKey")
        record.encryptionSalt = string("encryptionSalt")
        record.watchedFolderID = string("watchedFolderID").flatMap(UUID.init(uuidString:))
        record.watchedFolderName = string("watchedFolderName")
        record.requestID = string("requestID")
        record.requestTitle = string("requestTitle")
        record.requestNote = string("requestNote")
        record.importSource = string("importSource")
        record.deletionURL = string("deletionURL")
        record.thumbnailURL = string("thumbnailURL")
        record.origin = string("origin")
        record.mirrorCopies = v["mirrorCopies"]?.arrayValue?.compactMap(mirrorCopy) ?? []
        record.fallbackFrom = string("fallbackFrom")
        record.captureId = string("captureId")
        record.transcriptKey = string("transcriptKey")
        record.transcriptLang = string("transcriptLang")
    }

    nonisolated static func mirrorCopyValue(_ copy: MirrorCopy) -> SyncJSON {
        var object: [String: SyncJSON] = [
            "destinationId": .string(copy.destinationId),
            "destinationName": .string(copy.destinationName),
            "status": .string(copy.status.rawValue),
        ]
        if let key = copy.objectKey { object["objectKey"] = .string(key) }
        if let url = copy.url { object["url"] = .string(url) }
        if let error = copy.error { object["error"] = .string(error) }
        return .object(object)
    }

    /// A copy with a wrong type in a required field is left out.
    static func mirrorCopy(_ v: SyncJSON) -> MirrorCopy? {
        guard let id = v["destinationId"]?.stringValue,
              let status = v["status"]?.stringValue.flatMap(MirrorCopy.Status.init(rawValue:)) else { return nil }
        return MirrorCopy(
            destinationId: id,
            destinationName: v["destinationName"]?.stringValue ?? "",
            objectKey: v["objectKey"]?.stringValue,
            url: v["url"]?.stringValue,
            status: status,
            error: v["error"]?.stringValue
        )
    }

    nonisolated static func starValue(_ record: UploadRecord) -> SyncJSON? {
        guard record.starredAt != nil || record.starUpdatedAt != nil else { return nil }
        return .bool(record.starredAt != nil)
    }

    nonisolated static func noteValue(_ record: UploadRecord) -> SyncJSON? {
        guard record.note != nil || record.noteUpdatedAt != nil else { return nil }
        return .string(record.note ?? "")
    }

    nonisolated static func linkValue(_ link: ShortLink) -> SyncJSON {
        var object: [String: SyncJSON] = [
            "id": .string(link.id.uuidString),
            "provider": .string(link.provider),
            "providerName": .string(link.providerName),
            "shortUrl": .string(link.shortUrl),
            "targetUrl": .string(link.targetUrl),
            "createdAt": .int(ms(link.createdAt)),
            "status": .string(link.statusRaw),
        ]
        if let providerId = link.providerId { object["providerId"] = .string(providerId) }
        if let domain = link.domain { object["domain"] = .string(domain) }
        if let expiresAt = link.expiresAt { object["expiresAt"] = .int(ms(expiresAt)) }
        return .object(object)
    }

    nonisolated static func linksValue(_ links: [ShortLink]) -> SyncJSON {
        .array(links.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }.map(linkValue))
    }

    nonisolated static func groupInfo(name: String, foldedName: String, createdAt: Date, color: String?) -> SyncJSON {
        var object: [String: SyncJSON] = ["name": .string(name), "foldedName": .string(foldedName), "createdAt": .int(ms(createdAt))]
        if let color { object["color"] = .string(color) }
        return .object(object)
    }

    nonisolated static func membershipID(kind: String, groupID: UUID, uploadID: UUID) -> String {
        "\(kind):\(groupID.uuidString):\(uploadID.uuidString)"
    }

    nonisolated static func destinationInfo(_ destination: DestinationConfig) -> SyncJSON {
        ["fp": .string(SyncFingerprint.fingerprint(destination)), "name": .string(destination.name), "kind": .string(SyncFingerprint.kind(of: destination.preset.rawValue))]
    }

    /// The hash kept in `k`.
    nonisolated static func hash(_ value: SyncJSON) -> String {
        let digest = SHA256.hash(data: value.canonicalData)
        return Data(digest.prefix(16)).syncHex
    }

    /// The raw `v` a local edit writes: the stored object with the known
    /// fields overwritten (unknown ones a newer app added are kept).
    static func merged(raw: SyncJSON?, local: SyncJSON, knownFields: [String]?) -> SyncJSON {
        guard let knownFields, case .object(var object)? = raw, case .object(let fields) = local else { return local }
        for key in knownFields { object[key] = fields[key] }
        for (key, value) in fields { object[key] = value }
        return .object(object)
    }

    // MARK: - Local changes

    struct Context {
        var db: SyncDatabase
        var deviceID: String
        var clock: SyncClock
        var now: Int64
        var destinations: [DestinationConfig]
    }

    private struct LocalPart: Sendable {
        var type: String
        var id: String
        var name: String
        var value: SyncJSON
        var knownFields: [String]?
        var hash = ""
    }

    /// What a pass over the whole history found, as plain values: it can be
    /// made in the background, in a context of its own.
    private struct Scan: Sendable {
        /// The parts whose value isn't the one `k` was made from.
        var changed: [LocalPart] = []
        /// Records from before sync: they get this device's id.
        var withoutOrigin: [UUID] = []
        /// Tags and collections deleted here.
        var deletedGroups: [(type: String, id: String)] = []
        /// In the history before (they have a `k`), and not any more.
        var missingRecords: [String] = []
        var indexes: [String: [String: SyncDatabase.Index]] = [:]
    }

    /// Asked before each fetch; tests throw from it to make one fail.
    nonisolated(unsafe) var beforeFetch: (@Sendable (any PersistentModel.Type) throws -> Void)?

    private func fetch<T: PersistentModel>(_ descriptor: FetchDescriptor<T>) throws -> [T] {
        try beforeFetch?(T.self)
        return try modelContext.fetch(descriptor)
    }

    /// Stamps every history value that changed here since it was last
    /// written or applied (and every one that has no part yet: the first
    /// sync), marking it dirty. Returns how many parts were stamped.
    ///
    /// Throws, with nothing stamped, when any of the history can't be read:
    /// what's missing from a failed fetch would look deleted, and a deletion
    /// goes to every other device.
    @discardableResult
    func detectChanges(_ context: inout Context) throws -> Int {
        let scan = try Self.scan(modelContext, db: context.db, deviceID: context.deviceID, destinations: context.destinations, beforeFetch: beforeFetch)
        return try stamp(scan, &context)
    }

    /// The same, with the history read, compared and hashed in the
    /// background. That only counts when nothing changed here meanwhile:
    /// then what was read is what the history holds now, and the stamps are
    /// the ones `detectChanges` would write. When something did, it's read
    /// again, and the third time on the main actor. Throws
    /// `DatabaseChanged` when `context.db` was written to meanwhile (a
    /// device removed, sync turned off): `context` is out of date then.
    @discardableResult
    func detectChangesInBackground(_ context: inout Context) async throws -> Int {
        let container = modelContext.container
        let (db, deviceID, destinations, hook) = (context.db, context.deviceID, context.destinations, beforeFetch)
        for _ in 0..<2 {
            // The other context only sees what's saved.
            if modelContext.hasChanges { try modelContext.save() }
            let saves = SaveCounter(modelContext)
            let written = db.changeCount
            let scan = try await Task.detached(priority: .utility) {
                try Self.scan(ModelContext(container), db: db, deviceID: deviceID, destinations: destinations, beforeFetch: hook)
            }.value
            guard db.changeCount == written else { throw DatabaseChanged() }
            if saves.count == 0, !modelContext.hasChanges { return try stamp(scan, &context) }
        }
        return try detectChanges(&context)
    }

    struct DatabaseChanged: Error {}

    /// Counts a context's saves while it's alive.
    private final class SaveCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var saves = 0
        private var observer: NSObjectProtocol?

        init(_ context: ModelContext) {
            observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: context, queue: nil) { [weak self] _ in
                self?.lock.withLock { self?.saves += 1 }
            }
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        var count: Int { lock.withLock { saves } }
    }

    /// Reads all of the history and compares it with what `db` last had.
    nonisolated private static func scan(_ modelContext: ModelContext, db: SyncDatabase, deviceID: String, destinations: [DestinationConfig],
                                         beforeFetch: (@Sendable (any PersistentModel.Type) throws -> Void)?) throws -> Scan {
        func all<T: PersistentModel>(_ type: T.Type) throws -> [T] {
            try beforeFetch?(type)
            return try modelContext.fetch(FetchDescriptor<T>())
        }
        let records = try all(UploadRecord.self)
        let links = try all(ShortLink.self)
        let tags = try all(LibraryTag.self)
        let collections = try all(LibraryCollection.self)
        let memberships = try all(LibraryMembership.self)

        var scan = Scan()
        for type in ["record", "tag", "collection", "membership", "destination"] { scan.indexes[type] = db.index(type: type) }
        let recordIndex = scan.indexes["record"] ?? [:]
        func add(_ part: LocalPart) {
            let index = scan.indexes[part.type]?[part.id]
            if index?.deleted == true { return }
            var part = part
            part.hash = hash(part.value)
            if let stored = index?.k[part.name], stored == part.hash { return }
            scan.changed.append(part)
        }

        let linksByUpload = Dictionary(grouping: links, by: \.uploadID)
        var liveRecordIDs: Set<String> = []
        var usedDestinations: Set<UUID> = []
        for record in records {
            let id = record.id.uuidString
            liveRecordIDs.insert(id)
            usedDestinations.insert(record.destinationID)
            if recordIndex[id]?.deleted == true { continue }
            var file = fileValue(record)
            if record.origin == nil {
                // Records from before sync are this device's.
                scan.withoutOrigin.append(record.id)
                if case .object(var fields) = file {
                    fields["origin"] = .string(deviceID)
                    file = .object(fields)
                }
            }
            add(LocalPart(type: "record", id: id, name: "file", value: file, knownFields: fileFields))
            if let star = starValue(record) { add(LocalPart(type: "record", id: id, name: "star", value: star)) }
            if let note = noteValue(record) { add(LocalPart(type: "record", id: id, name: "note", value: note)) }
            let links = linksByUpload[record.id] ?? []
            if !links.isEmpty || recordIndex[id]?.k["links"] != nil {
                add(LocalPart(type: "record", id: id, name: "links", value: linksValue(links)))
            }
        }

        // Tags and collections.
        for tag in tags {
            let id = tag.id.uuidString
            if tag.deletedAt != nil { scan.deletedGroups.append(("tag", id)); continue }
            add(LocalPart(type: "tag", id: id, name: "info", value: groupInfo(name: tag.name, foldedName: tag.foldedName, createdAt: tag.createdAt, color: tag.color), knownFields: ["name", "foldedName", "createdAt", "color"]))
        }
        for collection in collections {
            let id = collection.id.uuidString
            if collection.deletedAt != nil { scan.deletedGroups.append(("collection", id)); continue }
            add(LocalPart(type: "collection", id: id, name: "info", value: groupInfo(name: collection.name, foldedName: collection.foldedName, createdAt: collection.createdAt, color: nil), knownFields: ["name", "foldedName", "createdAt"]))
        }
        for membership in memberships {
            let id = membershipID(kind: membership.kind, groupID: membership.groupID, uploadID: membership.uploadID)
            add(LocalPart(type: "membership", id: id, name: "state", value: ["removed": .bool(membership.removedAt != nil)], knownFields: ["removed"]))
        }

        // The directory: this Mac's destinations that have records.
        for destination in destinations where usedDestinations.contains(destination.id) {
            add(LocalPart(type: "destination", id: destination.id.uuidString, name: "info", value: destinationInfo(destination), knownFields: ["fp", "name", "kind"]))
        }

        for (id, index) in recordIndex where !index.deleted && !liveRecordIDs.contains(id) {
            guard let fileK = index.k["file"], fileK != nil else { continue }
            scan.missingRecords.append(id)
        }
        return scan
    }

    /// Writes what `scan` found.
    private func stamp(_ scan: Scan, _ context: inout Context) throws -> Int {
        if !scan.withoutOrigin.isEmpty {
            var records: [UploadRecord] = []
            for chunk in scan.withoutOrigin.chunked(by: ModelContext.idsPerFetch) {
                records += try fetch(FetchDescriptor<UploadRecord>(predicate: #Predicate { chunk.contains($0.id) }))
            }
            for record in records where record.origin == nil { record.origin = context.deviceID }
            try modelContext.save()
        }
        var local = context
        let stamped = context.db.transaction { write(scan, &local) }
        context = local
        return stamped
    }

    private func write(_ scan: Scan, _ context: inout Context) -> Int {
        let db = context.db
        var stamped = 0
        for local in scan.changed {
            let index = scan.indexes[local.type]?[local.id]
            let rows = index == nil ? [:] : db.rows(type: local.type, id: local.id)
            let raw = rows[local.name]?.part.v
            if let raw, index?.k[local.name] ?? nil == nil, Self.knownSubset(raw, fields: local.knownFields).sameValue(as: local.value) {
                // Already the same (a part that came from another device
                // before this Mac had applied it): only remember that.
                db.setK(type: local.type, id: local.id, name: local.name, k: local.hash)
                continue
            }
            let value = Self.merged(raw: raw, local: local.value, knownFields: local.knownFields)
            let part = SyncPart(u: context.clock.stamp(now: context.now), d: context.deviceID, v: value)
            db.put(type: local.type, id: local.id, name: local.name, part: part, dirty: true, k: local.hash)
            stamped += 1
        }

        // Deletions: a group deleted here, or a record that was in the
        // history (it has a `k`) and isn't any more.
        for (type, id) in scan.deletedGroups where scan.indexes[type]?[id]?.deleted != true {
            writeDeleted(type: type, id: id, v: nil, context: &context)
            stamped += 1
        }
        for id in scan.missingRecords {
            writeDeleted(type: "record", id: id, v: nil, context: &context)
            stamped += 1
        }
        return stamped
    }

    func writeDeleted(type: String, id: String, v: SyncJSON?, context: inout Context) {
        let part = SyncPart(u: context.clock.stamp(now: context.now), d: context.deviceID, v: v)
        context.db.put(type: type, id: id, name: "deleted", part: part, dirty: true, k: "deleted")
        context.db.deleteParts(type: type, id: id, except: "deleted")
    }

    /// The known fields of a stored value, as applying it here would leave
    /// them (a field of the wrong type reads as unset).
    static func knownSubset(_ raw: SyncJSON, fields: [String]?) -> SyncJSON {
        guard let fields, case .object(let object) = raw else { return raw }
        var out: [String: SyncJSON] = [:]
        for key in fields { if let value = object[key], value != .null { out[key] = value } }
        return .object(out)
    }

    // MARK: - Applying merged parts

    /// Brings entities that changed in `sync_parts` into the history. Ones
    /// that can't be shown yet (a membership whose upload hasn't arrived)
    /// stay pending. Returns the ids of records that were added.
    ///
    /// Throws when the history couldn't be read or saved: what that kept
    /// from being applied stays pending for the next run.
    @discardableResult
    func project(_ entities: [SyncEntity], db: SyncDatabase, deviceID: String) throws -> [UUID] {
        let (added, failure) = try db.transaction { try projectAll(entities, db: db) }
        if let failure { throw failure }
        return added
    }

    /// `failure`: some entities couldn't be looked up; the others are done.
    private func projectAll(_ entities: [SyncEntity], db: SyncDatabase) throws -> (added: [UUID], failure: Error?) {
        var added: [UUID] = []
        var failure: Error?
        var touchedLibrary = false
        // Records and groups before the memberships that point at them.
        let order = ["record": 0, "tag": 1, "collection": 1, "membership": 2]
        let entities = entities.sorted { (order[$0.type] ?? 3) < (order[$1.type] ?? 3) }
        // One fetch for many records instead of one per record. When it
        // fails nothing is applied: every record would look new.
        if entities.count > 20 {
            let all = try fetch(FetchDescriptor<UploadRecord>())
            recordCache = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        defer { recordCache = nil }
        for entity in entities {
            // Each looks up what it needs before it changes anything.
            do {
                switch entity.type {
                case "record":
                    if let id = try projectRecord(entity, db: db) { added.append(id) }
                    db.removePending(type: entity.type, id: entity.id)
                case "tag", "collection":
                    try projectGroup(entity, db: db)
                    touchedLibrary = true
                    db.removePending(type: entity.type, id: entity.id)
                case "membership":
                    if try projectMembership(entity, db: db) {
                        db.removePending(type: entity.type, id: entity.id)
                    }
                    touchedLibrary = true
                default:
                    db.removePending(type: entity.type, id: entity.id)
                }
            } catch {
                failure = failure ?? error
            }
        }
        // Not saved: `k` must not say the history has them, or a record
        // that never got there would look deleted here.
        try modelContext.save()
        if touchedLibrary || !added.isEmpty { library?.syncApplied() }
        return (added, failure)
    }

    /// Entities still waiting (a crash between the two stores, a history
    /// that couldn't be read, or a membership that arrived before its
    /// upload).
    func projectPending(db: SyncDatabase, deviceID: String) throws {
        let pending = db.pending()
        guard !pending.isEmpty else { return }
        var entities: [SyncEntity] = []
        for (type, id) in pending {
            if let entity = db.entity(type: type, id: id) { entities.append(entity) } else { db.removePending(type: type, id: id) }
        }
        try project(entities, db: db, deviceID: deviceID)
    }

    private var recordCache: [UUID: UploadRecord]?

    private func record(id: UUID) throws -> UploadRecord? {
        if let recordCache { return recordCache[id] }
        return try fetch(FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.id == id })).first
    }

    private func projectRecord(_ entity: SyncEntity, db: SyncDatabase) throws -> UUID? {
        guard let uuid = UUID(uuidString: entity.id) else { return nil }
        let existing = try record(id: uuid)
        if let deleted = entity.parts["deleted"] {
            if let existing {
                // Only the record: a tombstone never deletes anything from
                // storage.
                let memberships = try fetch(FetchDescriptor<LibraryMembership>(predicate: #Predicate { $0.uploadID == uuid && $0.removedAt == nil }))
                modelContext.delete(existing)
                recordCache?[uuid] = nil
                remove(memberships, db: db)
                onRecordRemoved?(uuid)
            }
            if let target = deleted.v?["mergedInto"]?.stringValue.flatMap(UUID.init(uuidString:)) {
                onRecordRedirected?(uuid, target)
            }
            return nil
        }
        guard let file = entity.parts["file"], let required = Self.required(file.v), let v = file.v else { return nil }
        let currentLinks = entity.parts["links"] == nil ? [] : try fetch(FetchDescriptor<ShortLink>(predicate: #Predicate { $0.uploadID == uuid }))
        var added: UUID?
        let record: UploadRecord
        if let existing {
            record = existing
        } else {
            record = UploadRecord(id: uuid, localFilename: "", objectKey: required.objectKey, publicURLString: required.publicURL,
                                  destinationID: required.destinationID, destinationName: "", mimeType: "", byteSize: 0,
                                  createdAt: Self.date(required.createdAt))
            modelContext.insert(record)
            recordCache?[uuid] = record
            added = uuid
        }
        Self.apply(file: v, to: record, required: required)
        db.setK(type: "record", id: entity.id, name: "file", k: Self.hash(Self.fileValue(record)))
        if let star = entity.parts["star"] {
            let starred = star.v?.boolValue ?? false
            record.starredAt = starred ? (record.starredAt ?? Self.date(star.u)) : nil
            record.starUpdatedAt = Self.date(star.u)
            if let value = Self.starValue(record) { db.setK(type: "record", id: entity.id, name: "star", k: Self.hash(value)) }
        }
        if let note = entity.parts["note"] {
            let text = String((note.v?.stringValue ?? "").prefix(LibraryLimits.noteLength))
            record.note = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
            record.noteUpdatedAt = Self.date(note.u)
            if let value = Self.noteValue(record) { db.setK(type: "record", id: entity.id, name: "note", k: Self.hash(value)) }
        }
        if let links = entity.parts["links"] {
            let value = applyLinks(links.v?.arrayValue ?? [], uploadID: uuid, current: currentLinks)
            db.setK(type: "record", id: entity.id, name: "links", k: Self.hash(value))
        }
        return added
    }

    /// Replaces the upload's short links with the merged list; click counts
    /// stay this device's own.
    private func applyLinks(_ items: [SyncJSON], uploadID: UUID, current: [ShortLink]) -> SyncJSON {
        var byID = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var kept: Set<UUID> = []
        for item in items {
            guard let id = item["id"]?.stringValue.flatMap(UUID.init(uuidString:)),
                  let shortUrl = item["shortUrl"]?.stringValue, let targetUrl = item["targetUrl"]?.stringValue else { continue }
            let link: ShortLink
            if let existing = byID[id] {
                link = existing
            } else {
                link = ShortLink(id: id, uploadID: uploadID, provider: "", providerName: "", providerId: nil, domain: nil, shortUrl: shortUrl, targetUrl: targetUrl)
                modelContext.insert(link)
                byID[id] = link
            }
            link.provider = item["provider"]?.stringValue ?? "custom"
            link.providerName = item["providerName"]?.stringValue ?? ""
            link.providerId = item["providerId"]?.stringValue
            link.domain = item["domain"]?.stringValue
            link.shortUrl = shortUrl
            link.targetUrl = targetUrl
            link.createdAt = item["createdAt"]?.intValue.map(Self.date) ?? link.createdAt
            link.expiresAt = item["expiresAt"]?.intValue.map(Self.date)
            link.statusRaw = item["status"]?.stringValue ?? ShortLinkStatus.unknown.rawValue
            kept.insert(id)
        }
        for link in current where !kept.contains(link.id) { modelContext.delete(link) }
        return Self.linksValue(byID.values.filter { kept.contains($0.id) })
    }

    private func projectGroup(_ entity: SyncEntity, db: SyncDatabase) throws {
        guard let uuid = UUID(uuidString: entity.id) else { return }
        let isTag = entity.type == "tag"
        if let deleted = entity.parts["deleted"] {
            let at = Self.date(deleted.u)
            if isTag {
                let descriptor = FetchDescriptor<LibraryTag>(predicate: #Predicate { $0.id == uuid })
                if let tag = try fetch(descriptor).first, tag.deletedAt == nil { tag.deletedAt = at; tag.updatedAt = at }
            } else {
                let descriptor = FetchDescriptor<LibraryCollection>(predicate: #Predicate { $0.id == uuid })
                if let collection = try fetch(descriptor).first, collection.deletedAt == nil { collection.deletedAt = at; collection.updatedAt = at }
            }
            return
        }
        guard let info = entity.parts["info"], let v = info.v, let name = v["name"]?.stringValue, !name.isEmpty else { return }
        let folded = v["foldedName"]?.stringValue ?? LibraryFolding.fold(name)
        let createdAt = v["createdAt"]?.intValue.map(Self.date) ?? Self.date(info.u)
        let updatedAt = Self.date(info.u)
        if isTag {
            let descriptor = FetchDescriptor<LibraryTag>(predicate: #Predicate { $0.id == uuid })
            let tag: LibraryTag
            if let existing = try fetch(descriptor).first {
                tag = existing
            } else {
                tag = LibraryTag(id: uuid, name: name, now: createdAt)
                modelContext.insert(tag)
            }
            tag.name = name
            tag.foldedName = folded
            tag.color = v["color"]?.stringValue.flatMap { LibraryTagColor(rawValue: $0)?.rawValue }
            tag.createdAt = createdAt
            tag.updatedAt = updatedAt
            tag.deletedAt = nil
            db.setK(type: "tag", id: entity.id, name: "info", k: Self.hash(Self.groupInfo(name: tag.name, foldedName: tag.foldedName, createdAt: tag.createdAt, color: tag.color)))
        } else {
            let descriptor = FetchDescriptor<LibraryCollection>(predicate: #Predicate { $0.id == uuid })
            let collection: LibraryCollection
            if let existing = try fetch(descriptor).first {
                collection = existing
            } else {
                collection = LibraryCollection(id: uuid, name: name, now: createdAt)
                modelContext.insert(collection)
            }
            collection.name = name
            collection.foldedName = folded
            collection.createdAt = createdAt
            collection.updatedAt = updatedAt
            collection.deletedAt = nil
            db.setK(type: "collection", id: entity.id, name: "info", k: Self.hash(Self.groupInfo(name: collection.name, foldedName: collection.foldedName, createdAt: collection.createdAt, color: nil)))
        }
    }

    /// False while the membership can't be shown yet (its upload or group
    /// hasn't arrived).
    private func projectMembership(_ entity: SyncEntity, db: SyncDatabase) throws -> Bool {
        let parts = entity.id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, let kind = LibraryGroupKind(rawValue: String(parts[0])),
              let groupID = UUID(uuidString: String(parts[1])), let uploadID = UUID(uuidString: String(parts[2])) else { return true }
        if entity.parts["deleted"] != nil { return true }
        guard let state = entity.parts["state"] else { return true }
        let removed = state.v?["removed"]?.boolValue ?? false
        let kindRaw = kind.rawValue
        let descriptor = FetchDescriptor<LibraryMembership>(
            predicate: #Predicate { $0.kind == kindRaw && $0.groupID == groupID && $0.uploadID == uploadID },
            sortBy: [SortDescriptor(\.addedAt)]
        )
        let at = Self.date(state.u)
        if let row = try fetch(descriptor).first {
            row.removedAt = removed ? at : nil
            row.updatedAt = at
            if !removed, row.removedAt == nil { row.addedAt = min(row.addedAt, at) }
        } else {
            if removed { return true }
            // A membership whose upload or group is deleted is ignored;
            // one whose upload or group hasn't arrived waits.
            let recordIndex = db.rows(type: "record", id: uploadID.uuidString)
            let groupRows = db.rows(type: kind.rawValue, id: groupID.uuidString)
            if recordIndex["deleted"] != nil || groupRows["deleted"] != nil { return true }
            guard try record(id: uploadID) != nil, try groupExists(kind, groupID) else { return false }
            modelContext.insert(LibraryMembership(kind: kind, groupID: groupID, uploadID: uploadID, now: at))
        }
        db.setK(type: "membership", id: entity.id, name: "state", k: Self.hash(["removed": .bool(removed)]))
        return true
    }

    private func groupExists(_ kind: LibraryGroupKind, _ id: UUID) throws -> Bool {
        switch kind {
        case .tag:
            try beforeFetch?(LibraryTag.self)
            return try modelContext.fetchCount(FetchDescriptor<LibraryTag>(predicate: #Predicate { $0.id == id })) > 0
        case .collection:
            try beforeFetch?(LibraryCollection.self)
            return try modelContext.fetchCount(FetchDescriptor<LibraryCollection>(predicate: #Predicate { $0.id == id })) > 0
        }
    }

    /// The live memberships of a record removed by a merged tombstone are
    /// removed here too, without new stamps (the other devices do the same).
    private func remove(_ memberships: [LibraryMembership], db: SyncDatabase) {
        for row in memberships {
            row.removedAt = .now
            row.updatedAt = .now
            let id = Self.membershipID(kind: row.kind, groupID: row.groupID, uploadID: row.uploadID)
            db.setK(type: "membership", id: id, name: "state", k: Self.hash(["removed": true]))
        }
    }

    // MARK: - After a merge

    /// Same folded name, two ids (made separately on two devices): the
    /// older one (`createdAt`, then the smaller id) survives; the other gets
    /// `deleted: {mergedInto}` and its memberships are made again on the
    /// survivor (docs/history-sync.md, "tag, collection").
    func mergeSameNameGroups(_ context: inout Context) -> [SyncEntity] {
        var touched: [SyncEntity] = []
        for type in ["tag", "collection"] {
            var byName: [String: [SyncEntity]] = [:]
            for entity in context.db.entities(type: type) where !entity.isDeleted {
                guard let v = entity.parts["info"]?.v, let name = v["name"]?.stringValue else { continue }
                let folded = v["foldedName"]?.stringValue ?? LibraryFolding.fold(name)
                byName[folded, default: []].append(entity)
            }
            for group in byName.values where group.count > 1 {
                let sorted = group.sorted { a, b in
                    let ca = a.parts["info"]?.v?["createdAt"]?.intValue ?? Int64.max
                    let cb = b.parts["info"]?.v?["createdAt"]?.intValue ?? Int64.max
                    if ca != cb { return ca < cb }
                    return a.id.utf8.lexicographicallyPrecedes(b.id.utf8)
                }
                let survivor = sorted[0]
                for other in sorted.dropFirst() {
                    writeDeleted(type: type, id: other.id, v: ["mergedInto": .string(survivor.id)], context: &context)
                    context.db.addPending(type: type, id: other.id)
                    touched.append(SyncEntity(type: type, id: other.id, parts: context.db.rows(type: type, id: other.id).mapValues(\.part)))
                    // Its live memberships, made again on the survivor.
                    for membership in context.db.entities(type: "membership") where !membership.isDeleted {
                        let pieces = membership.id.split(separator: ":", omittingEmptySubsequences: false)
                        guard pieces.count == 3, pieces[0] == type, pieces[1] == other.id,
                              membership.parts["state"]?.v?["removed"]?.boolValue == false else { continue }
                        let newID = "\(type):\(survivor.id):\(pieces[2])"
                        if context.db.rows(type: "membership", id: newID)["state"]?.part.v?["removed"]?.boolValue == false { continue }
                        let part = SyncPart(u: context.clock.stamp(now: context.now), d: context.deviceID, v: ["removed": false])
                        context.db.put(type: "membership", id: newID, name: "state", part: part, dirty: true, k: nil)
                        context.db.addPending(type: "membership", id: newID)
                        touched.append(SyncEntity(type: "membership", id: newID, parts: ["state": part]))
                    }
                }
            }
        }
        return touched
    }

    /// First-sync dedupe over the merged records (docs/history-sync.md,
    /// "First sync on a device with history"). Returns the entities that
    /// changed, already written to `sync_parts`.
    func dedupe(_ context: inout Context) -> [SyncEntity] {
        var state = SyncMergeState()
        for entity in context.db.entities(type: "destination") { state.apply(entity) }
        let records = context.db.entities(type: "record")
        for entity in records { state.apply(entity) }
        let before = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stamp = context.clock.stamp(now: context.now)
        let merged = state.dedupe(by: (stamp, context.deviceID))
        guard !merged.isEmpty else { return [] }
        var touched: [SyncEntity] = []
        let survivors = Set(merged.values)
        for id in Set(merged.keys).union(survivors) {
            guard let after = state.entities[SyncMergeState.key("record", id)], after != before[id] else { continue }
            let isMergedAway = merged[id] != nil
            if isMergedAway {
                context.db.put(type: "record", id: id, name: "deleted", part: after.parts["deleted"]!, dirty: true, k: "deleted")
                context.db.deleteParts(type: "record", id: id, except: "deleted")
            } else {
                for (name, part) in after.parts where before[id]?.parts[name] != part {
                    // Stamps kept: not a change of this device's, but the
                    // snapshot written after a first sync carries it.
                    context.db.put(type: "record", id: id, name: name, part: part, dirty: false, k: nil)
                }
            }
            context.db.addPending(type: "record", id: id)
            touched.append(after)
        }
        return touched
    }
}
