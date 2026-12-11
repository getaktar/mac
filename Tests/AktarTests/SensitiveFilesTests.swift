import XCTest

/// docs/checks-and-extras.md, part 1: sensitive info in PDFs, text files,
/// ZIPs and folders against docs/sensitive-files-vectors.json and the
/// fixtures in docs/fixtures/.
final class SensitiveFilesTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sensitive-files-vectors", withExtension: "json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        return json
    }

    private func fixture(_ path: String) throws -> URL {
        let bundle = Bundle(for: Self.self)
        let folder = try XCTUnwrap(bundle.url(forResource: "fixtures", withExtension: nil))
        return folder.appendingPathComponent((path as NSString).lastPathComponent)
    }

    /// An item as the vectors write it.
    private func describe(_ item: SensitiveFiles.Item) -> [String: AnyHashable] {
        var result: [String: AnyHashable] = [:]
        switch item.location {
        case .page(let page): result["page"] = page
        case .entry(let entry): result["entry"] = entry
        case .metadata(let field): result["metadata"] = field
        }
        if item.byName { result["byName"] = true }
        if let name = item.authorName {
            result["kinds"] = ["author-name"]
            result["value"] = name
        } else if !item.byName {
            let order = SensitiveInfo.Kind.allCases
            result["kinds"] = item.kinds.sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }.map(\.rawValue)
        }
        return result
    }

    private func normalized(_ findings: [[String: Any]]) -> [[String: AnyHashable]] {
        findings.map { finding in
            var result: [String: AnyHashable] = [:]
            for (key, value) in finding {
                if let array = value as? [String] { result[key] = array }
                else if let number = value as? Int, key == "page" { result[key] = number }
                else if let bool = value as? Bool { result[key] = bool }
                else if let string = value as? String { result[key] = string }
            }
            return result
        }
    }

    func testLimitsMatchTheCode() throws {
        let limits = try XCTUnwrap(vectors()["limits"] as? [String: Int])
        XCTAssertEqual(limits["pdfMaxBytes"], SensitiveFiles.pdfMaxBytes)
        XCTAssertEqual(limits["pdfMaxPages"], SensitiveFiles.pdfMaxPages)
        XCTAssertEqual(limits["textMaxBytes"], SensitiveFiles.textMaxBytes)
        XCTAssertEqual(limits["textSniffBytes"], SensitiveFiles.textSniffBytes)
        XCTAssertEqual(limits["zipMaxBytes"], SensitiveFiles.zipMaxBytes)
        XCTAssertEqual(limits["zipMaxEntries"], SensitiveFiles.zipMaxEntries)
        XCTAssertEqual(limits["zipEntryTextMaxBytes"], SensitiveFiles.zipEntryTextMaxBytes)
        XCTAssertEqual(limits["zipTextTotalBytes"], SensitiveFiles.zipTextTotalBytes)
    }

    func testSecretEntryNames() throws {
        let names = try XCTUnwrap(vectors()["secretEntryNames"] as? [String: Any])
        for name in try XCTUnwrap(names["match"] as? [String]) {
            XCTAssertTrue(SensitiveFiles.isSecretName(name), name)
        }
        for name in try XCTUnwrap(names["noMatch"] as? [String]) {
            XCTAssertFalse(SensitiveFiles.isSecretName(name), name)
        }
    }

    func testTextRule() throws {
        let rule = try XCTUnwrap(vectors()["textRule"] as? [String: Any])
        for vector in try XCTUnwrap(rule["cases"] as? [[String: Any]]) {
            let hex = try XCTUnwrap(vector["hex"] as? String)
            var bytes: [UInt8] = []
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                bytes.append(UInt8(hex[index..<next], radix: 16)!)
                index = next
            }
            XCTAssertEqual(SensitiveFiles.text(of: Data(bytes)) != nil, vector["text"] as? Bool, vector["name"] as? String ?? hex)
        }
        // A character cut off at the end of the sniffed bytes.
        let cut = Data(repeating: 0x61, count: 8191) + Data([0xC3, 0xA7])
        XCTAssertNotNil(SensitiveFiles.text(of: cut))
        let broken = Data(repeating: 0x61, count: 8190) + Data([0xE9, 0x61, 0x61])
        XCTAssertNil(SensitiveFiles.text(of: broken))
    }

    func testPDFMetadata() throws {
        let section = try XCTUnwrap(vectors()["pdfMetadata"] as? [String: Any])
        for vector in try XCTUnwrap(section["cases"] as? [[String: Any]]) {
            let fields = try XCTUnwrap(vector["fields"] as? [String: String])
            let expected = normalized(try XCTUnwrap(vector["findings"] as? [[String: Any]]))
            XCTAssertEqual(SensitiveFiles.metadataItems(fields).map(describe), expected, "\(fields)")
        }
    }

    func testFixtures() throws {
        for vector in try XCTUnwrap(vectors()["fixtures"] as? [[String: Any]]) {
            let file = try XCTUnwrap(vector["file"] as? String)
            let url = try fixture(file)
            let type = vector["type"] as? String
            let items = try XCTUnwrap(type == "pdf" ? SensitiveFiles.scanPDF(url) : SensitiveFiles.scanZIP(url), file)
            let expected = normalized(try XCTUnwrap(vector["findings"] as? [[String: Any]]))
            XCTAssertEqual(items.map(describe), expected, file)
            if type == "zip" {
                XCTAssertEqual(ZipArchiveReader(url: url)?.entries.count, vector["entries"] as? Int, file)
                if let leaveOut = vector["leaveOut"] as? [String] {
                    XCTAssertEqual(SensitiveFiles.leftOutPaths(items), Set(leaveOut), file)
                }
            }
            if let sentence = vector["summaryEnglish"] as? String {
                XCTAssertEqual(SensitiveFiles.summary(filename: (file as NSString).lastPathComponent, items: items, locale: Locale(identifier: "en_US")), sentence, file)
            }
        }
    }

    func testSensitiveCheckTargets() throws {
        XCTAssertEqual(SensitiveFiles.target(for: try fixture("pdf-clean.pdf")), .pdf)
        XCTAssertEqual(SensitiveFiles.target(for: try fixture("zip-env.zip")), .zip)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(SensitiveFiles.target(for: folder), .folder)
        let log = folder.appendingPathComponent("server.log")
        try Data("line\n".utf8).write(to: log)
        XCTAssertEqual(SensitiveFiles.target(for: log), .text)
        let binary = folder.appendingPathComponent("blob.dat")
        try Data([0x00, 0x01]).write(to: binary)
        XCTAssertNil(SensitiveFiles.target(for: binary))
    }

    /// A folder Aktar zips: secret names, text with a key, and Leave Out.
    func testFolderScanAndLeaveOut() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            .appendingPathComponent("build", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("config"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let key = "sk-" + "aktarFolderTest" + "00000000000000001"
        try Data("server.pem body".utf8).write(to: folder.appendingPathComponent("server.pem"))
        try Data("token: \(key)\n".utf8).write(to: folder.appendingPathComponent("config/app.yml"))
        try Data("hello\n".utf8).write(to: folder.appendingPathComponent("readme.txt"))

        let items = try XCTUnwrap(SensitiveFiles.scanFolder(folder))
        XCTAssertEqual(items.map(describe), [
            ["entry": "config/app.yml", "kinds": ["api-key"]],
            ["entry": "server.pem", "byName": true],
        ])
        XCTAssertEqual(SensitiveFiles.summary(filename: "build", items: items, locale: Locale(identifier: "en_US")), "build has server.pem and 1 API key in config/app.yml")

        let left = SensitiveFiles.leftOutPaths(items)
        XCTAssertEqual(try FolderUpload.files(in: folder, excluding: left).map(\.relativePath), ["readme.txt"])
        let zip = try await FolderUpload.zip(folder, imageMetadata: .keepAll, excluding: left)
        defer { FolderUpload.removeZip(zip) }
        let names = try XCTUnwrap(ZipArchiveReader(url: zip)).entries.map(\.name).filter { !$0.hasSuffix("/") }
        XCTAssertEqual(names, ["build/readme.txt"])
    }

    func testPagesPhrase() {
        XCTAssertEqual(SensitiveFiles.pagesPhrase([3]), "on page 3")
        XCTAssertEqual(SensitiveFiles.pagesPhrase([3, 2, 3], locale: Locale(identifier: "en_US")), "on pages 2 and 3")
        XCTAssertEqual(SensitiveFiles.pagesPhrase([1, 2, 3, 4, 5], locale: Locale(identifier: "en_US")), "on pages 1, 2, 3, and 2 more pages")
    }
}
