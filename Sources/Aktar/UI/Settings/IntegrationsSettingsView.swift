import AppKit
import SwiftUI

/// Settings > Integrations: what works with Aktar on this Mac (Finder,
/// Shortcuts, plugins, the `aktar` command and AI tools). The local API's
/// port and tokens are on the inner Developer page.
struct IntegrationsSettingsView: View {
    @State private var service = LocalAPIService.shared

    var body: some View {
        SettingsPage(title: "Integrations", subtitle: "Use Aktar from other apps on this Mac.") {
            SettingsSection(title: "macOS") {
                SettingsCard {
                    FinderExtensionRow()
                    SettingsCardDivider()
                    IntegrationRow(
                        title: "Shortcuts App",
                        subtitle: "Upload files or the clipboard, replace a file and get recent uploads in your own shortcuts."
                    ) {
                        Button("Open Shortcuts") { Self.openShortcuts() }
                    }
                }
            }

            PluginsSection()

            CommandLineSection(service: service)

            SettingsSection(title: "Developer") {
                SettingsCard {
                    IntegrationRow(
                        title: "Allow local connections",
                        subtitle: "Plugins, the command line and AI tools connect to Aktar from this Mac only. Every request needs a token."
                    ) {
                        Toggle("Allow local connections", isOn: $service.isEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    SettingsCardDivider()
                    HStack {
                        Text("Status")
                        Spacer()
                        LocalAPIStatusLabel(service: service)
                    }
                    .padding(12)
                    SettingsCardDivider()
                    SettingsLinkRow(page: .localAPI)
                }
            }
        }
    }

    private static func openShortcuts() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// A title, what it's for, and a control on the right.
private struct IntegrationRow<Trailing: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            trailing
        }
        .padding(12)
    }
}

// MARK: - Plugins

private struct PluginsSection: View {
    /// The apps found on this Mac, looked up again back from another app.
    @State private var apps: [PluginHost: URL] = [:]

    var body: some View {
        SettingsSection(title: "App Plugins") {
            SettingsCard {
                ForEach(Array(PluginHost.ordered { apps[$0] != nil }.enumerated()), id: \.element) { index, host in
                    if index > 0 { SettingsCardDivider() }
                    row(host)
                }
            }
            Text("Apps installed on this Mac come first.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        apps = Dictionary(uniqueKeysWithValues: PluginHost.allCases.compactMap { host in host.installedApp.map { (host, $0) } })
    }

    private func row(_ host: PluginHost) -> some View {
        HStack(spacing: 12) {
            Group {
                if let app = apps[host] {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                        .resizable()
                } else {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: host.name)
                Text(Self.subtitle(host))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Get Extension") { NSWorkspace.shared.open(host.pageURL) }
                .accessibilityLabel(Text("Get Extension") + Text(verbatim: ", \(host.name)"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private static func subtitle(_ host: PluginHost) -> LocalizedStringKey {
        switch host {
        case .raycast: "Upload files and the clipboard, search your history and browse your buckets."
        case .vscode, .jetbrains: "Upload files and images from the editor."
        case .obsidian, .logseq, .joplin: "Upload the images and files in your notes."
        }
    }
}

// MARK: - AI tools and the command line

private struct CommandLineSection: View {
    @Bindable var service: LocalAPIService
    @State private var cli: InstalledCLI?
    /// False until the first look, so the install row doesn't flash.
    @State private var didLook = false
    @AppStorage(MCPClient.settingKey) private var clientName = MCPClient.claudeCode.rawValue
    @AppStorage(MCPClient.folderKey) private var folder = ""

    private var client: MCPClient { MCPClient(rawValue: clientName) ?? .claudeCode }

    var body: some View {
        SettingsSection(title: "AI Tools and Command Line") {
            SettingsCard {
                commandRow
                if let cli {
                    if cli.isOutdated {
                        CopyableCode(text: InstalledCLI.updateCommand, button: "Copy Command")
                    }
                } else if didLook {
                    CopyableCode(text: InstalledCLI.installCommand(), button: "Copy Command")
                }
                SettingsCardDivider()
                if service.isEnabled {
                    connectRow
                } else {
                    turnOnRow
                }
                SettingsCardDivider()
                clientRow
                SettingsCardDivider()
                folderRow
                if !folder.isEmpty {
                    CopyableCode(
                        text: client.setup(folder: folder, cli: cli, codeCommand: client == .vscode ? MCPClient.codeCommand() : "code"),
                        button: client.configFile == nil ? "Copy Command" : "Copy Configuration"
                    )
                }
            }
            HStack(alignment: .firstTextBaseline) {
                if !folder.isEmpty {
                    Group {
                        if let file = client.configFile {
                            Text("Add it to \(file).")
                        } else {
                            Text("Run the command in Terminal.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Setup Guide") {
                    NSWorkspace.shared.open(URL(string: "mcp/", relativeTo: AppInfo.website)?.absoluteURL ?? AppInfo.website)
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .task { await look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await look() }
        }
    }

    private func look() async {
        let home = FinderIndexWriter.realHome
        cli = await Task.detached(priority: .userInitiated) { InstalledCLI.find(home: home) }.value
        didLook = true
    }

    private var commandRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "Aktar CLI")
                Text(cli == nil && didLook
                     ? "Not found in the usual folders. If you have it anyway, go on with the next step."
                     : "Upload from Terminal. AI tools connect to Aktar with it too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let cli {
                HStack(spacing: 6) {
                    Image(systemName: cli.isOutdated ? "arrow.up.circle.fill" : "circle.fill")
                        .font(cli.isOutdated ? .body : .system(size: 8))
                        .foregroundStyle(cli.isOutdated ? .orange : .green)
                    Text(cli.isOutdated ? "Update available" : "Installed")
                    if let version = cli.homebrewVersion {
                        Text(verbatim: version).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            } else if didLook {
                Text("Not found").foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private var connectRow: some View {
        IntegrationRow(
            title: "Connect the command",
            subtitle: "Once: run aktar login in Terminal and paste the token."
        ) {
            CopyButton(title: "Copy Token") { ClipboardService.copySecret(service.token) }
                .disabled(service.token.isEmpty)
        }
    }

    private var turnOnRow: some View {
        IntegrationRow(
            title: "Local connections are off",
            subtitle: "The command and AI tools can\u{2019}t reach Aktar until you turn them on."
        ) {
            Button("Turn On") { service.isEnabled = true }
        }
    }

    private var clientRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("AI Tool")
                Text("It can upload files, search your uploads and make links.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("AI Tool", selection: $clientName) {
                ForEach(MCPClient.allCases) { client in
                    Text(verbatim: client.name).tag(client.rawValue)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    private var folderRow: some View {
        IntegrationRow(
            title: "Folder it may upload from",
            subtitle: "Files outside this folder aren\u{2019}t uploaded. Choose one to see how to add Aktar."
        ) {
            if !folder.isEmpty {
                Text(verbatim: Self.shortened(folder))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 160, alignment: .trailing)
                    .help(folder)
            }
            Button("Choose\u{2026}", action: chooseFolder)
        }
    }

    /// With "~" for the user's home, which isn't the app's (its container).
    private static func shortened(_ path: String) -> String {
        let home = FinderIndexWriter.realHome
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if !folder.isEmpty { panel.directoryURL = URL(fileURLWithPath: folder) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url.path
    }
}

/// A command or config in a code box, with a button that copies it.
private struct CopyableCode: View {
    let text: String
    let button: LocalizedStringKey

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            Text(verbatim: text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color.secondary.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            CopyButton(title: button) { ClipboardService.copy(text) }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

/// Says "Copied" for a moment.
private struct CopyButton: View {
    let title: LocalizedStringKey
    let copy: () -> Void
    @State private var didCopy = false

    var body: some View {
        Button(didCopy ? "Copied" : title) {
            copy()
            didCopy = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                didCopy = false
            }
        }
    }
}

// MARK: - Developer

/// Settings > Integrations > Port and API Tokens.
struct LocalAPISettingsContent: View {
    @State private var service = LocalAPIService.shared
    @State private var portText = ""

    var body: some View {
        SettingsCard {
            HStack {
                Text("Status")
                Spacer()
                LocalAPIStatusLabel(service: service)
            }
            .padding(12)
            SettingsCardDivider()
            IntegrationRow(title: "Port", subtitle: "Change it only if another app already uses this one.") {
                TextField("Port", text: $portText)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    .onSubmit(applyPort)
            }
        }
        .onAppear { portText = String(service.port) }

        APITokensSection(service: service)
    }

    private func applyPort() {
        guard let value = UInt16(portText.trimmingCharacters(in: .whitespaces)), value >= 1024 else {
            portText = String(service.port)
            return
        }
        service.port = value
    }
}

private struct LocalAPIStatusLabel: View {
    let service: LocalAPIService

    var body: some View {
        switch service.status {
        case .off:
            Label("Off", systemImage: "circle")
                .foregroundStyle(.secondary)
        case .starting:
            Label("Starting\u{2026}", systemImage: "circle.dotted")
                .foregroundStyle(.secondary)
        case .running:
            Label {
                Text(verbatim: "127.0.0.1:\(service.port)")
            } icon: {
                Image(systemName: "circle.fill").foregroundStyle(.green)
            }
        case .failed(let message):
            Label {
                Text(verbatim: message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .help(message)
        }
    }
}
