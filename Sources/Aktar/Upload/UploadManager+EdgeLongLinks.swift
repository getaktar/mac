import Foundation

/// Long private links (docs/aktar-edge.md, E3) for uploads, the Library
/// and the local API.
extension UploadManager {
    /// The long link an upload copies when its destination's Link is 30
    /// days or 1 year (`edge.linkDays`); nil otherwise or without the
    /// edge key, when the 7-day presigned link is the fallback. The entry's
    /// record is filled in once there is one.
    func edgeLongLink(forKey key: String, destination: DestinationConfig, now: Date = .now) -> EdgeLinkEntry? {
        guard let days = destination.edge?.linkDays, LinkChoice.edgeDays.contains(days), let maker = edgeMaker(for: destination) else { return nil }
        return maker.longLink(key: key, expires: EdgeLongLinks.expiry(days: days, now: now), recordID: UUID(), destinationID: destination.id)
    }

    /// Copy Temporary Link > Valid for 30 Days / 1 Year / Until a Date…
    /// with Edge: signed here, listed under the record.
    func longLink(for record: UploadRecord, expires: Int) throws -> EdgeLinkEntry {
        guard let destination = destinationStore.destination(for: record) else {
            throw StorageError.unknown(String(localized: "This upload's destination was removed."))
        }
        guard let maker = edgeMaker(for: destination) else { throw EdgeLinkMaker.MakerError.noEdge }
        let entry = maker.longLink(key: record.objectKey, expires: expires, recordID: record.id, destinationID: destination.id)
        EdgeLinkStore.shared.add(entry)
        return entry
    }

    /// The panel's Link picker: `temporaryLink`, and with Edge `linkDays`.
    func setLinkChoice(_ choice: LinkChoice, for destination: DestinationConfig) {
        var destination = destination
        choice.apply(to: &destination)
        destinationStore.update(destination)
    }

    /// Lists a long link an upload copied under its record.
    func noteEdgeLongLink(_ entry: EdgeLinkEntry?, recordID: UUID?) {
        guard var entry, let recordID else { return }
        entry.recordId = recordID
        EdgeLinkStore.shared.add(entry)
    }
}
