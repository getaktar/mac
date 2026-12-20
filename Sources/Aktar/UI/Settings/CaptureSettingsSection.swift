import AppKit
import SwiftUI

/// Settings > Screenshots: which screenshot tool Capture runs, and
/// how to set it up (docs/capture-tools.md).
struct CaptureSettingsSection: View {
    @Environment(AppState.self) private var appState
    @AppStorage(CaptureTool.settingKey) private var toolID = CaptureTool.system.rawValue
    /// Refreshed when Aktar comes back to the front (after installing one).
    @State private var tools = CaptureTool.ordered
    @State private var installed: Set<CaptureTool> = Set(CaptureTool.allCases.filter(\.isInstalled))
    @State private var folderPath: String?
    @State private var helperInstalled = FlameshotHelper.isInstalled
    @AppStorage(CaptureSettings.afterCaptureKey) private var afterCapture = CaptureSettings.AfterCapture.upload.rawValue

    private var tool: CaptureTool { CaptureTool(rawValue: toolID) ?? .system }

    var body: some View {
        SettingsSection(title: "Capture tool") {
            SettingsCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Capture with")
                        Text("The tool that takes the screenshot. Aktar\u{2019}s own has an editor; so do CleanShot X, Shottr, macshot and Flameshot, for annotating it before it\u{2019}s uploaded.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Picker("Capture with", selection: $toolID) {
                        ForEach(tools) { option in
                            if installed.contains(option) {
                                Text(verbatim: option.name).tag(option.rawValue)
                            } else {
                                Text("\(option.name) (not installed)").tag(option.rawValue)
                            }
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(12)


                if tool == .aktar {
                    aktarSettings
                }

                if tool != .system && tool != .aktar {
                    if !installed.contains(tool) {
                        SettingsCardDivider()
                        HStack {
                            Text("\(tool.name) isn\u{2019}t installed on this Mac.")
                                .font(.callout)
                            Spacer()
                            if let website = tool.website {
                                Button("Get \(tool.name)") { NSWorkspace.shared.open(website) }
                            }
                        }
                        .padding(12)
                    }

                    SettingsCardDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(tool.setupSteps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: "\(index + 1).")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(verbatim: step)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)

                    if tool == .flameshot {
                        SettingsCardDivider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Flameshot helper")
                                Text("A small script in Aktar\u{2019}s Application Scripts folder that starts Flameshot\u{2019}s capture. Aktar can\u{2019}t put it there by itself.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if helperInstalled {
                                Label("Installed", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .font(.callout)
                            } else {
                                Button("Install Helper\u{2026}") {
                                    helperInstalled = FlameshotHelper.install()
                                }
                            }
                        }
                        .padding(12)
                    }

                    if tool.usesSaveFolder {
                        SettingsCardDivider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Save folder")
                                Text("Optional. An image \(tool.name) saves here while Aktar waits is uploaded too; copying works without it. Aktar waits up to 10 minutes.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let folderPath {
                                    Text(verbatim: folderPath)
                                        .font(.caption)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            Spacer()
                            if folderPath != nil {
                                Button("Remove") {
                                    tool.saveFolderBookmark = nil
                                    folderPath = nil
                                }
                            }
                            Button("Choose\u{2026}") { chooseFolder() }
                        }
                        .padding(12)
                    }

                    SettingsCardDivider()
                    HStack {
                        Text("Try it: the image is uploaded and its link copied.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Capture Now") { appState.capture(paste: false) }
                            .disabled(!installed.contains(tool))
                    }
                    .padding(12)
                }
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: toolID) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    /// Aktar's own capture (docs/capture-editor.md, "Settings").
    @ViewBuilder
    private var aktarSettings: some View {
        SettingsCardDivider()
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("After a capture")
                Text("What Enter does once an area is picked. The toolbar under the area has the other actions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Picker("After a capture", selection: $afterCapture) {
                ForEach(CaptureSettings.AfterCapture.allCases) { option in
                    Text(verbatim: option.title).tag(option.rawValue)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        .padding(12)
        SettingsCardDivider()
        HStack {
            Text("Try it: the image is uploaded and its link copied.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Capture Now") { appState.capture(paste: false) }
        }
        .padding(12)
    }

    private func refresh() {
        tools = CaptureTool.ordered
        installed = Set(CaptureTool.allCases.filter(\.isInstalled))
        folderPath = tool.saveFolderPath
        helperInstalled = FlameshotHelper.isInstalled
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the folder \(tool.name) saves screenshots to.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        tool.saveFolderBookmark = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        folderPath = tool.saveFolderPath
    }
}

/// Settings > Screenshots > Capture Options: Aktar's own capture.
struct CaptureOptionsCard: View {
    @AppStorage(CaptureSettings.delayKey) private var delay = 0
    @AppStorage(CaptureSettings.retentionKey) private var retentionDays = 30
    @AppStorage(CaptureSettings.windowShadowKey) private var windowShadow = true

    var body: some View {
        SettingsCard {
            HStack {
                Text("Capture delay")
                Spacer()
                Picker("Capture delay", selection: $delay) {
                    Text("None").tag(0)
                    ForEach(CaptureSettings.delays.filter { $0 > 0 }, id: \.self) { seconds in
                        Text("\(seconds) seconds").tag(seconds)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            .padding(12)
            SettingsCardDivider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep captures for")
                    Text("Captures stay on this Mac for Edit Again and Recent Captures. Ones behind a starred upload are kept.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Picker("Keep captures for", selection: $retentionDays) {
                    ForEach(CaptureSettings.retentionChoices, id: \.self) { days in
                        if days == 0 {
                            Text("Forever").tag(0)
                        } else {
                            Text("\(days) days").tag(days)
                        }
                    }
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: retentionDays) { _, _ in CaptureCenter.shared.sweep() }
            }
            .padding(12)
            SettingsCardDivider()
            SettingsToggleRow(
                title: "Include window shadow",
                subtitle: "A window picked with a click keeps its shadow.",
                isOn: $windowShadow
            )
        }
    }
}

/// Settings > Privacy & Security: the sensitive info check
/// (docs/sensitive-info-vectors.json has its patterns).
struct SensitiveCheckSection: View {
    @AppStorage(CaptureSettings.sensitiveCheckKey) private var checksSensitive = true

    var body: some View {
        SettingsSection(title: "Before uploading") {
            SettingsCard {
                SettingsToggleRow(
                    title: "Check for sensitive info before uploading",
                    subtitle: "Looks for API keys, tokens, private keys, email addresses, card numbers, IBANs and phone numbers in screenshots, images and text, on this Mac, and asks before they go up. Watched folders, the local API and Shortcuts don\u{2019}t wait: a notification says what was found.",
                    isOn: $checksSensitive
                )
            }
        }
    }
}
