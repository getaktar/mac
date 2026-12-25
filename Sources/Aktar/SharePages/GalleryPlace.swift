import Foundation
import SwiftData

/// A gallery by its page: two destinations can have the same key.
struct GalleryID: Codable, Hashable, Sendable {
    /// The destination the page is on.
    var destinationID: UUID
    var pageKey: String
}

/// What an upload keeps of a gallery (docs/share-pages.md, "When a file of a
/// gallery is deleted"): one that lists it without being where its link
/// goes, and while it's in the trash, its place in each gallery it left.
struct GalleryPlace: Codable, Equatable, Sendable {
    var gallery: GalleryID
    /// Its place among the gallery's files, the ones in the trash included;
    /// nil while the page shows it.
    var index: Int?
    /// Its `files[]` entry, as JSON.
    var entry: String?
    /// It was the gallery's last file, and the link was closed for that.
    var closed: Bool?

    static func decodeList(_ json: String?) -> [GalleryPlace] {
        guard let json, let list = try? JSONDecoder().decode([GalleryPlace].self, from: Data(json.utf8)) else { return [] }
        return list
    }

    static func encodeList(_ list: [GalleryPlace]) -> String? {
        guard !list.isEmpty, let data = try? JSONEncoder().encode(list) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

extension UploadRecord {
    var galleryPlaces: [GalleryPlace] {
        get { GalleryPlace.decodeList(galleryPlacesJSON) }
        set { galleryPlacesJSON = GalleryPlace.encodeList(newValue) }
    }

    /// The gallery its link opens.
    var ownGallery: GalleryID? {
        guard let sharePageKey, SharePages.isGalleryKey(sharePageKey) else { return nil }
        return GalleryID(destinationID: destinationID, pageKey: sharePageKey)
    }

    func galleryPlace(in gallery: GalleryID) -> GalleryPlace? {
        galleryPlaces.first { $0.gallery == gallery }
    }

    /// Its place in one gallery; nil forgets it.
    func setGalleryPlace(_ place: GalleryPlace?, in gallery: GalleryID) {
        var places = galleryPlaces.filter { $0.gallery != gallery }
        if let place { places.append(place) }
        if places != galleryPlaces { galleryPlaces = places }
    }

    /// The page shows it (again): there's nothing to keep, unless only this
    /// tells that the gallery lists it. `isMember`: the gallery's own list
    /// has it (Share as Gallery).
    func markShown(in gallery: GalleryID, isMember: Bool) {
        setGalleryPlace(isMember || ownGallery == gallery ? nil : GalleryPlace(gallery: gallery), in: gallery)
    }
}

extension ModelContext {
    /// Uploads that keep something of galleries, the ones in the trash too.
    func uploadsKeepingGalleryPlaces() -> [UploadRecord] {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.galleryPlacesJSON != nil })
        return (try? fetch(descriptor)) ?? []
    }

    /// Uploads in the trash, of any destination, whose link opens the
    /// gallery or that keep something of it.
    func trashedUploads(of gallery: GalleryID) -> [UploadRecord] {
        let destinationID = gallery.destinationID
        let pageKey: String? = gallery.pageKey
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate {
            $0.trashedAt != nil && ($0.galleryPlacesJSON != nil || ($0.sharePageKey == pageKey && $0.destinationID == destinationID))
        })
        return ((try? fetch(descriptor)) ?? []).filter { $0.ownGallery == gallery || $0.galleryPlace(in: gallery) != nil }
    }

    /// A destination's files and pages went to another one (Move and Keep
    /// Links): what uploads keep of its galleries follows.
    func repointGalleryPlaces(from: UUID, to: UUID) {
        for record in uploadsKeepingGalleryPlaces() {
            let places = record.galleryPlaces
            guard places.contains(where: { $0.gallery.destinationID == from }) else { continue }
            record.galleryPlaces = places.map { place in
                var place = place
                if place.gallery.destinationID == from { place.gallery.destinationID = to }
                return place
            }
        }
    }
}
