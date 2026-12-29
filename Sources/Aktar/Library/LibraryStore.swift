import Foundation
import Observation
import SwiftData

/// Star, note, tags, collections and galleries (docs/library.md, part 1),
/// kept in the history's store. Every write goes through here, so a later
/// history sync can stamp what changed in one place (docs/history-sync.md,
/// "Local storage per platform"): `onChange` is that hook.
@MainActor
@Observable
final class LibraryStore {
    @ObservationIgnored let modelContext: ModelContext
    /// Whether history sync is on. While it is, tombstones are never purged
    /// (docs/history-sync.md, "Merging"). There's no sync yet; this reads
    /// the setting it will use.
    @ObservationIgnored var isSyncEnabled: () -> Bool
    /// Told after every local change, with what changed: the hook a later
    /// history sync stamps parts from.
    @ObservationIgnored var onChange: ((LibraryChange) -> Void)?

    /// Bumped on every change; views that show Library data read it so they
    /// update.
    private(set) var revision = 0
    @ObservationIgnored private var cachedSnapshot: LibrarySnapshot?

    static let syncEnabledKey = "historySyncEnabled"

    init(modelContext: ModelContext, isSyncEnabled: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: LibraryStore.syncEnabledKey) }) {
        self.modelContext = modelContext
        self.isSyncEnabled = isSyncEnabled
    }

    // MARK: - Snapshot

    /// What the lists need, built once per change: alive tags and
    /// collections, and each upload's memberships.
    var snapshot: LibrarySnapshot {
        _ = revision
        if let cachedSnapshot { return cachedSnapshot }
        let tags = ((try? modelContext.fetch(FetchDescriptor<LibraryTag>(predicate: #Predicate { $0.deletedAt == nil }))) ?? [])
            .sorted { $0.foldedName < $1.foldedName }
        let collections = ((try? modelContext.fetch(FetchDescriptor<LibraryCollection>(predicate: #Predicate { $0.deletedAt == nil }))) ?? [])
            .sorted { $0.foldedName < $1.foldedName }
        let memberships = (try? modelContext.fetch(FetchDescriptor<LibraryMembership>(predicate: #Predicate { $0.removedAt == nil }))) ?? []
        let snapshot = LibrarySnapshot(tags: tags, collections: collections, memberships: memberships)
        cachedSnapshot = snapshot
        return snapshot
    }

    /// History sync applied merged data straight to the store: the lists
    /// reload, and nothing is reported to `onChange` (it isn't a local
    /// change).
    func syncApplied() {
        cachedSnapshot = nil
        revision += 1
    }

    private func changed(_ change: LibraryChange) {
        try? modelContext.save()
        if change.regroups { cachedSnapshot = nil }
        revision += 1
        onChange?(change)
    }

    // MARK: - Star and note

    func setStarred(_ starred: Bool, for records: [UploadRecord], now: Date = .now) {
        var ids: [UUID] = []
        for record in records where (record.starredAt != nil) != starred {
            record.starredAt = starred ? now : nil
            record.starUpdatedAt = now
            ids.append(record.id)
        }
        guard !ids.isEmpty else { return }
        changed(.star(ids))
    }

    /// Empty (after trimming) clears it; longer than 2,000 characters is cut.
    func setNote(_ note: String, for record: UploadRecord, now: Date = .now) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String? = trimmed.isEmpty ? nil : String(note.prefix(LibraryLimits.noteLength))
        guard record.note != value else { return }
        record.note = value
        record.noteUpdatedAt = now
        changed(.note(record.id))
    }

    // MARK: - Tags and collections

    func tag(id: UUID) -> LibraryTag? { snapshot.tags.first { $0.id == id } }
    func collection(id: UUID) -> LibraryCollection? { snapshot.collections.first { $0.id == id } }

    func tag(named name: String) -> LibraryTag? {
        let folded = LibraryFolding.fold(name)
        return snapshot.tags.first { $0.foldedName == folded }
    }

    func collection(named name: String) -> LibraryCollection? {
        let folded = LibraryFolding.fold(name)
        return snapshot.collections.first { $0.foldedName == folded }
    }

    /// The tag with that name, made when there's none.
    func findOrCreateTag(named name: String, now: Date = .now) throws -> LibraryTag {
        let valid = try LibraryError.validatedName(name, kind: .tag)
        if let existing = tag(named: valid) { return existing }
        guard snapshot.tags.count < LibraryLimits.maxTags else { throw LibraryError.tooManyTags }
        let tag = LibraryTag(name: valid, now: now)
        modelContext.insert(tag)
        changed(.group(.tag, tag.id))
        return tag
    }

    func createCollection(named name: String, now: Date = .now) throws -> LibraryCollection {
        let valid = try LibraryError.validatedName(name, kind: .collection)
        if collection(named: valid) != nil { throw LibraryError.nameTaken(valid) }
        guard snapshot.collections.count < LibraryLimits.maxCollections else { throw LibraryError.tooManyCollections }
        let collection = LibraryCollection(name: valid, now: now)
        modelContext.insert(collection)
        changed(.group(.collection, collection.id))
        return collection
    }

    func setColor(_ color: LibraryTagColor?, for tag: LibraryTag, now: Date = .now) {
        guard tag.color != color?.rawValue else { return }
        tag.color = color?.rawValue
        tag.updatedAt = now
        changed(.group(.tag, tag.id))
    }

    enum RenameResult: Equatable {
        case renamed
        /// Another one has that name: ask "Merge ... into ...?", then call
        /// `merge`.
        case needsMerge(into: UUID)
    }

    /// Renames a tag or collection; a name another one has (folded) asks
    /// for a merge instead. Changing only the case or accents renames.
    func rename(_ kind: LibraryGroupKind, id: UUID, to newName: String, now: Date = .now) throws -> RenameResult {
        let valid = try LibraryError.validatedName(newName, kind: kind)
        let folded = LibraryFolding.fold(valid)
        switch kind {
        case .tag:
            guard let tag = tag(id: id) else { return .renamed }
            if let other = snapshot.tags.first(where: { $0.foldedName == folded && $0.id != id }) { return .needsMerge(into: other.id) }
            tag.name = valid
            tag.foldedName = folded
            tag.updatedAt = now
        case .collection:
            guard let collection = collection(id: id) else { return .renamed }
            if let other = snapshot.collections.first(where: { $0.foldedName == folded && $0.id != id }) { return .needsMerge(into: other.id) }
            collection.name = valid
            collection.foldedName = folded
            collection.updatedAt = now
        }
        changed(.group(kind, id))
        return .renamed
    }

    /// Moves every membership of `source` to `target`, then deletes
    /// `source` (a tombstone). Uploads already at the tag limit keep their
    /// own tags (they're already counted, so nothing is lost but the old
    /// tag).
    func merge(_ kind: LibraryGroupKind, from source: UUID, into target: UUID, now: Date = .now) {
        let uploads = uploadIDs(kind, groupID: source)
        _ = addMembership(kind, groupID: target, uploadIDs: uploads, now: now, enforceLimits: false)
        delete(kind, id: source, now: now)
    }

    /// Delete Tag / Delete Collection: the group and its memberships get
    /// tombstones; the uploads stay.
    func delete(_ kind: LibraryGroupKind, id: UUID, now: Date = .now) {
        switch kind {
        case .tag:
            guard let tag = tag(id: id) else { return }
            tag.deletedAt = now
            tag.updatedAt = now
        case .collection:
            guard let collection = collection(id: id) else { return }
            collection.deletedAt = now
            collection.updatedAt = now
        }
        let kindRaw = kind.rawValue
        let descriptor = FetchDescriptor<LibraryMembership>(predicate: #Predicate { $0.kind == kindRaw && $0.groupID == id && $0.removedAt == nil })
        for membership in (try? modelContext.fetch(descriptor)) ?? [] {
            membership.removedAt = now
            membership.updatedAt = now
        }
        changed(.group(kind, id))
    }

    // MARK: - Memberships

    /// Uploads with a live membership in the group, newest added first.
    func uploadIDs(_ kind: LibraryGroupKind, groupID: UUID) -> [UUID] {
        snapshot.memberships(kind, groupID: groupID)
    }

    struct AddResult: Equatable {
        var added: [UUID] = []
        /// Already had it.
        var unchanged: [UUID] = []
        /// Left out: the upload has 20 tags, or the collection is full.
        var skipped: [UUID] = []
    }

    /// Adds uploads to a tag or collection. Each `(kind, groupID,
    /// uploadID)` has one row: one that was removed comes back.
    @discardableResult
    func addMembership(_ kind: LibraryGroupKind, groupID: UUID, uploadIDs: [UUID], now: Date = .now, enforceLimits: Bool = true) -> AddResult {
        var result = AddResult()
        var collectionCount = kind == .collection ? snapshot.memberships(.collection, groupID: groupID).count : 0
        var tagCounts: [UUID: Int] = [:]
        var rows = membershipRows(kind, groupID: groupID, uploadIDs: uploadIDs)
        for uploadID in uploadIDs {
            let existing = rows[uploadID]
            if let existing, existing.removedAt == nil {
                result.unchanged.append(uploadID)
                continue
            }
            if enforceLimits {
                switch kind {
                case .tag:
                    let count = tagCounts[uploadID] ?? snapshot.tagIDs(of: uploadID).count
                    if count >= LibraryLimits.tagsPerUpload { result.skipped.append(uploadID); continue }
                    tagCounts[uploadID] = count + 1
                case .collection:
                    if collectionCount >= LibraryLimits.uploadsPerCollection { result.skipped.append(uploadID); continue }
                    collectionCount += 1
                }
            }
            if let existing {
                existing.removedAt = nil
                existing.addedAt = now
                existing.updatedAt = now
            } else {
                let row = LibraryMembership(kind: kind, groupID: groupID, uploadID: uploadID, now: now)
                modelContext.insert(row)
                rows[uploadID] = row
            }
            result.added.append(uploadID)
        }
        if !result.added.isEmpty { changed(.memberships(kind, groupID, result.added)) }
        return result
    }

    /// Removes uploads from a tag or collection (tombstones). Returns the
    /// ones that were in it.
    @discardableResult
    func removeMembership(_ kind: LibraryGroupKind, groupID: UUID, uploadIDs: [UUID], now: Date = .now) -> [UUID] {
        var removed: [UUID] = []
        let rows = membershipRows(kind, groupID: groupID, uploadIDs: uploadIDs)
        for uploadID in uploadIDs {
            guard let row = rows[uploadID], row.removedAt == nil else { continue }
            row.removedAt = now
            row.updatedAt = now
            removed.append(uploadID)
        }
        if !removed.isEmpty { changed(.memberships(kind, groupID, removed)) }
        return removed
    }

    /// The one row of `(kind, groupID, uploadID)`, removed or not. Should
    /// there ever be two (a crash between the fetch and the insert), the
    /// oldest is the one used.
    func membershipRow(_ kind: LibraryGroupKind, groupID: UUID, uploadID: UUID) -> LibraryMembership? {
        membershipRows(kind, groupID: groupID, uploadIDs: [uploadID])[uploadID]
    }

    /// The same for many uploads, by upload: the table has no index on
    /// these columns, so asking for one at a time reads all of it each time.
    private func membershipRows(_ kind: LibraryGroupKind, groupID: UUID, uploadIDs: [UUID]) -> [UUID: LibraryMembership] {
        let kindRaw = kind.rawValue
        var rows: [UUID: LibraryMembership] = [:]
        for ids in uploadIDs.chunked(by: ModelContext.idsPerFetch) {
            let descriptor = FetchDescriptor<LibraryMembership>(
                predicate: #Predicate { $0.kind == kindRaw && $0.groupID == groupID && ids.contains($0.uploadID) },
                sortBy: [SortDescriptor(\.addedAt)]
            )
            for row in (try? modelContext.fetch(descriptor)) ?? [] where rows[row.uploadID] == nil { rows[row.uploadID] = row }
        }
        return rows
    }

    /// Adds tags by name to uploads, making the ones that don't exist.
    /// Returns the uploads that were skipped for the tag limit.
    func addTags(named names: [String], to uploadIDs: [UUID], now: Date = .now) throws -> [UUID] {
        var skipped: Set<UUID> = []
        for name in names {
            let tag = try findOrCreateTag(named: name, now: now)
            skipped.formUnion(addMembership(.tag, groupID: tag.id, uploadIDs: uploadIDs, now: now).skipped)
        }
        return uploadIDs.filter(skipped.contains)
    }

    // MARK: - With the rest of the app

    /// Remove from History, Delete for Good, the expiry sweep, a delete
    /// without trash: the upload's memberships are tombstoned (its star and
    /// note go with the record). A trashed record keeps them.
    func recordRemoved(_ uploadID: UUID, now: Date = .now) {
        let descriptor = FetchDescriptor<LibraryMembership>(predicate: #Predicate { $0.uploadID == uploadID && $0.removedAt == nil })
        let rows = (try? modelContext.fetch(descriptor)) ?? []
        guard !rows.isEmpty else { return }
        for row in rows {
            row.removedAt = now
            row.updatedAt = now
        }
        changed(.recordRemoved(uploadID))
    }

    /// Tombstones older than 180 days go, at launch; never while history
    /// sync is on. Returns how many rows were purged.
    @discardableResult
    func purgeTombstones(now: Date = .now) -> Int {
        guard !isSyncEnabled() else { return 0 }
        let cutoff = now.addingTimeInterval(-TimeInterval(LibraryLimits.tombstoneDays) * 86_400)
        var purged = 0
        for tag in (try? modelContext.fetch(FetchDescriptor<LibraryTag>(predicate: #Predicate { $0.deletedAt != nil }))) ?? []
        where (tag.deletedAt ?? now) < cutoff {
            modelContext.delete(tag)
            purged += 1
        }
        for collection in (try? modelContext.fetch(FetchDescriptor<LibraryCollection>(predicate: #Predicate { $0.deletedAt != nil }))) ?? []
        where (collection.deletedAt ?? now) < cutoff {
            modelContext.delete(collection)
            purged += 1
        }
        for gallery in (try? modelContext.fetch(FetchDescriptor<LibraryGallery>(predicate: #Predicate { $0.deletedAt != nil }))) ?? []
        where (gallery.deletedAt ?? now) < cutoff {
            modelContext.delete(gallery)
            purged += 1
        }
        for row in (try? modelContext.fetch(FetchDescriptor<LibraryMembership>(predicate: #Predicate { $0.removedAt != nil }))) ?? []
        where (row.removedAt ?? now) < cutoff {
            modelContext.delete(row)
            purged += 1
        }
        if purged > 0 { changed(.purged) }
        return purged
    }

    // MARK: - Galleries

    func galleries() -> [LibraryGallery] {
        _ = revision
        let descriptor = FetchDescriptor<LibraryGallery>(predicate: #Predicate { $0.deletedAt == nil }, sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    func insertGallery(_ gallery: LibraryGallery) {
        modelContext.insert(gallery)
        changed(.gallery(gallery.id))
    }

    /// Edit Gallery: its files in their new order, and its title.
    func updateGallery(_ gallery: LibraryGallery, memberIDs: [UUID], title: String, now: Date = .now) {
        gallery.memberIDs = LibraryGallery.encode(memberIDs)
        gallery.title = title
        gallery.updatedAt = now
        changed(.gallery(gallery.id))
    }

    func setGalleryClosed(_ gallery: LibraryGallery, closed: Bool, now: Date = .now) {
        gallery.closed = closed ? true : nil
        gallery.updatedAt = now
        changed(.gallery(gallery.id))
    }

    func deleteGallery(_ gallery: LibraryGallery, now: Date = .now) {
        gallery.deletedAt = now
        gallery.updatedAt = now
        changed(.gallery(gallery.id))
    }

    /// Move and Keep Links: the pages went to the other destination with
    /// the files.
    func repointGalleries(from: UUID, to: UUID, now: Date = .now) {
        for gallery in galleries() where gallery.destinationID == from {
            gallery.destinationID = to
            gallery.updatedAt = now
            changed(.gallery(gallery.id))
        }
    }

    /// Deleting a destination forgets its galleries.
    func forgetGalleries(destinationID: UUID, now: Date = .now) {
        let galleries = galleries().filter { $0.destinationID == destinationID }
        guard !galleries.isEmpty else { return }
        for gallery in galleries {
            gallery.deletedAt = now
            gallery.updatedAt = now
        }
        changed(.purged)
    }
}

/// What a Library write changed, for the sync hook.
enum LibraryChange: Equatable {
    case star([UUID])
    case note(UUID)
    case group(LibraryGroupKind, UUID)
    case memberships(LibraryGroupKind, UUID, [UUID])
    case recordRemoved(UUID)
    case gallery(UUID)
    case purged

    /// Whether tags, collections or what's in them changed, which is all
    /// that `LibrarySnapshot` holds.
    var regroups: Bool {
        switch self {
        case .star, .note, .gallery: false
        case .group, .memberships, .recordRemoved, .purged: true
        }
    }
}

/// The Library's data at one revision, indexed for the lists.
struct LibrarySnapshot {
    let tags: [LibraryTag]
    let collections: [LibraryCollection]
    private let tagsByUpload: [UUID: [UUID]]
    private let collectionsByUpload: [UUID: [UUID]]
    /// Members per group, newest added first.
    private let membersByGroup: [Group: [UUID]]
    private let tagsByID: [UUID: LibraryTag]
    private let collectionsByID: [UUID: LibraryCollection]
    /// Folded, by the tag's or collection's id.
    private let foldedNames: [UUID: String]

    private struct Group: Hashable {
        let kind: LibraryGroupKind
        let id: UUID
    }

    init(tags: [LibraryTag], collections: [LibraryCollection], memberships: [LibraryMembership]) {
        self.tags = tags
        self.collections = collections
        let tagsByID = Dictionary(tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let collectionsByID = Dictionary(collections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let foldedNames = Dictionary(tags.map { ($0.id, $0.foldedName) } + collections.map { ($0.id, $0.foldedName) }, uniquingKeysWith: { first, _ in first })
        var tagsByUpload: [UUID: [UUID]] = [:]
        var collectionsByUpload: [UUID: [UUID]] = [:]
        var members: [Group: [(id: UUID, addedAt: Date)]] = [:]
        var seen: [Group: Set<UUID>] = [:]
        for row in memberships {
            guard let kind = LibraryGroupKind(rawValue: row.kind) else { continue }
            let group = Group(kind: kind, id: row.groupID)
            guard kind == .tag ? tagsByID[group.id] != nil : collectionsByID[group.id] != nil else { continue }
            let uploadID = row.uploadID
            guard seen[group, default: []].insert(uploadID).inserted else { continue }
            switch kind {
            case .tag: tagsByUpload[uploadID, default: []].append(group.id)
            case .collection: collectionsByUpload[uploadID, default: []].append(group.id)
            }
            members[group, default: []].append((uploadID, row.addedAt))
        }
        self.tagsByID = tagsByID
        self.collectionsByID = collectionsByID
        self.foldedNames = foldedNames
        // Chips in name order.
        let byName: (UUID, UUID) -> Bool = { (foldedNames[$0] ?? "") < (foldedNames[$1] ?? "") }
        self.tagsByUpload = tagsByUpload.mapValues { $0.count > 1 ? $0.sorted(by: byName) : $0 }
        self.collectionsByUpload = collectionsByUpload.mapValues { $0.count > 1 ? $0.sorted(by: byName) : $0 }
        self.membersByGroup = members.mapValues { $0.sorted { $0.addedAt > $1.addedAt }.map(\.id) }
    }

    func tagIDs(of uploadID: UUID) -> [UUID] { tagsByUpload[uploadID] ?? [] }
    func collectionIDs(of uploadID: UUID) -> [UUID] { collectionsByUpload[uploadID] ?? [] }
    func tags(of uploadID: UUID) -> [LibraryTag] { tagIDs(of: uploadID).compactMap { tagsByID[$0] } }
    func collections(of uploadID: UUID) -> [LibraryCollection] { collectionIDs(of: uploadID).compactMap { collectionsByID[$0] } }
    /// Folded, as the search compares them.
    func tagNames(of uploadID: UUID) -> [String] { tagIDs(of: uploadID).compactMap { foldedNames[$0] } }
    func collectionNames(of uploadID: UUID) -> [String] { collectionIDs(of: uploadID).compactMap { foldedNames[$0] } }
    func tag(_ id: UUID) -> LibraryTag? { tagsByID[id] }
    func collection(_ id: UUID) -> LibraryCollection? { collectionsByID[id] }

    func memberships(_ kind: LibraryGroupKind, groupID: UUID) -> [UUID] {
        membersByGroup[Group(kind: kind, id: groupID)] ?? []
    }

    /// Counts leave out uploads that aren't in `visible` (trashed, deleted,
    /// removed).
    func count(_ kind: LibraryGroupKind, groupID: UUID, visible: Set<UUID>) -> Int {
        memberships(kind, groupID: groupID).reduce(0) { $0 + (visible.contains($1) ? 1 : 0) }
    }
}
