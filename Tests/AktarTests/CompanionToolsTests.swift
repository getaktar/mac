import XCTest

/// Settings > Integrations: finding the `aktar` command and the text that
/// adds Aktar to an AI tool.
final class CompanionToolsTests: XCTestCase {
    private let homebrew = InstalledCLI(path: "/opt/homebrew/bin/aktar", homebrewVersion: "0.14.1")

    func testReadsHomebrewVersionFromTheLink() {
        XCTAssertEqual(InstalledCLI.homebrewVersion(inLink: "../Cellar/aktar-cli/0.9.0/bin/aktar"), "0.9.0")
        XCTAssertEqual(InstalledCLI.homebrewVersion(inLink: "../Cellar/aktar-cli/0.14.1_1/bin/aktar"), "0.14.1")
        XCTAssertNil(InstalledCLI.homebrewVersion(inLink: "../lib/node_modules/@getaktar/cli/dist/index.js"))
        XCTAssertNil(InstalledCLI.homebrewVersion(inLink: "../Cellar/other/1.0/bin/aktar"))
        XCTAssertNil(InstalledCLI.homebrewVersion(inLink: "../Cellar/aktar-cli"))
    }

    func testComparesVersionsByNumber() {
        XCTAssertTrue(InstalledCLI(path: "", homebrewVersion: "0.9.0").isOutdated)
        XCTAssertFalse(InstalledCLI(path: "", homebrewVersion: InstalledCLI.latestKnownVersion).isOutdated)
        XCTAssertFalse(InstalledCLI(path: "", homebrewVersion: "99.0.0").isOutdated)
        XCTAssertFalse(InstalledCLI(path: "", homebrewVersion: nil).isOutdated)
    }

    func testFindsTheCommandThroughItsLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cellar = root.appendingPathComponent("Cellar/aktar-cli/0.13.0/bin")
        let bin = root.appendingPathComponent("bin")
        for folder in [cellar, bin] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data().write(to: cellar.appendingPathComponent("aktar"))
        try FileManager.default.createSymbolicLink(atPath: bin.path + "/aktar", withDestinationPath: "../Cellar/aktar-cli/0.13.0/bin/aktar")

        XCTAssertEqual(InstalledCLI.find(in: ["/nowhere", bin.path]), InstalledCLI(path: bin.path + "/aktar", homebrewVersion: "0.13.0"))
        XCTAssertNil(InstalledCLI.find(in: ["/nowhere"]))
    }

    func testCommandsQuoteTheFolder() {
        XCTAssertEqual(MCPClient.claudeCode.setup(folder: "/Users/me/Projects", cli: homebrew),
                       "claude mcp add --scope user aktar -- aktar mcp --root /Users/me/Projects")
        XCTAssertEqual(MCPClient.codex.setup(folder: "/Users/me/It's $HOME; here", cli: nil),
                       #"codex mcp add aktar -- aktar mcp --root '/Users/me/It'\''s $HOME; here'"#)
        XCTAssertEqual(MCPClient.vscode.setup(folder: "/p", cli: nil, codeCommand: "/Applications/Visual Studio Code.app/code"),
                       #"'/Applications/Visual Studio Code.app/code' --add-mcp '{"args":["mcp","--root","/p"],"command":"aktar","name":"aktar"}'"#)
    }

    func testConfigurationIsValidJSON() throws {
        func entry(_ cli: InstalledCLI?) throws -> [String: Any] {
            let text = MCPClient.cursor.setup(folder: "/Users/me/\"Çalışma\"", cli: cli)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: [String: [String: Any]]])
            return try XCTUnwrap(object["mcpServers"]?["aktar"])
        }
        XCTAssertEqual(try entry(homebrew)["command"] as? String, "/opt/homebrew/bin/aktar")
        XCTAssertEqual(try entry(nil)["command"] as? String, "aktar")
        XCTAssertEqual(try entry(InstalledCLI(path: "/usr/local/bin/aktar", homebrewVersion: nil))["command"] as? String, "aktar")
        XCTAssertEqual(try entry(nil)["args"] as? [String], ["mcp", "--root", "/Users/me/\"Çalışma\""])
    }
}
