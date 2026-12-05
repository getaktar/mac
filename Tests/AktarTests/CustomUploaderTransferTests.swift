import XCTest

/// A custom uploader in a QR transfer: format version 3, carrying
/// `httpUploader` (docs/custom-uploaders.md, "QR transfer").
final class CustomUploaderTransferTests: XCTestCase {
    private func destination() -> DestinationConfig {
        var uploader = HTTPUploader()
        uploader.headers = [.init(name: "Authorization", value: "Bearer {token}")]
        uploader.formFields = [.init(name: "reqtype", value: "fileupload")]
        uploader.fileField = "fileToUpload"
        uploader.url = "{json:data.url}"
        uploader.deletionURL = "{json:delete}"
        uploader.deleteMethod = "DELETE"
        uploader.source = .sharex
        return DestinationConfig(
            id: UUID(uuidString: "0B9E2E4C-2B57-4A6A-9C1F-5A7E8D3C2B10")!,
            name: "Zipline", preset: .customHTTP, endpoint: "https://files.example.com/api/upload",
            region: "", bucket: "", publicBaseURL: "", objectPathTemplate: "{filename}.{ext}",
            forcePathStyle: false, isDefault: false, httpUploader: uploader
        )
    }

    func testRoundTripAsVersion3() throws {
        let config = destination()
        XCTAssertEqual(DestinationTransfer.formatVersion(for: config), 3)
        let credentials = StorageCredentials(accessKeyId: "", secretAccessKey: "tok-123", sessionToken: nil)
        let payload = DestinationTransfer.Payload(destination: config, credentials: credentials, customTemplate: nil)
        let plaintext = try DestinationTransfer.encodePayload(payload)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
        XCTAssertEqual(root["v"] as? Int, 3)

        let decoded = try DestinationTransfer.decodePayload(plaintext)
        XCTAssertEqual(decoded.destination.kind, .http)
        XCTAssertEqual(decoded.destination.httpUploader, config.httpUploader)
        XCTAssertEqual(decoded.destination.publicBaseURL, "")
        XCTAssertEqual(decoded.credentials.secretAccessKey, "tok-123")

        let code = DestinationTransfer.generateCode()
        let link = try DestinationTransfer.seal(payload, code: DestinationTransfer.normalizeCode(code)!)
        let opened = try DestinationTransfer.open(link, code: code)
        XCTAssertEqual(opened.destination.httpUploader?.fileField, "fileToUpload")

        // No token at all is fine.
        let anonymous = try DestinationTransfer.decodePayload(DestinationTransfer.encodePayload(.init(destination: config, credentials: .init(accessKeyId: "", secretAccessKey: "", sessionToken: nil), customTemplate: nil)))
        XCTAssertEqual(anonymous.credentials.secretAccessKey, "")
    }

    func testRefusesAnUploaderItCantRun() throws {
        var config = destination()
        config.httpUploader?.url = "{random:a|b}"
        let plaintext = try DestinationTransfer.encodePayload(.init(destination: config, credentials: .init(accessKeyId: "", secretAccessKey: "", sessionToken: nil), customTemplate: nil))
        XCTAssertThrowsError(try DestinationTransfer.decodePayload(plaintext))
        config = destination()
        config.endpoint = "http://files.example.com/upload"
        let insecure = try DestinationTransfer.encodePayload(.init(destination: config, credentials: .init(accessKeyId: "", secretAccessKey: "", sessionToken: nil), customTemplate: nil))
        XCTAssertThrowsError(try DestinationTransfer.decodePayload(insecure))
    }

    func testDestinationsJSONKeepsTheUploader() throws {
        let config = destination()
        let decoded = try JSONDecoder().decode(DestinationConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.httpUploader, config.httpUploader)
        XCTAssertFalse(decoded.capabilities.keys)
        XCTAssertFalse(decoded.usesTrash)
        XCTAssertEqual(decoded.storageLocation, "files.example.com")
    }
}
