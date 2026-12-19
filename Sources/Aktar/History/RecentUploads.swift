import Foundation
import SwiftData

/// The latest uploads the menu bar panel shows (docs/memory-usage.md).
enum RecentUploads {
    /// The panel shows four rows at most.
    static let limit = 4

    /// The latest `limit`, not the ones in the trash (docs/trash.md). The
    /// panel's query lives as long as the app, so it doesn't fetch the
    /// whole history.
    static var descriptor: FetchDescriptor<UploadRecord> {
        var descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.trashedAt == nil },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = limit
        return descriptor
    }
}
