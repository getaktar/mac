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

    /// Before a record's file is deleted: its limit (a limited upload) and
    /// the Limited Link copies made from it are closed, best effort, and
    /// its entries leave the list.
    func closeEdgeLinks(of record: UploadRecord, destination: DestinationConfig, provider: any StorageBackend) async {
        let entries = EdgeLinkStore.shared.links(for: record.id)
        if let maker = edgeMaker(for: destination) {
            if record.isEdgeLimited {
                try? await maker.client.deleteLimit(key: record.objectKey)
            }
            for entry in entries where entry.kind == .limit && entry.key != record.objectKey {
                try? await maker.close(entry, deleteFile: true) { key in try await provider.delete(objectKey: key) }
            }
        }
        EdgeLinkStore.shared.removeAll(recordID: record.id)
    }
}
