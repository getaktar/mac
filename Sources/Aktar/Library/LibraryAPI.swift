import Foundation

extension LibrarySearchItem {
    init(record: UploadRecord, snapshot: LibrarySnapshot) {
        self.init(
            id: record.id,
            filename: record.localFilename,
            url: record.publicURLString,
            objectKey: record.objectKey,
            mimeType: record.mimeType,
            destinationName: record.destinationName,
            createdAt: record.createdAt,
            isStarred: record.isStarred,
            note: record.note,
            tagNames: snapshot.tags(of: record.id).map(\.foldedName),
            collectionNames: snapshot.collections(of: record.id).map(\.foldedName)
        )
    }
}

/// The Library's part of the local API (docs/library.md, "Local API"):
/// fields on `GET /v1/uploads`, its filters, `PATCH /v1/uploads/{id}`,
/// `GET /v1/tags` and `GET /v1/collections`. Results never contain image
/// text; an upload matched by it has `textMatch: true`.
enum LibraryAPI {
    struct CollectionRef: Encodable, Equatable {
        let id: String
        let name: String
    }

    /// Added to each upload.
    struct Fields: Equatable {
        let starred: Bool
        let note: String?
        let tags: [String]
        let collections: [CollectionRef]
    }

    struct TagDTO: Encodable, Equatable {
        let id: String
        let name: String
        let color: String?
        let count: Int

        private enum CodingKeys: String, CodingKey { case id, name, color, count }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(color, forKey: .color)
            try c.encode(count, forKey: .count)
        }
    }

    struct CollectionDTO: Encodable, Equatable {
        let id: String
        let name: String
        let count: Int
    }

    struct PatchBody: Decodable {
        var starred: Bool?
        var note: String?
        var addTags: [String]?
        var removeTags: [String]?
        var addCollections: [String]?
        var removeCollections: [String]?
    }

    struct Failure: Error, Equatable {
        let status: Int
        let message: String
    }

    static func fields(_ record: UploadRecord, snapshot: LibrarySnapshot) -> Fields {
        Fields(
            starred: record.isStarred,
            note: record.note,
            tags: snapshot.tags(of: record.id).map(\.name),
            collections: snapshot.collections(of: record.id).map { CollectionRef(id: $0.id.uuidString, name: $0.name) }
        )
    }

    @MainActor
    static func tags(_ store: LibraryStore, visible: Set<UUID>) -> [TagDTO] {
        let snapshot = store.snapshot
        return snapshot.tags.map {
            TagDTO(id: $0.id.uuidString, name: $0.name, color: $0.color, count: snapshot.count(.tag, groupID: $0.id, visible: visible))
        }
    }

    @MainActor
    static func collections(_ store: LibraryStore, visible: Set<UUID>) -> [CollectionDTO] {
        let snapshot = store.snapshot
        return snapshot.collections.map {
            CollectionDTO(id: $0.id.uuidString, name: $0.name, count: snapshot.count(.collection, groupID: $0.id, visible: visible))
        }
    }

    /// The new optional parameters, ANDed: `tag` (repeatable, name),
    /// `collectionId`, `starred=1`. An unknown tag or collection matches
    /// nothing.
    static func matchesFilters(_ record: UploadRecord, snapshot: LibrarySnapshot, tags: [String], collectionID: String?, starredOnly: Bool) -> Bool {
        if starredOnly, !record.isStarred { return false }
        if !tags.isEmpty {
            let names = Set(snapshot.tags(of: record.id).map(\.foldedName))
            guard tags.allSatisfy({ names.contains(LibraryFolding.fold($0)) }) else { return false }
        }
        if let collectionID {
            guard snapshot.collectionIDs(of: record.id).contains(where: { $0.uuidString.caseInsensitiveCompare(collectionID) == .orderedSame }) else { return false }
        }
        return true
    }

    /// `PATCH /v1/uploads/{id}`: any of `starred`, `note` (empty clears),
    /// `addTags` / `removeTags` (names; adding an unknown name creates the
    /// tag), `addCollections` / `removeCollections` (ids). Everything is
    /// checked before anything changes: 400 on a limit or a bad body, 404
    /// for an unknown collection.
    @MainActor
    static func patch(_ body: Data, record: UploadRecord, store: LibraryStore) -> Failure? {
        let patch: PatchBody
        do {
            patch = try JSONDecoder().decode(PatchBody.self, from: body.isEmpty ? Data("{}".utf8) : body)
        } catch {
            return Failure(status: 400, message: "The body isn\u{2019}t valid JSON for this request.")
        }
        let snapshot = store.snapshot
        // Tags: names valid, the upload's count, the overall count.
        let current = Set(snapshot.tags(of: record.id).map(\.foldedName))
        var adding: [String] = []
        for name in patch.addTags ?? [] {
            do {
                adding.append(try LibraryError.validatedName(name, kind: .tag))
            } catch {
                return Failure(status: 400, message: (error as? LibraryError)?.errorDescription ?? "Invalid tag name.")
            }
        }
        let removing = Set((patch.removeTags ?? []).map(LibraryFolding.fold))
        let after = current.subtracting(removing).union(adding.map(LibraryFolding.fold))
        if after.count > LibraryLimits.tagsPerUpload, after.count > current.count {
            return Failure(status: 400, message: "Too many tags on this upload (\(LibraryLimits.tagsPerUpload) at most).")
        }
        let newNames = Set(adding.map(LibraryFolding.fold)).filter { store.tag(named: $0) == nil }
        if snapshot.tags.count + newNames.count > LibraryLimits.maxTags {
            return Failure(status: 400, message: "Too many tags (\(LibraryLimits.maxTags) at most).")
        }
        // Collections: they exist, and have room.
        func collection(_ raw: String) -> LibraryCollection? {
            snapshot.collections.first { $0.id.uuidString.caseInsensitiveCompare(raw) == .orderedSame }
        }
        var addCollections: [LibraryCollection] = []
        for raw in patch.addCollections ?? [] {
            guard let found = collection(raw) else { return Failure(status: 404, message: "No collection with that ID.") }
            if !snapshot.collectionIDs(of: record.id).contains(found.id),
               snapshot.memberships(.collection, groupID: found.id).count >= LibraryLimits.uploadsPerCollection {
                return Failure(status: 400, message: "That collection is full (\(LibraryLimits.uploadsPerCollection) uploads at most).")
            }
            addCollections.append(found)
        }
        var removeCollections: [LibraryCollection] = []
        for raw in patch.removeCollections ?? [] {
            guard let found = collection(raw) else { return Failure(status: 404, message: "No collection with that ID.") }
            removeCollections.append(found)
        }
        if let note = patch.note, note.count > LibraryLimits.noteLength {
            return Failure(status: 400, message: "The note is too long (\(LibraryLimits.noteLength) characters at most).")
        }

        if let starred = patch.starred { store.setStarred(starred, for: [record]) }
        if let note = patch.note { store.setNote(note, for: record) }
        for name in removing {
            if let tag = store.tag(named: name) { store.removeMembership(.tag, groupID: tag.id, uploadIDs: [record.id]) }
        }
        if !adding.isEmpty { _ = try? store.addTags(named: adding, to: [record.id]) }
        for collection in removeCollections { store.removeMembership(.collection, groupID: collection.id, uploadIDs: [record.id]) }
        for collection in addCollections { store.addMembership(.collection, groupID: collection.id, uploadIDs: [record.id]) }
        return nil
    }
}
