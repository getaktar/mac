import AppKit

/// An app Aktar has a plugin for (Settings > Integrations). The icon comes
/// from the copy installed on this Mac; no other app's logo ships in Aktar.
enum PluginHost: String, CaseIterable, Identifiable {
    case raycast
    case vscode
    case obsidian
    case jetbrains
    case logseq
    case joplin

    var id: Self { self }

    /// Product names, the same in every language.
    var name: String {
        switch self {
        case .raycast: "Raycast"
        case .vscode: "VS Code"
        case .obsidian: "Obsidian"
        case .jetbrains: "JetBrains"
        case .logseq: "Logseq"
        case .joplin: "Joplin"
        }
    }

    /// The plugin's page on getaktar.com, which links to the right store.
    var pageURL: URL {
        URL(string: "\(rawValue)/", relativeTo: AppInfo.website)?.absoluteURL ?? AppInfo.website
    }

    /// JetBrains makes a family of IDEs; the first one found lends its icon.
    var bundleIDs: [String] {
        switch self {
        case .raycast: [RaycastApp.bundleID]
        case .vscode: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium"]
        case .obsidian: [ObsidianApp.bundleID]
        case .jetbrains:
            ["com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.WebStorm", "com.jetbrains.PhpStorm",
             "com.jetbrains.pycharm", "com.jetbrains.pycharm.ce", "com.jetbrains.goland", "com.jetbrains.rider",
             "com.jetbrains.CLion", "com.jetbrains.rubymine", "com.jetbrains.rustrover", "com.jetbrains.datagrip",
             "com.google.android.studio"]
        case .logseq: ["com.electron.logseq"]
        case .joplin: ["net.cozic.joplin-desktop"]
        }
    }

    var installedApp: URL? {
        bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    /// Installed ones first; otherwise the order above.
    static func ordered(isInstalled: (PluginHost) -> Bool) -> [PluginHost] {
        let installed = Set(allCases.filter(isInstalled))
        return allCases.filter(installed.contains) + allCases.filter { !installed.contains($0) }
    }
}
