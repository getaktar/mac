import Foundation
import SwiftData

// The Library's data (docs/library.md, "Data model per platform"). No
// relationships, like `ShortLink`, so adding these is a lightweight
// migration of the existing store. Shaped for a later history sync
// (docs/history-sync.md): random UUID ids, createdAt/updatedAt, and
// tombstones (`deletedAt`, `removedAt`) instead of deletes.

@Model
final class LibraryTag {
    @Attribute(.unique) var id: UUID
    /// As typed ("Bug Report").
    var name: String
    /// `LibraryFolding.fold(name)`: what uniqueness, search and sorting use.
    var foldedName: String
    /// One of `LibraryTagColor`'s raw values; nil for none.
    var color: String?
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?

    init(id: UUID = UUID(), name: String, color: String? = nil, now: Date = .now) {
        self.id = id
        self.name = name
        self.foldedName = LibraryFolding.fold(name)
        self.color = color
        self.createdAt = now
        self.updatedAt = now
    }
}

@Model
final class LibraryCollection {
    @Attribute(.unique) var id: UUID
    var name: String
    var foldedName: String
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?

    init(id: UUID = UUID(), name: String, now: Date = .now) {
        self.id = id
        self.name = name
        self.foldedName = LibraryFolding.fold(name)
        self.createdAt = now
        self.updatedAt = now
    }
}

/// An upload in a tag or a collection. Identified by `(kind, groupID,
/// uploadID)`, never by its own id, so the same tag added on two devices
/// is one membership; the repository keeps that unique (`#Unique` needs
/// macOS 15). Removing one sets `removedAt`; adding it again clears it.
@Model
final class LibraryMembership {
    @Attribute(.unique) var id: UUID
    /// `LibraryGroupKind` raw value: "tag" or "collection".
    var kind: String
    var groupID: UUID
    var uploadID: UUID
    var addedAt: Date
    var updatedAt: Date
    var removedAt: Date?

    init(id: UUID = UUID(), kind: LibraryGroupKind, groupID: UUID, uploadID: UUID, now: Date = .now) {
        self.id = id
        self.kind = kind.rawValue
        self.groupID = groupID
        self.uploadID = uploadID
        self.addedAt = now
        self.updatedAt = now
    }
}

/// A gallery page made from existing uploads (Share as Gallery, part 3.4).
/// Records aren't changed by it; it's listed under Library > Galleries.
@Model
final class LibraryGallery {
    @Attribute(.unique) var id: UUID
    /// The destination the page was written to.
    var destinationID: UUID
    var pageKey: String
    /// JSON array of upload UUIDs, in page order.
    var memberIDs: String
    /// "<first> +N" at the time.
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var expiresAt: Date?
    /// Close Link: the page waits at `<pageKey>.closed`. Nil reads as false.
    var closed: Bool?
    var deletedAt: Date?
    /// The page's link when it was made (public or presigned), so Copy Link
    /// works without asking the destination. Not part of the spec's fields;
    /// optional, so it costs nothing to a later sync.
    var pageURL: String?

    init(id: UUID = UUID(), destinationID: UUID, pageKey: String, memberIDs: [UUID], title: String, expiresAt: Date?, pageURL: String?, now: Date = .now) {
        self.id = id
        self.destinationID = destinationID
        self.pageKey = pageKey
        self.memberIDs = LibraryGallery.encode(memberIDs)
        self.title = title
        self.createdAt = now
        self.updatedAt = now
        self.expiresAt = expiresAt
        self.pageURL = pageURL
    }

    var members: [UUID] {
        guard let data = memberIDs.data(using: .utf8),
              let strings = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return strings.compactMap(UUID.init(uuidString:))
    }

    static func encode(_ ids: [UUID]) -> String {
        let data = (try? JSONEncoder().encode(ids.map(\.uuidString))) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

enum LibraryGroupKind: String, Sendable, CaseIterable {
    case tag
    case collection
}

/// The 8 fixed tag colors.
enum LibraryTagColor: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, teal, blue, purple, gray

    var id: String { rawValue }

    var label: String {
        switch self {
        case .red: String(localized: "Red", comment: "Tag color")
        case .orange: String(localized: "Orange", comment: "Tag color")
        case .yellow: String(localized: "Yellow", comment: "Tag color")
        case .green: String(localized: "Green", comment: "Tag color")
        case .teal: String(localized: "Teal", comment: "Tag color")
        case .blue: String(localized: "Blue", comment: "Tag color")
        case .purple: String(localized: "Purple", comment: "Tag color")
        case .gray: String(localized: "Gray", comment: "Tag color")
        }
    }
}

/// The limits and name rules of part 1.
enum LibraryLimits {
    static let tagsPerUpload = 20
    static let maxTags = 500
    static let maxCollections = 200
    static let uploadsPerCollection = 10_000
    static let tagNameLength = 40
    static let collectionNameLength = 60
    static let noteLength = 2_000
    /// Tombstones older than this are purged at launch, unless history
    /// sync is on (docs/history-sync.md keeps them for good then).
    static let tombstoneDays = 180

    static func maxNameLength(_ kind: LibraryGroupKind) -> Int {
        kind == .tag ? tagNameLength : collectionNameLength
    }
}

enum LibraryError: LocalizedError, Equatable {
    case emptyName
    case nameTooLong(Int)
    case invalidCharacters
    case tooManyTags
    case tooManyCollections
    case tooManyTagsOnUpload
    case collectionFull
    case nameTaken(String)

    var errorDescription: String? {
        switch self {
        case .emptyName: String(localized: "Enter a name.")
        case .nameTooLong(let max): String(localized: "Use at most \(max) characters.")
        case .invalidCharacters: String(localized: "A name can\u{2019}t contain double quotes or control characters.")
        case .tooManyTags: String(localized: "You have \(LibraryLimits.maxTags) tags, the most there can be. Delete one first.")
        case .tooManyCollections: String(localized: "You have \(LibraryLimits.maxCollections) collections, the most there can be. Delete one first.")
        case .tooManyTagsOnUpload: String(localized: "Too many tags on this upload (\(LibraryLimits.tagsPerUpload) at most).")
        case .collectionFull: String(localized: "A collection can hold at most \(LibraryLimits.uploadsPerCollection.formatted()) uploads.")
        case .nameTaken(let name): String(localized: "\u{201C}\(name)\u{201D} already exists.")
        }
    }

    /// The name as kept (trimmed), or why it can't be used.
    static func validatedName(_ raw: String, kind: LibraryGroupKind) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !LibraryFolding.fold(name).isEmpty else { throw LibraryError.emptyName }
        guard name.count <= LibraryLimits.maxNameLength(kind) else { throw LibraryError.nameTooLong(LibraryLimits.maxNameLength(kind)) }
        if name.contains("\"") || name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            throw LibraryError.invalidCharacters
        }
        return name
    }
}
