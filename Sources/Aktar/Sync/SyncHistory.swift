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
    }

    // MARK: - Field mapping

    /// `file.v`'s fields (docs/history-sync.md, the table under `record`).
    static let fileFields: [String] = [
        "localFilename", "objectKey", "publicURL", "destinationID", "destinationName", "mimeType", "byteSize", "createdAt",
        "expiresAt", "remoteDeletedAt", "replacedAt", "contentHash", "sharePageKey", "sharePageClosed", "trashedAt", "trashKey",
        "encryptionKey", "encryptionSalt", "watchedFolderID", "watchedFolderName", "requestID", "requestTitle", "requestNote",
        "importSource", "deletionURL", "thumbnailURL", "origin", "mirrorCopies", "fallbackFrom", "captureId",
        "transcriptKey", "transcriptLang",
    ]

    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: TimeInterval(ms) / 1000) }

    static func fileValue(_ record: UploadRecord) -> SyncJSON {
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

    static func mirrorCopyValue(_ copy: MirrorCopy) -> SyncJSON {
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

    static func starValue(_ record: UploadRecord) -> SyncJSON? {
        guard record.starredAt != nil || record.starUpdatedAt != nil else { return nil }
        return .bool(record.starredAt != nil)
    }

    static func noteValue(_ record: UploadRecord) -> SyncJSON? {
        guard record.note != nil || record.noteUpdatedAt != nil else { return nil }
        return .string(record.note ?? "")
    }

    static func linkValue(_ link: ShortLink) -> SyncJSON {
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

    static func linksValue(_ links: [ShortLink]) -> SyncJSON {
        .array(links.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }.map(linkValue))
    }

    static func groupInfo(name: String, foldedName: String, createdAt: Date, color: String?) -> SyncJSON {
        var object: [String: SyncJSON] = ["name": .string(name), "foldedName": .string(foldedName), "createdAt": .int(ms(createdAt))]
        if let color { object["color"] = .string(color) }
        return .object(object)
    }

    static func membershipID(kind: String, groupID: UUID, uploadID: UUID) -> String {
        "\(kind):\(groupID.uuidString):\(uploadID.uuidString)"
    }

    static func destinationInfo(_ destination: DestinationConfig) -> SyncJSON {
        ["fp": .string(SyncFingerprint.fingerprint(destination)), "name": .string(destination.name), "kind": .string(SyncFingerprint.kind(of: destination.preset.rawValue))]
    }

    /// The hash kept in `k`.
    static func hash(_ value: SyncJSON) -> String {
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

    private struct LocalPart {
        var type: String
        var id: String
        var name: String
        var value: SyncJSON
        var knownFields: [String]?
    }

    /// Stamps every history value that changed here since it was last
    /// written or applied (and every one that has no part yet: the first
    /// sync), marking it dirty. Returns how many parts were stamped.
    @discardableResult
    func detectChanges(_ context: inout Context) -> Int {
        var local = context
        let stamped = context.db.transaction { detect(&local) }
        context = local
        return stamped
    }

    private func detect(_ context: inout Context) -> Int {
        let db = context.db
        var stamped = 0
        var locals: [LocalPart] = []
        var liveRecordIDs: Set<String> = []

        let records = (try? modelContext.fetch(FetchDescriptor<UploadRecord>())) ?? []
        var linksByUpload: [UUID: [ShortLink]] = [:]
        for link in (try? modelContext.fetch(FetchDescriptor<ShortLink>())) ?? [] {
            linksByUpload[link.uploadID, default: []].append(link)
        }
        let recordIndex = db.index(type: "record")
        var changedOrigin = false
        for record in records {
            let id = record.id.uuidString
            liveRecordIDs.insert(id)
            if recordIndex[id]?.deleted == true { continue }
            if record.origin == nil {
                // Records from before sync are this device's.
                record.origin = context.deviceID
                changedOrigin = true
            }
            locals.append(LocalPart(type: "record", id: id, name: "file", value: Self.fileValue(record), knownFields: Self.fileFields))
            if let star = Self.starValue(record) { locals.append(LocalPart(type: "record", id: id, name: "star", value: star)) }
            if let note = Self.noteValue(record) { locals.append(LocalPart(type: "record", id: id, name: "note", value: note)) }
            let links = linksByUpload[record.id] ?? []
            if !links.isEmpty || recordIndex[id]?.k["links"] != nil {
                locals.append(LocalPart(type: "record", id: id, name: "links", value: Self.linksValue(links)))
            }
        }
        if changedOrigin { try? modelContext.save() }

        // Tags and collections.
        var deletedGroups: [(String, String, Date)] = []
        for tag in (try? modelContext.fetch(FetchDescriptor<LibraryTag>())) ?? [] {
            let id = tag.id.uuidString
            if let deletedAt = tag.deletedAt { deletedGroups.append(("tag", id, deletedAt)); continue }
            locals.append(LocalPart(type: "tag", id: id, name: "info", value: Self.groupInfo(name: tag.name, foldedName: tag.foldedName, createdAt: tag.createdAt, color: tag.color), knownFields: ["name", "foldedName", "createdAt", "color"]))
        }
        for collection in (try? modelContext.fetch(FetchDescriptor<LibraryCollection>())) ?? [] {
            let id = collection.id.uuidString
            if let deletedAt = collection.deletedAt { deletedGroups.append(("collection", id, deletedAt)); continue }
            locals.append(LocalPart(type: "collection", id: id, name: "info", value: Self.groupInfo(name: collection.name, foldedName: collection.foldedName, createdAt: collection.createdAt, color: nil), knownFields: ["name", "foldedName", "createdAt"]))
        }
        for membership in (try? modelContext.fetch(FetchDescriptor<LibraryMembership>())) ?? [] {
            let id = Self.membershipID(kind: membership.kind, groupID: membership.groupID, uploadID: membership.uploadID)
            locals.append(LocalPart(type: "membership", id: id, name: "state", value: ["removed": .bool(membership.removedAt != nil)], knownFields: ["removed"]))
        }

        // The directory: this Mac's destinations that have records.
        let usedDestinations = Set(records.map(\.destinationID))
        for destination in context.destinations where usedDestinations.contains(destination.id) {
            locals.append(LocalPart(type: "destination", id: destination.id.uuidString, name: "info", value: Self.destinationInfo(destination), knownFields: ["fp", "name", "kind"]))
        }

        let indexes = ["record": recordIndex, "tag": db.index(type: "tag"), "collection": db.index(type: "collection"),
                       "membership": db.index(type: "membership"), "destination": db.index(type: "destination")]
        for local in locals {
            let index = indexes[local.type]?[local.id]
            if index?.deleted == true { continue }
            let hash = Self.hash(local.value)
            if let stored = index?.k[local.name], stored == hash { continue }
            let rows = index == nil ? [:] : db.rows(type: local.type, id: local.id)
            let raw = rows[local.name]?.part.v
            if let raw, index?.k[local.name] ?? nil == nil, Self.knownSubset(raw, fields: local.knownFields).sameValue(as: local.value) {
                // Already the same (a part that came from another device
                // before this Mac had applied it): only remember that.
                db.setK(type: local.type, id: local.id, name: local.name, k: hash)
                continue
            }
            let value = Self.merged(raw: raw, local: local.value, knownFields: local.knownFields)
            let part = SyncPart(u: context.clock.stamp(now: context.now), d: context.deviceID, v: value)
            db.put(type: local.type, id: local.id, name: local.name, part: part, dirty: true, k: hash)
            stamped += 1
        }

        // Deletions: a group deleted here, or a record that was in the
        // history (it has a `k`) and isn't any more.
        for (type, id, _) in deletedGroups where indexes[type]?[id]?.deleted != true {
            writeDeleted(type: type, id: id, v: nil, context: &context)
            stamped += 1
        }
        for (id, index) in recordIndex where !index.deleted && !liveRecordIDs.contains(id) {
            guard let fileK = index.k["file"], fileK != nil else { continue }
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
    @discardableResult
    func project(_ entities: [SyncEntity], db: SyncDatabase, deviceID: String) -> [UUID] {
        db.transaction { projectAll(entities, db: db) }
    }

    private func projectAll(_ entities: [SyncEntity], db: SyncDatabase) -> [UUID] {
        var added: [UUID] = []
        var touchedLibrary = false
        // Records and groups before the memberships that point at them.
        let order = ["record": 0, "tag": 1, "collection": 1, "membership": 2]
        let entities = entities.sorted { (order[$0.type] ?? 3) < (order[$1.type] ?? 3) }
        // One fetch for many records instead of one per record.
        if entities.count > 20 {
            let all = (try? modelContext.fetch(FetchDescriptor<UploadRecord>())) ?? []
            recordCache = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        defer { recordCache = nil }
        for entity in entities {
            switch entity.type {
            case "record":
                if let id = projectRecord(entity, db: db) { added.append(id) }
                db.removePending(type: entity.type, id: entity.id)
            case "tag", "collection":
                projectGroup(entity, db: db)
                touchedLibrary = true
                db.removePending(type: entity.type, id: entity.id)
            case "membership":
                if projectMembership(entity, db: db) {
                    db.removePending(type: entity.type, id: entity.id)
                }
                touchedLibrary = true
            default:
                db.removePending(type: entity.type, id: entity.id)
            }
        }
        try? modelContext.save()
        if touchedLibrary || !added.isEmpty { library?.syncApplied() }
        return added
    }

    /// Entities still waiting (a crash between the two stores, or a
    /// membership that arrived before its upload).
    func projectPending(db: SyncDatabase, deviceID: String) {
        let pending = db.pending()
        guard !pending.isEmpty else { return }
        var entities: [SyncEntity] = []
        for (type, id) in pending {
            if let entity = db.entity(type: type, id: id) { entities.append(entity) } else { db.removePending(type: type, id: id) }
        }
        project(entities, db: db, deviceID: deviceID)
    }

    private var recordCache: [UUID: UploadRecord]?

    private func record(id: UUID) -> UploadRecord? {
        if let recordCache { return recordCache[id] }
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.id == id })
        return try? modelContext.fetch(descriptor).first
    }

    private func projectRecord(_ entity: SyncEntity, db: SyncDatabase) -> UUID? {
        guard let uuid = UUID(uuidString: entity.id) else { return nil }
        let existing = record(id: uuid)
        if let deleted = entity.parts["deleted"] {
            if let existing {
                // Only the record: a tombstone never deletes anything from
                // storage.
                modelContext.delete(existing)
                recordCache?[uuid] = nil
                removeMemberships(of: uuid, db: db)
                onRecordRemoved?(uuid)
            }
            if let target = deleted.v?["mergedInto"]?.stringValue.flatMap(UUID.init(uuidString:)) {
                onRecordRedirected?(uuid, target)
            }
            return nil
        }
        guard let file = entity.parts["file"], let required = Self.required(file.v), let v = file.v else { return nil }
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
            let value = applyLinks(links.v?.arrayValue ?? [], uploadID: uuid)
            db.setK(type: "record", id: entity.id, name: "links", k: Self.hash(value))
        }
        return added
    }

    /// Replaces the upload's short links with the merged list; click counts
    /// stay this device's own.
    private func applyLinks(_ items: [SyncJSON], uploadID: UUID) -> SyncJSON {
        let descriptor = FetchDescriptor<ShortLink>(predicate: #Predicate { $0.uploadID == uploadID })
        let current = (try? modelContext.fetch(descriptor)) ?? []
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

    private func projectGroup(_ entity: SyncEntity, db: SyncDatabase) {
        guard let uuid = UUID(uuidString: entity.id) else { return }
        let isTag = entity.type == "tag"
        if let deleted = entity.parts["deleted"] {
            let at = Self.date(deleted.u)
            if isTag {
                let descriptor = FetchDescriptor<LibraryTag>(predicate: #Predicate { $0.id == uuid })
                if let tag = try? modelContext.fetch(descriptor).first, tag.deletedAt == nil { tag.deletedAt = at; tag.updatedAt = at }
            } else {
                let descriptor = FetchDescriptor<LibraryCollection>(predicate: #Predicate { $0.id == uuid })
                if let collection = try? modelContext.fetch(descriptor).first, collection.deletedAt == nil { collection.deletedAt = at; collection.updatedAt = at }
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
            if let existing = try? modelContext.fetch(descriptor).first {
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
            if let existing = try? modelContext.fetch(descriptor).first {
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
    private func projectMembership(_ entity: SyncEntity, db: SyncDatabase) -> Bool {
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
        if let row = try? modelContext.fetch(descriptor).first {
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
            guard record(id: uploadID) != nil, groupExists(kind, groupID) else { return false }
            modelContext.insert(LibraryMembership(kind: kind, groupID: groupID, uploadID: uploadID, now: at))
        }
        db.setK(type: "membership", id: entity.id, name: "state", k: Self.hash(["removed": .bool(removed)]))
        return true
    }

    private func groupExists(_ kind: LibraryGroupKind, _ id: UUID) -> Bool {
        switch kind {
        case .tag:
            return ((try? modelContext.fetchCount(FetchDescriptor<LibraryTag>(predicate: #Predicate { $0.id == id }))) ?? 0) > 0
        case .collection:
            return ((try? modelContext.fetchCount(FetchDescriptor<LibraryCollection>(predicate: #Predicate { $0.id == id }))) ?? 0) > 0
        }
    }

    /// A record removed by a merged tombstone: its memberships are removed
    /// here too, without new stamps (the other devices do the same).
    private func removeMemberships(of uploadID: UUID, db: SyncDatabase) {
        let descriptor = FetchDescriptor<LibraryMembership>(predicate: #Predicate { $0.uploadID == uploadID && $0.removedAt == nil })
        for row in (try? modelContext.fetch(descriptor)) ?? [] {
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
