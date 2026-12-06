import SwiftData
import XCTest

/// The Library's part of the local API (docs/library.md, "Local API"):
/// fields on uploads, the filters, PATCH /v1/uploads/{id}, tags and
/// collections, and the repeatable `tag` parameter.
@MainActor
final class LibraryAPITests: XCTestCase {
    private var container: ModelContainer!
    private var store: LibraryStore!
    private var upload: UploadRecord!

    override func setUp() async throws {
        let schema = LibraryStoreTests.schema
        container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        store = LibraryStore(modelContext: container.mainContext, isSyncEnabled: { false })
        upload = UploadRecord(localFilename: "a.png", objectKey: "a.png", publicURLString: "https://x/a.png", destinationID: UUID(),
                              destinationName: "R2", mimeType: "image/png", byteSize: 1)
        container.mainContext.insert(upload)
    }

    private func patch(_ json: String) -> LibraryAPI.Failure? {
        LibraryAPI.patch(Data(json.utf8), record: upload, store: store)
    }

    func testPatchSetsEverything() throws {
        let collection = try store.createCollection(named: "Design")
        XCTAssertNil(patch(#"{"starred": true, "note": "Check the header", "addTags": ["Bug", "ui"], "addCollections": ["\#(collection.id.uuidString.lowercased())"]}"#))
        let fields = LibraryAPI.fields(upload, snapshot: store.snapshot)
        XCTAssertTrue(fields.starred)
        XCTAssertEqual(fields.note, "Check the header")
        XCTAssertEqual(fields.tags, ["Bug", "ui"])
        XCTAssertEqual(fields.collections, [.init(id: collection.id.uuidString, name: "Design")])

        XCTAssertNil(patch(#"{"note": "", "removeTags": ["BUG"], "removeCollections": ["\#(collection.id.uuidString)"], "starred": false}"#))
        let after = LibraryAPI.fields(upload, snapshot: store.snapshot)
        XCTAssertFalse(after.starred)
        XCTAssertNil(after.note, "empty clears")
        XCTAssertEqual(after.tags, ["ui"])
        XCTAssertTrue(after.collections.isEmpty)
    }

    func testPatchErrors() throws {
        XCTAssertEqual(patch("not json")?.status, 400)
        XCTAssertEqual(patch(#"{"addCollections": ["\#(UUID().uuidString)"]}"#)?.status, 404)
        XCTAssertEqual(patch(#"{"addTags": ["say \"hi\""]}"#)?.status, 400)
        let many = (0..<21).map { "\"t\($0)\"" }.joined(separator: ",")
        let failure = patch("{\"addTags\": [\(many)]}")
        XCTAssertEqual(failure, .init(status: 400, message: "Too many tags on this upload (20 at most)."))
        XCTAssertTrue(store.snapshot.tags.isEmpty, "nothing changes when the request fails")
        XCTAssertNil(patch("{}"))
    }

    func testTagsAndCollectionsListsCountVisibleUploads() throws {
        XCTAssertNil(patch(#"{"addTags": ["Bug"]}"#))
        let tags = LibraryAPI.tags(store, visible: [upload.id])
        XCTAssertEqual(tags.map(\.name), ["Bug"])
        XCTAssertEqual(tags.first?.count, 1)
        XCTAssertEqual(LibraryAPI.tags(store, visible: []).first?.count, 0, "trashed and deleted uploads aren't counted")
        let json = String(decoding: try JSONEncoder().encode(tags), as: UTF8.self)
        XCTAssertTrue(json.contains("\"color\":null"), "nulls are written out")
        _ = try store.createCollection(named: "Empty")
        XCTAssertEqual(LibraryAPI.collections(store, visible: [upload.id]).map(\.count), [0])
    }

    func testFilters() throws {
        XCTAssertNil(patch(#"{"addTags": ["Bug", "UI"], "starred": true}"#))
        let snapshot = store.snapshot
        XCTAssertTrue(LibraryAPI.matchesFilters(upload, snapshot: snapshot, tags: ["bug"], collectionID: nil, starredOnly: true))
        XCTAssertTrue(LibraryAPI.matchesFilters(upload, snapshot: snapshot, tags: ["bug", "ui"], collectionID: nil, starredOnly: false))
        XCTAssertFalse(LibraryAPI.matchesFilters(upload, snapshot: snapshot, tags: ["bug", "other"], collectionID: nil, starredOnly: false))
        XCTAssertFalse(LibraryAPI.matchesFilters(upload, snapshot: snapshot, tags: [], collectionID: UUID().uuidString, starredOnly: false))
        let query = LibraryQuery.parse("tag:bug is:starred")
        XCTAssertTrue(LibrarySearch.matches(LibrarySearchItem(record: upload, snapshot: snapshot), query: query))
    }

    func testRepeatableQueryParameter() {
        let request = HTTPRequest(method: "GET", path: "/v1/uploads", query: ["tag": "b"], headers: [:], body: Data(), bodyFile: nil,
                                  queryItems: [URLQueryItem(name: "tag", value: "a"), URLQueryItem(name: "tag", value: "b"), URLQueryItem(name: "limit", value: "5")])
        XCTAssertEqual(request.queryValues("tag"), ["a", "b"])
    }
}
