import SwiftData
import XCTest

/// The menu bar panel fetches only the four rows it shows
/// (docs/memory-usage.md): the latest uploads, none from the trash.
@MainActor
final class MenuBarRecentRecordsTests: XCTestCase {
    func testFetchesTheLatestFourOutsideTheTrash() throws {
        let schema = LibraryStoreTests.schema
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        for index in 0..<10 {
            let record = UploadRecord(localFilename: "\(index).png", objectKey: "\(index).png", publicURLString: "https://x/\(index).png",
                                      destinationID: UUID(), destinationName: "R2", mimeType: "image/png", byteSize: 1,
                                      createdAt: start.addingTimeInterval(Double(index)))
            // The newest one is in the trash.
            if index == 9 { record.trashedAt = start }
            context.insert(record)
        }
        try context.save()

        let records = try context.fetch(RecentUploads.descriptor)
        XCTAssertEqual(records.map(\.localFilename), ["8.png", "7.png", "6.png", "5.png"])
    }
}
