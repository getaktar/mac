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

    /// After a record's file was deleted: its entries leave the Edge links
    /// list, and in the background its own limit (a limited upload) and its
    /// Limited Link copies are closed, the copies deleted and the Worker
    /// forgets the record's key, its page's (when `pageGone`) and the
    /// copies' (docs/aktar-edge.md, E2). Saved first, so what can't be done
    /// now is tried again at the next launch. Nothing is waited on or shown.
    func forgetOnEdge(_ record: UploadRecord, pageGone: Bool, destination: DestinationConfig, provider: any StorageBackend) {
        let entries = EdgeLinkStore.shared.links(for: record.id)
        EdgeLinkStore.shared.removeAll(recordID: record.id)
        EdgeOwnLimitState.shared.forget(key: record.objectKey)
        startEdgeCleanup(EdgeCleanup(destinationId: destination.id, recordId: record.id, objectKey: record.objectKey,
                                     sharePageKey: pageGone ? record.sharePageKey : nil, copies: entries, forgetOwn: true),
                         destination: destination, provider: provider)
    }

    /// A key deleted for good outside the Library (the bucket browser,
    /// Bucket Cleanup, the local API, a watched folder): what Aktar Edge
    /// kept about it is forgotten through the pending clean-ups, `DELETE
    /// limits` first for a limited key (docs/aktar-edge.md, E2). With
    /// history records it's `forgetOnEdge` for each, like a Library delete;
    /// without, the key alone (a Limited Link copy leaves the Edge links
    /// list). A key moved to the Trash isn't forgotten: it can come back.
    func forgetDeletedKeyOnEdge(_ key: String, records: [UploadRecord], destination: DestinationConfig, provider: any StorageBackend) {
        guard records.isEmpty else {
            for record in records { forgetOnEdge(record, pageGone: false, destination: destination, provider: provider) }
            return
        }
        let copy = EdgeLinkStore.shared.entries.first { $0.kind == .limit && $0.key == key }
        if let copy { EdgeLinkStore.shared.remove(copy) }
        startEdgeCleanup(EdgeCleanup(destinationId: destination.id, recordId: copy?.recordId ?? UUID(), objectKey: key,
                                     sharePageKey: nil, copies: [], forgetOwn: true),
                         destination: destination, provider: provider)
    }

    /// After a record moved to the Trash: its Limited Link copies leave the
    /// Edge links list and are closed and deleted in the background
    /// (docs/aktar-edge.md, E2). Its long links stay listed and its own key
    /// and limit stay: it can be restored.
    func closeLimitedCopies(of record: UploadRecord, destination: DestinationConfig, provider: any StorageBackend) {
        let copies = EdgeForget.limitedCopies(EdgeLinkStore.shared.links(for: record.id), recordKey: record.objectKey)
        guard !copies.isEmpty else { return }
        for copy in copies { EdgeLinkStore.shared.remove(copy) }
        startEdgeCleanup(EdgeCleanup(destinationId: destination.id, recordId: record.id, objectKey: record.objectKey,
                                     sharePageKey: nil, copies: copies, forgetOwn: false),
                         destination: destination, provider: provider)
    }

    func startEdgeCleanup(_ cleanup: EdgeCleanup, destination: DestinationConfig, provider: any StorageBackend) {
        guard !cleanup.isEmpty, let maker = edgeMaker(for: destination) else { return }
        let store = EdgeCleanupStore.shared
        store.add(cleanup)
        Task {
            let done = await maker.run(cleanup) { key in try await provider.delete(objectKey: key) }
            store.finish(cleanup.id, done: done)
        }
    }

    /// At launch: the clean-ups an earlier run didn't finish, one after
    /// another in the background. One whose destination, Edge or edge key
    /// is gone, or that's over the cap, is dropped.
    func resumeEdgeCleanups() {
        let store = EdgeCleanupStore.shared
        let waiting = store.takeWaiting()
        guard !waiting.isEmpty else { return }
        Task {
            for cleanup in waiting {
                guard !cleanup.isOverCap(), let destination = destinationStore.destinations.first(where: { $0.id == cleanup.destinationId }),
                      let maker = edgeMaker(for: destination) else {
                    store.finish(cleanup.id, done: true)
                    continue
                }
                let credentials = try? KeychainService.load(for: destination.id)
                let provider = credentials.map { StorageBackends.make(config: destination, credentials: $0) }
                let done = await maker.run(cleanup) { key in
                    guard let provider else { throw StorageError.unknown("No credentials") }
                    try await provider.delete(objectKey: key)
                }
                store.finish(cleanup.id, done: done)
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
