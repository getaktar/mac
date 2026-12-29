import XCTest

/// The files previews download (PreviewDownload.swift): whole, or not at all
/// when they're over the limit.
final class PreviewDownloadTests: XCTestCase {
    private let request = URLRequest(url: URL(string: "https://cdn.example.com/notes.md")!)

    private func download(maxBytes: Int64) async throws -> Data? {
        try await PreviewDownload.data(for: request, maxBytes: maxBytes, through: RESTStub.session())
    }

    func testAFileUpToTheLimit() async throws {
        let file = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0) })
        RESTStub.shared.reset { _ in .init(status: 200, body: file, headers: ["Content-Length": "\(file.count)"]) }
        let whole = try await download(maxBytes: 100_000)
        XCTAssertEqual(whole, file)
        let over = try await download(maxBytes: 99_999)
        XCTAssertNil(over)
    }

    /// A server that doesn't say how long the file is.
    func testOverTheLimitWithoutALength() async throws {
        RESTStub.shared.reset { _ in .status(200, String(repeating: "a", count: 5_000)) }
        let whole = try await download(maxBytes: 5_000)
        XCTAssertEqual(whole?.count, 5_000)
        let over = try await download(maxBytes: 4_999)
        XCTAssertNil(over)
    }

    func testAnEmptyFile() async throws {
        RESTStub.shared.reset { _ in .status(200) }
        let empty = try await download(maxBytes: 10)
        XCTAssertEqual(empty, Data())
    }

    func testARefusedRequestIsAnError() async {
        RESTStub.shared.reset { _ in .status(403, "<Error>AccessDenied</Error>") }
        do {
            _ = try await download(maxBytes: 1_000)
            XCTFail("the error page isn't the file")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .badServerResponse)
        }
    }

    /// Another upload was selected before the download started.
    func testCancelling() async {
        RESTStub.shared.reset { _ in .status(200, "text") }
        let request = request
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PreviewDownload.data(for: request, maxBytes: 1_000, through: RESTStub.session())
        }
        do {
            _ = try await task.value
            XCTFail("a cancelled download gives no file")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }
    }
}
