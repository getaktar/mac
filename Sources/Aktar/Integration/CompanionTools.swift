import AppKit

/// The `aktar` command (npm package @getaktar/cli) as far as the sandbox lets
/// Aktar see it: whether a file exists and where a link points, but not what
/// a file or folder holds. So Homebrew's copy is found with its version (it's
/// in the path), npm's in the usual folders without one, and one under nvm
/// not at all: "not found" never means "not installed".
struct InstalledCLI: Equatable, Sendable {
    var path: String
    /// Known for Homebrew's copy only.
    var homebrewVersion: String?

    /// The newest CLI when this version of Aktar came out. Compared with the
    /// installed one without asking a server; bump it with each release.
    static let latestKnownVersion = "0.14.1"
    static let updateCommand = "brew upgrade getaktar/tap/aktar-cli"

    var isOutdated: Bool {
        guard let homebrewVersion else { return false }
        return homebrewVersion.compare(Self.latestKnownVersion, options: .numeric) == .orderedAscending
    }

    static func installCommand(hasHomebrew: Bool = hasHomebrew) -> String {
        hasHomebrew ? "brew install getaktar/tap/aktar-cli" : "npm install -g @getaktar/cli"
    }

    static var hasHomebrew: Bool {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].contains(where: FileManager.default.fileExists)
    }

    /// `home` is the user's, not the app's container.
    static func find(home: String) -> InstalledCLI? {
        let folders = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/.npm-global/bin",
                       "\(home)/Library/pnpm", "\(home)/.bun/bin", "\(home)/.volta/bin"]
        return find(in: folders)
    }

    static func find(in folders: [String]) -> InstalledCLI? {
        folders.lazy.map { "\($0)/aktar" }
            .first(where: FileManager.default.fileExists)
            .map { path in
                let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
                return InstalledCLI(path: path, homebrewVersion: target.flatMap(homebrewVersion(inLink:)))
            }
    }

    /// "../Cellar/aktar-cli/0.14.1/bin/aktar" -> "0.14.1", without the
    /// revision Homebrew may add ("0.14.1_1").
    static func homebrewVersion(inLink target: String) -> String? {
        let parts = target.split(separator: "/")
        guard let index = parts.firstIndex(of: "Cellar"), index + 2 < parts.count, parts[index + 1] == "aktar-cli" else { return nil }
        return parts[index + 2].split(separator: "_").first.map(String.init)
    }
}

/// An AI tool that can run `aktar mcp`, and what adds it there: a command,
/// or a JSON entry for the tool's config file.
enum MCPClient: String, CaseIterable, Identifiable {
    case claudeCode
    case codex
    case cursor
    case vscode

    static let settingKey = "integrationsMCPClient"
    static let folderKey = "integrationsMCPFolder"

    var id: Self { self }

    var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .vscode: "VS Code"
        }
    }

    /// The file the entry goes in, for tools without a command.
    var configFile: String? {
        self == .cursor ? "~/.cursor/mcp.json" : nil
    }

    /// What to copy. `folder` is the only one the tool may upload from.
    /// `codeCommand` is VS Code's command, which isn't always on the PATH.
    func setup(folder: String, cli: InstalledCLI?, codeCommand: String = "code") -> String {
        let arguments = ["mcp", "--root", folder]
        // Apps don't always see the shell's PATH. Homebrew's path stays the
        // same after updates and finds Node by itself; others may not.
        let command = cli.flatMap { $0.homebrewVersion == nil ? nil : $0.path } ?? "aktar"
        switch self {
        case .claudeCode:
            return "claude mcp add --scope user aktar -- aktar mcp --root \(Self.shellQuoted(folder))"
        case .codex:
            return "codex mcp add aktar -- aktar mcp --root \(Self.shellQuoted(folder))"
        case .cursor:
            return Self.json(["mcpServers": ["aktar": ["command": command, "args": arguments]]], pretty: true)
        case .vscode:
            let entry = Self.json(["name": "aktar", "command": command, "args": arguments], pretty: false)
            return "\(Self.shellQuoted(codeCommand)) --add-mcp \(Self.shellQuoted(entry))"
        }
    }

    /// `code` when it's on the usual PATH, otherwise the one inside the app.
    static func codeCommand() -> String {
        if ["/usr/local/bin/code", "/opt/homebrew/bin/code"].contains(where: FileManager.default.fileExists) { return "code" }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode") else { return "code" }
        return app.appendingPathComponent("Contents/Resources/app/bin/code").path
    }

    static func shellQuoted(_ text: String) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789/._-+@%")
        if !text.isEmpty, text.unicodeScalars.allSatisfy(safe.contains) { return text }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func json(_ object: [String: Any], pretty: Bool) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: options) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
