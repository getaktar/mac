import Foundation

/// Which uploads of the history a list shows: the sidebar's pick, the
/// filter menus and the search. Two equal filters over the same list give
/// the same uploads, so the window works its list out only when one of
/// them changed.
struct LibraryFilter: Equatable {
    enum Scope: Equatable {
        case all
        case starred
        /// Those of these that are in the history (Broken Links, a tag).
        case only(Set<UUID>)
        /// The same, in this order (a collection: newest added first).
        case ordered([UUID])
    }

    /// Uploads from watched folders, all or one.
    enum Folder: Equatable {
        case any
        case one(UUID)
    }

    var scope: Scope = .all
    var destination: UUID?
    /// Only these destinations' (history sync's "Destinations on This Mac").
    var destinations: Set<UUID>?
    var folder: Folder?
    var query = LibraryQuery()
    /// What the search also looks in, by revision: the tags' and
    /// collections' names, and the image text.
    var names = 0
    var imageText = 0

    /// Shows everything.
    var isEmpty: Bool {
        scope == .all && destination == nil && destinations == nil && folder == nil && query.isEmpty
    }

    func apply(to rows: [LibraryRow], snapshot: LibrarySnapshot, text: LibraryTextMatches = .none) -> [LibraryRow] {
        var result = rows
        switch scope {
        case .all:
            break
        case .starred:
            result = result.filter(\.isStarred)
        case .only(let ids):
            result = ids.isEmpty ? [] : result.filter { ids.contains($0.id) }
        case .ordered(let ids):
            let byID = Dictionary(result.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            result = ids.compactMap { byID[$0] }
        }
        if destination != nil || destinations != nil || folder != nil {
            result = result.filter { row in
                if let destination, row.destinationID != destination { return false }
                if let destinations, !destinations.contains(row.destinationID) { return false }
                switch folder {
                case .any: return row.watchedFolderID != nil
                case .one(let id): return row.watchedFolderID == id
                case nil: return true
                }
            }
        }
        guard !query.isEmpty else { return result }
        return result.filter { LibrarySearch.matches(LibrarySearchItem($0, snapshot: snapshot), query: query, text: text) }
    }
}

extension LibrarySearchItem {
    init(_ row: LibraryRow, snapshot: LibrarySnapshot) {
        self.init(id: row.id, text: row.text, mimeType: row.mimeType, destinationName: row.destinationName, createdAt: row.createdAt,
                  isStarred: row.isStarred, hasNote: row.hasNote, tagNames: snapshot.tagNames(of: row.id), collectionNames: snapshot.collectionNames(of: row.id))
    }
}
