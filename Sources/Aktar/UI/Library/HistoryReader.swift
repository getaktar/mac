import SwiftData
import SwiftUI

/// Holds on to the history a page read, for a page that comes and goes in
/// its window: reading 5,000 uploads takes a fifth of a second.
@MainActor
final class HistoryKeeper {
    /// A `LibraryHistory`, which macOS 14 doesn't have.
    fileprivate var history: AnyObject?
}

/// Gives `content` the uploads on this Mac, newest first, and again when
/// they change (`LibraryHistory`).
struct HistoryReader<Content: View>: View {
    /// Without the ones in the trash (docs/trash.md).
    let withoutTrash: Bool
    /// Keeps the history while the reader is off screen.
    var keeper: HistoryKeeper?
    @ViewBuilder let content: ([UploadRecord]) -> Content

    var body: some View {
        if #available(macOS 15, *) {
            Followed(withoutTrash: withoutTrash, keeper: keeper, content: content)
        } else {
            // Before macOS 15 a save may not say what it changed.
            Queried(withoutTrash: withoutTrash, content: content)
        }
    }

    @available(macOS 15, *)
    private struct Followed: View {
        let content: ([UploadRecord]) -> Content
        @Environment(\.modelContext) private var context
        @State private var history: LibraryHistory

        init(withoutTrash: Bool, keeper: HistoryKeeper?, content: @escaping ([UploadRecord]) -> Content) {
            self.content = content
            let history = keeper?.history as? LibraryHistory ?? LibraryHistory(withoutTrash: withoutTrash)
            keeper?.history = history
            _history = State(initialValue: history)
        }

        var body: some View { content(history.records(in: context)) }
    }

    private struct Queried: View {
        let content: ([UploadRecord]) -> Content
        @Query private var records: [UploadRecord]

        init(withoutTrash: Bool, content: @escaping ([UploadRecord]) -> Content) {
            self.content = content
            _records = withoutTrash
                ? Query(filter: #Predicate { $0.trashedAt == nil }, sort: \.createdAt, order: .reverse)
                : Query(sort: \.createdAt, order: .reverse)
        }

        var body: some View { content(records) }
    }
}
