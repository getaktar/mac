import SwiftData
import SwiftUI

/// Gives `content` the uploads on this Mac, newest first, and again when
/// they change (`LibraryHistory`).
struct HistoryReader<Content: View>: View {
    /// Without the ones in the trash (docs/trash.md).
    let withoutTrash: Bool
    @ViewBuilder let content: ([UploadRecord]) -> Content

    var body: some View {
        if #available(macOS 15, *) {
            Followed(withoutTrash: withoutTrash, content: content)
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

        init(withoutTrash: Bool, content: @escaping ([UploadRecord]) -> Content) {
            self.content = content
            _history = State(initialValue: LibraryHistory(withoutTrash: withoutTrash))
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
