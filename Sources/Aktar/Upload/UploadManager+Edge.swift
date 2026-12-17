import Foundation

/// Download limits (E2) and long private links (E3) of docs/aktar-edge.md,
/// for the panel, the Library and the local API.
extension UploadManager {
    /// The destination's Edge with its key from the Keychain; nil without Edge.
    func edgeMaker(for destination: DestinationConfig) -> EdgeLinkMaker? {
        guard let edge = destination.edge, let key = EdgeKeychain.load(for: destination.id) else { return nil }
        return EdgeLinkMaker(edge: edge, edgeKey: key)
    }

    /// Where Upload with a Download Limit sends files: the default
    /// destination when it has Edge, else the first one that has.
    var edgeLimitDestination: DestinationConfig? {
        let store = destinationStore
        if let current = store.defaultDestination, current.edge != nil { return current }
        return store.destinations.first { $0.edge != nil }
    }

    /// The upload pipeline's step for a limited upload: the limit is
    /// registered, or the file deleted again and the error thrown.
    func registerEdgeLimit(key: String, max: Int, destination: DestinationConfig, provider: any StorageBackend) async throws -> URL {
        guard let maker = edgeMaker(for: destination) else {
            try? await provider.delete(objectKey: key)
            throw EdgeLinkMaker.MakerError.noEdge
        }
        let link = try await maker.register(uploadedKey: key, max: max) { key in
            try await provider.delete(objectKey: key)
        }
        guard let url = URL(string: link) else { throw StorageError.invalidPublicBaseURL }
        return url
    }

    /// Limited Link… for an upload: a copy at a limited key, registered,
    /// listed under the record.
    func limitedLink(for record: UploadRecord, max: Int) async throws -> EdgeLinkEntry {
        guard let destination = destinationStore.destination(for: record) else {
            throw StorageError.unknown(String(localized: "This upload's destination was removed."))
        }
        guard let maker = edgeMaker(for: destination) else { throw EdgeLinkMaker.MakerError.noEdge }
        guard !record.isEncrypted else { throw EdgeLinkMaker.MakerError.encrypted }
        let provider = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
        let entry = try await maker.limitedCopy(
            of: record.objectKey,
            filename: record.localFilename,
            max: max,
            recordID: record.id,
            destinationID: destination.id,
            copy: { from, to in try await provider.copy(from: from, to: to) },
            delete: { key in try await provider.delete(objectKey: key) }
        )
        EdgeLinkStore.shared.add(entry)
        return entry
    }

    /// Where the Worker for an entry is.
    private func edgeDestination(for entry: EdgeLinkEntry) -> DestinationConfig? {
        if let id = entry.destinationId, let destination = destinationStore.destinations.first(where: { $0.id == id }) { return destination }
        return repository.record(id: entry.recordId).flatMap { destinationStore.destination(for: $0) }
    }

    /// The limit as the Worker has it now; nil when it has none (used up
    /// and gone, or closed elsewhere).
    func edgeLimitStatus(_ entry: EdgeLinkEntry) async throws -> EdgeLimit? {
        guard let destination = edgeDestination(for: entry), let maker = edgeMaker(for: destination) else { throw EdgeLinkMaker.MakerError.noEdge }
        return try await maker.client.limit(key: entry.key)
    }

    /// Close: the link stops working and leaves the list.
    func closeEdgeLink(_ entry: EdgeLinkEntry) async throws {
        guard let destination = edgeDestination(for: entry), let maker = edgeMaker(for: destination) else { throw EdgeLinkMaker.MakerError.noEdge }
        let provider = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
        try await maker.close(entry, deleteFile: true) { key in try await provider.delete(objectKey: key) }
        EdgeLinkStore.shared.remove(entry)
    }

    /// The limit of a record whose own key is limited (Upload with a
    /// Download Limit), as the Worker has it now; nil when it has none.
    func edgeOwnLimit(of record: UploadRecord) async throws -> EdgeLimit? {
        guard let destination = destinationStore.destination(for: record), let maker = edgeMaker(for: destination) else { throw EdgeLinkMaker.MakerError.noEdge }
        return try await maker.client.limit(key: record.objectKey)
    }

    /// Before a limited upload's file is deleted: its limit is closed,
    /// best effort.
    func closeEdgeLimit(of record: UploadRecord, destination: DestinationConfig) async {
        guard record.isEdgeLimited, let maker = edgeMaker(for: destination) else { return }
        try? await maker.client.deleteLimit(key: record.objectKey)
    }

    /// After a record's file was deleted: its entries leave the Edge links
    /// list, and in the background its Limited Link copies are closed and
    /// deleted and the Worker forgets the record's key, its page's (when
    /// `pageGone`) and the copies' (docs/aktar-edge.md, E2). Nothing is
    /// waited on or shown.
    func forgetOnEdge(_ record: UploadRecord, pageGone: Bool, destination: DestinationConfig, provider: any StorageBackend) {
        let entries = EdgeLinkStore.shared.links(for: record.id)
        EdgeLinkStore.shared.removeAll(recordID: record.id)
        guard let maker = edgeMaker(for: destination) else { return }
        let recordKey = record.objectKey
        let pageKey = pageGone ? record.sharePageKey : nil
        Task.detached {
            await maker.forgetDeleted(recordKey: recordKey, pageKey: pageKey, entries: entries) { key in
                try await provider.delete(objectKey: key)
            }
        }
    }

    /// After a record moved to the Trash: its Limited Link copies leave the
    /// Edge links list and are closed and deleted in the background
    /// (docs/aktar-edge.md, E2). Its long links stay listed and its own key
    /// isn't forgotten: it can be restored.
    func closeLimitedCopies(of record: UploadRecord, destination: DestinationConfig, provider: any StorageBackend) {
        let copies = EdgeForget.limitedCopies(EdgeLinkStore.shared.links(for: record.id), recordKey: record.objectKey)
        guard !copies.isEmpty else { return }
        for copy in copies { EdgeLinkStore.shared.remove(copy) }
        guard let maker = edgeMaker(for: destination) else { return }
        let recordKey = record.objectKey
        Task.detached {
            await maker.closeCopies(recordKey: recordKey, entries: copies) { key in
                try await provider.delete(objectKey: key)
            }
        }
    }

    /// Whether a record's share page goes when the record does (with the
    /// records in `alsoGoing`): no other history entry points at it.
    func pageGoesWith(_ record: UploadRecord, alsoGoing: Set<UUID> = []) -> Bool {
        guard let key = record.sharePageKey else { return false }
        return repository.records(sharePageKey: key, destinationID: record.destinationID).allSatisfy { $0.id == record.id || alsoGoing.contains($0.id) }
    }
}
