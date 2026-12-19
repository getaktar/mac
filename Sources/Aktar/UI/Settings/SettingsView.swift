import AppKit
import FinderSync
import KeyboardShortcuts
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case destinations
    case watchedFolders
    case sync
    case output
    case integrations
    case about

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .general:
            return "General"
        case .destinations:
            return "Destinations"
        case .watchedFolders:
            return "Watched Folders"
        case .sync:
            return "Sync"
        case .output:
            return "Output"
        case .integrations:
            return "Integrations"
        case .about:
            return "About"
        }
    }

    var symbolName: String {
        switch self {
        case .general:
            return "gearshape.fill"
        case .destinations:
            return "cloud.fill"
        case .watchedFolders:
            return "eye.fill"
        case .sync:
            return "arrow.triangle.2.circlepath"
        case .output:
            return "square.on.square.fill"
        case .integrations:
            return "puzzlepiece.extension.fill"
        case .about:
            return "info.circle.fill"
        }
    }

    /// The tile behind the sidebar icon, as in System Settings.
    var tint: Color {
        switch self {
        case .general, .about: return Color(red: 0.55, green: 0.55, blue: 0.58)
        case .destinations: return Color(red: 0.0, green: 0.48, blue: 1.0)
        case .watchedFolders: return Color(red: 0.07, green: 0.65, blue: 0.62)
        case .sync: return Color(red: 0.60, green: 0.35, blue: 0.85)
        case .output: return Color(red: 1.0, green: 0.45, blue: 0.10)
        case .integrations: return Color(red: 0.20, green: 0.68, blue: 0.40)
        }
    }
}

/// A sidebar icon on its coloured rounded tile.
struct SettingsTabIcon: View {
    let tab: SettingsTab

    var body: some View {
        Image(systemName: tab.symbolName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(tab.tint.gradient))
    }
}

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTab: SettingsTab? = .general

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(200)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(width: .infinity, height: .infinity)
        // aktar://watch and "Watch Folder with Aktar" open a given tab.
        .onAppear(perform: showRequestedTab)
        .onChange(of: appState.requestedSettingsTab) { showRequestedTab() }
    }

    private func showRequestedTab() {
        guard let raw = appState.requestedSettingsTab else { return }
        appState.requestedSettingsTab = nil
        if let tab = SettingsTab(rawValue: raw) { selectedTab = tab }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selectedTab) {
            ForEach(SettingsTab.allCases) { tab in
                Label {
                    Text(tab.title)
                } icon: {
                    SettingsTabIcon(tab: tab)
                }
                .tag(tab)
            }
        }
        .navigationTitle("Settings")
        .ignoresSafeArea(.container, edges: .leading)
        .safeAreaInset(edge: .bottom) {
            sidebarFooter
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch selectedTab ?? .general {
        case .general:
            GeneralSettingsView()

        case .destinations:
            DestinationsSettingsView()

        case .watchedFolders:
            WatchedFoldersSettingsView()

        case .sync:
            SyncSettingsView()

        case .output:
            OutputSettingsView()

        case .integrations:
            IntegrationsSettingsView()

        case .about:
            AboutSettingsView()
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private var sidebarFooter: some View {
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String {
            Text(verbatim: "Aktar \(version)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 14)
        }
    }
}

private struct GeneralSettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage(DockIcon.defaultsKey) private var showDockIcon = true
    @AppStorage(UploadManager.showNotificationKey) private var showNotification = true
    @AppStorage("closePopoverAfterUpload") private var closePopover = true
    @AppStorage(UploadManager.reuseDuplicatesKey) private var reuseDuplicates = true
    @AppStorage(UploadManager.instantLinksKey) private var instantLinks = true
    @AppStorage(CopiedLink.shiftDefaultsKey) private var shiftCopiedLink = CopiedLink.file.rawValue
    @AppStorage(TextRecognition.Format.settingKey) private var textFormat = TextRecognition.Format.plain.rawValue
    /// docs/checks-and-extras.md, part 2.
    @AppStorage(LinkHealthMonitor.defaultsKey) private var checksLinksDaily = true
    @State private var language = AppLanguage.override
    /// Refreshed when Aktar comes back to the front (after System Settings).
    @State private var canRecordScreen = ScreenCapture.hasPermission
    @State private var canPaste = PasteService.hasPermission
    /// Nil until measured.
    @State private var thumbnailUsage: Int64?
    @State private var isConfirmingThumbnailClear = false
    @State private var showsAllShortcuts = false

    /// The rows of Shortcuts, shown or not.
    private let shortcutCount = 10

    /// "Version 0.29.0 · checks automatically every day".
    private func updatesSubtitle(automatic: Bool) -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return automatic
            ? String(localized: "Version \(version) · checks automatically every day")
            : String(localized: "Version \(version)")
    }

    var body: some View {
        SettingsPage(title: "General", subtitle: "Control how the app behaves.") {
            SettingsSection(title: "App") {
                @Bindable var updater = appState.updater
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("App language")
                            Text("Follows your Mac\u{2019}s language unless you pick one here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("App language", selection: $language) {
                            Text("System Default").tag(String?.none)
                            Divider()
                            ForEach(AppLanguage.supported, id: \.code) { language in
                                Text(verbatim: language.name).tag(Optional(language.code))
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .onChange(of: language) { _, newValue in
                            AppLanguage.override = newValue
                        }
                    }
                    .padding(12)

                    if language != AppLanguage.atLaunch {
                        SettingsCardDivider()
                        HStack {
                            Text("Restart Aktar to apply the new language.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Restart Now") { AppLanguage.relaunch() }
                        }
                        .padding(12)
                    }
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Open at login",
                        subtitle: "Open the app automatically when you sign in",
                        isOn: launchAtLoginBinding
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Show Dock icon",
                        subtitle: "While a window such as Library or Settings is open. Off keeps the app in the menu bar only.",
                        isOn: $showDockIcon
                    )
                    .onChange(of: showDockIcon) { _, _ in DockIcon.update() }
                    SettingsCardDivider()
                    LibraryDefaultLayoutRow()
                    SettingsCardDivider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Updates")
                            Text(updatesSubtitle(automatic: updater.automaticallyChecksForUpdates))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Check Now") { updater.checkForUpdates() }
                            .disabled(!updater.canCheckForUpdates)
                    }
                    .padding(12)
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Automatically check for updates",
                        subtitle: "Look for a new version on GitHub once a day",
                        isOn: $updater.automaticallyChecksForUpdates
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Automatically install updates",
                        subtitle: "Download new versions in the background and install them when Aktar quits",
                        isOn: $updater.automaticallyDownloadsUpdates
                    )
                    .disabled(!updater.automaticallyChecksForUpdates)
                }
            }

            CaptureSettingsSection()

            SettingsSection(title: "Shortcuts") {
                SettingsCard {
                    ShortcutRow(
                        name: .uploadFromClipboard,
                        title: "Paste & upload from anywhere",
                        subtitle: "Uploads what\u{2019}s on the clipboard: a file, an image, text, or the file a copied link points to. Works even when the panel is closed. Click to record, or press Delete to clear it."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .captureAndUpload,
                        title: "Capture and upload",
                        subtitle: "Select an area, or press Space to pick a window. The screenshot is uploaded and its link copied."
                    )
                    SettingsCardDivider()
                    ShortcutRow(
                        name: .recordScreen,
                        title: "Record screen",
                        subtitle: "Pick an area, a window or the whole screen and record it as an MP4. Press it again to stop."
                    )
                    if showsAllShortcuts {
                        SettingsCardDivider()
                        ShortcutRow(
                            name: .uploadClipboardAndPaste,
                            title: "Upload clipboard and paste the link",
                            subtitle: "The same, then pastes the link where you\u{2019}re typing, ready for GitHub, Slack or Linear."
                        )
                        SettingsCardDivider()
                        ShortcutRow(
                            name: .renameAndUploadFromClipboard,
                            title: "Rename and upload clipboard",
                            subtitle: "Asks for the file\u{2019}s name first, then uploads it like the shortcut above."
                        )
                        SettingsCardDivider()
                        ShortcutRow(
                            name: .captureUploadAndPaste,
                            title: "Capture, upload and paste the link",
                            subtitle: "The same, then pastes the link where you were typing."
                        )
                        SettingsCardDivider()
                        ShortcutRow(
                            name: .copyTextFromScreen,
                            title: "Copy text from screen",
                            subtitle: "Select an area and its text is copied, read on this Mac. Nothing is uploaded."
                        )
                        SettingsCardDivider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Copy text as")
                                Text("Markdown keeps tables as tables. JSON has every piece of text with its place in the picture.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Picker("Copy text as", selection: $textFormat) {
                                Text("Plain Text").tag(TextRecognition.Format.plain.rawValue)
                                Text("Markdown").tag(TextRecognition.Format.markdown.rawValue)
                                Text("JSON").tag(TextRecognition.Format.json.rawValue)
                            }
                            .labelsHidden()
                            .fixedSize()
                        }
                        .padding(12)
                        SettingsCardDivider()
                        ShortcutRow(
                            name: .readQRCode,
                            title: "Read QR code",
                            subtitle: "Select an area with a QR code in it. Aktar shows what it says, with Open Link for a web link and Copy. Nothing is uploaded."
                        )
                        SettingsCardDivider()
                        ShortcutRow(
                            name: .startOrFinishSteps,
                            title: "Start or finish steps",
                            subtitle: "Starts a step-by-step guide: every capture becomes a numbered step with a caption. Press it again to finish and upload the guide as one page."
                        )
                        SettingsCardDivider()
                        ShortcutRow(
                            name: .undoLastUpload,
                            title: "Undo the last upload",
                            subtitle: "For 10 seconds after an upload: deletes the file and its short link, and puts back what was on the clipboard. The upload\u{2019}s notification has Undo too."
                        )
                    }
                }
                HStack {
                    if !showsAllShortcuts {
                        Text("Showing 3 of \(shortcutCount). Show All lists OCR, QR, Steps and more.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(showsAllShortcuts ? "Show Fewer" : "Show All") {
                        withAnimation(Motion.animation(.easeOut(duration: 0.15))) { showsAllShortcuts.toggle() }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                .padding(.horizontal, 2)
            }

            SettingsSection(title: "Permissions") {
                SettingsCard {
                    PermissionRow(
                        title: String(localized: "Screen Recording"),
                        subtitle: "For Capture, with Aktar\u{2019}s own overlay or macOS\u{2019}s screenshot tool.",
                        isAllowed: canRecordScreen
                    ) {
                        if !CGRequestScreenCaptureAccess() { SystemSettingsLink.open(.screenRecording) }
                        canRecordScreen = ScreenCapture.hasPermission
                    }
                    SettingsCardDivider()
                    PermissionRow(
                        title: PasteService.permissionPaneName,
                        subtitle: "For pasting links where you\u{2019}re typing: Aktar presses \u{2318}V for you.",
                        isAllowed: canPaste
                    ) {
                        if !CGRequestPostEventAccess() { SystemSettingsLink.open(.accessibility) }
                        canPaste = PasteService.hasPermission
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                canRecordScreen = ScreenCapture.hasPermission
                canPaste = PasteService.hasPermission
            }

            RecordingSettingsSection()

            SettingsSection(title: "Shared links") {
                SettingsCard {
                    SettingsToggleRow(
                        title: "Check shared links daily",
                        subtitle: "Once a day, Aktar asks each link of the last 90 days whether it still works, and tells you when one stopped. Only the links themselves are contacted.",
                        isOn: $checksLinksDaily
                    )
                }
            }

            FinderExtensionSection()

            SettingsSection(title: "Uploads") {
                SettingsCard {
                    SettingsToggleRow(
                        title: "Show notification after upload",
                        subtitle: "Notify me when an upload completes",
                        isOn: $showNotification
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Close popover after upload",
                        subtitle: "Automatically close after a successful upload",
                        isOn: $closePopover
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Reuse links for duplicate files",
                        subtitle: "When a file you already uploaded to the same destination comes up again, Aktar copies its existing link instead of uploading it again.",
                        isOn: $reuseDuplicates
                    )
                    SettingsCardDivider()
                    SettingsToggleRow(
                        title: "Copy the link right away",
                        subtitle: "Copies the link as soon as Aktar knows where the file goes, before the upload finishes, so even a large video doesn\u{2019}t keep you waiting. The link works once the upload is done. Offline, it waits and uploads when you\u{2019}re back online.",
                        isOn: $instantLinks
                    )
                    SettingsCardDivider()
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Holding Shift copies")
                            Text("Hold Shift while dropping, pasting or choosing files to copy this link instead of the destination\u{2019}s Link to copy, without a short link.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Picker("Holding Shift copies", selection: $shiftCopiedLink) {
                            Text("Direct File Link").tag(CopiedLink.file.rawValue)
                            Text("Page Link").tag(CopiedLink.page.rawValue)
                            Text("Nothing Different").tag(CopiedLink.best.rawValue)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .padding(12)
                }
            }

            TextSearchSettingsSection()

            TranscriptSettingsSection()

            RequestsSettingsSection()

            SettingsSection(title: "Thumbnails") {
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Thumbnails on this Mac")
                            Group {
                                if let thumbnailUsage {
                                    Text(verbatim: ByteCountFormatter.string(fromByteCount: thumbnailUsage, countStyle: .file))
                                } else {
                                    Text(verbatim: " ")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Clear\u{2026}") { isConfirmingThumbnailClear = true }
                            .disabled(thumbnailUsage == 0)
                    }
                    .padding(12)
                }
            }
            .confirmationDialog("Clear thumbnails on this Mac?", isPresented: $isConfirmingThumbnailClear) {
                Button("Clear Thumbnails", role: .destructive) { clearThumbnails() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Thumbnails are made again when they\u{2019}re shown, which can mean downloading files up to 25 MB. Thumbnails saved in buckets aren\u{2019}t affected. To stop making them, turn Thumbnails off for a destination.")
            }
        }
        .task { thumbnailUsage = await ThumbnailStore.diskUsage() }
    }

    private func clearThumbnails() {
        ThumbnailStore.shared.removeAll()
        RemoteThumbnailLoader.shared.removeAll()
        BackendPreview.removeAll()
        Task { thumbnailUsage = await ThumbnailStore.diskUsage() }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { newValue in
                launchAtLogin = newValue
                LoginItemService.setEnabled(newValue)
            }
        )
    }
}

/// A shortcut with its title, explanation and recorder.
private struct ShortcutRow: View {
    let name: KeyboardShortcuts.Name
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            KeyboardShortcuts.Recorder(for: name)
        }
        .padding(12)
    }
}

/// A macOS permission Aktar needs for a feature: allowed, or a button
/// that asks for it (or opens its page in System Settings).
private struct PermissionRow: View {
    /// Already localized: it can depend on the macOS version.
    let title: String
    let subtitle: LocalizedStringKey
    let isAllowed: Bool
    let allow: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if isAllowed {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button("Allow\u{2026}", action: allow)
            }
        }
        .padding(12)
    }
}

private struct DestinationsSettingsView: View {
    /// What the destination form is open for. The sheet is driven by this
    /// value itself (`sheet(item:)`), so the form always gets the
    /// destination that was clicked; with a separate flag it could open
    /// with a stale, empty one.
    private enum FormTarget: Identifiable {
        /// The provider grid first.
        case add
        /// The form for the provider picked there.
        case provider(ProviderPreset)
        /// "Set Up Cloudflare R2", which makes the bucket and keys itself.
        case cloudflare
        case edit(DestinationConfig)
        /// "Import from Another Device", with a link from aktar://import.
        case importing(String?)
        /// "Import from ShareX", with what the picked file holds.
        case sharex(ShareXConfigImport.Result, UUID)
        /// "Import Uploader File" with several things in the file.
        case uploaders(ShareXConfigImport.Result, UUID)
        /// One custom uploader: its consent screen, then the form.
        case uploaderConsent(CustomUploaderImport.Uploader)
        case prefilled(DestinationConfig, String)
        /// "Import from Another Service" (docs/aktar-edge.md, N4).
        case serviceImport

        var id: String {
            switch self {
            case .add: return "add"
            case .provider(let preset): return "provider" + preset.rawValue
            case .cloudflare: return "cloudflare"
            case .edit(let destination): return destination.id.uuidString
            case .importing(let link): return "import" + (link ?? "")
            case .sharex(_, let id): return "sharex" + id.uuidString
            case .uploaders(_, let id): return "uploaders" + id.uuidString
            case .uploaderConsent(let uploader): return "consent" + uploader.id.uuidString
            case .prefilled(let config, _): return "prefilled" + config.id.uuidString
            case .serviceImport: return "serviceImport"
            }
        }

        var destination: DestinationConfig? {
            if case .edit(let destination) = self { return destination }
            return nil
        }

        var preset: ProviderPreset? {
            if case .provider(let preset) = self { return preset }
            return nil
        }

        var prefill: (DestinationConfig, String)? {
            if case .prefilled(let config, let token) = self { return (config, token) }
            return nil
        }
    }

    @Environment(AppState.self) private var appState
    @State private var formTarget: FormTarget?
    @State private var shareXError: String?
    @State private var uploaderFileError: String?

    /// The sync destination warns first: deleting it turns history sync
    /// off on this Mac (docs/history-sync.md, "Turning sync off").
    private func remove(_ destination: DestinationConfig) {
        let sync = appState.sync
        guard sync.isEnabled, sync.destinationID == destination.id else {
            appState.removeDestination(destination)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "\(destination.name) holds History Sync. Deleting it turns sync off on this device.")
        alert.addButton(withTitle: String(localized: "Remove"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            await sync.turnOff()
            appState.removeDestination(destination)
        }
    }

    var body: some View {
        SettingsPage(title: "Destinations", subtitle: "Manage where your files are uploaded.") {
            if appState.destinationStore.destinations.isEmpty {
                emptyState
            } else {
                SettingsSection(title: "Upload destinations") {
                    SettingsCard {
                        ForEach(Array(appState.destinationStore.destinations.enumerated()), id: \.element.id) { index, destination in
                            if index > 0 { SettingsCardDivider() }
                            DestinationRow(
                                destination: destination,
                                onEdit: { formTarget = .edit(destination) },
                                onSetDefault: { appState.destinationStore.setDefault(destination) },
                                onDuplicate: {
                                    guard let copy = appState.destinationStore.duplicate(destination) else { return }
                                    formTarget = .edit(copy)
                                },
                                onShare: {
                                    ShareDestinationWindowController.shared.show(destination, customTemplate: appState.uploadManager.customTemplate, syncKey: appState.sync.transferKey(for: destination))
                                },
                                onRemove: { remove(destination) }
                            )
                        }
                    }
                }

                HStack {
                    Button {
                        formTarget = .add
                    } label: {
                        Label("Add Destination", systemImage: "plus")
                    }
                    Button("Set Up Cloudflare R2\u{2026}") { formTarget = .cloudflare }
                    Button("Import from Another Device\u{2026}") { formTarget = .importing(nil) }
                }
                .buttonStyle(.bordered)
                Menu("Import from ShareX, PicGo or uPic\u{2026}") {
                    Button("Import from ShareX\u{2026}") { importFromShareX() }
                    Button("Import Uploader File\u{2026}") { importUploaderFile() }
                    Divider()
                    Button("Import from Another Service\u{2026}") { formTarget = .serviceImport }
                }
                .fixedSize()

                if appState.destinationStore.destinations.count > 1 {
                    UseForSummarySection()
                }
            }
        }
        .alert("Couldn\u{2019}t Read the ShareX Settings", isPresented: Binding(
            get: { shareXError != nil },
            set: { if !$0 { shareXError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(shareXError ?? "")
        }
        .alert("Couldn\u{2019}t Import the Uploader", isPresented: Binding(
            get: { uploaderFileError != nil },
            set: { if !$0 { uploaderFileError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(uploaderFileError ?? "")
        }
        .sheet(item: $formTarget) { target in
            if case .importing(let link) = target {
                ImportDestinationView(initialLink: link) { formTarget = nil }
            } else if case .sharex(let result, _) = target {
                ShareXImportView(result: result) { formTarget = nil }
            } else if case .uploaders(let result, _) = target {
                ShareXImportView(result: result, title: "Import Uploaders") { formTarget = nil }
            } else if case .uploaderConsent(let uploader) = target {
                CustomUploaderConsentView(uploader: uploader) {
                    formTarget = .prefilled(uploader.config(), uploader.token)
                } cancel: {
                    formTarget = nil
                }
            } else if case .serviceImport = target {
                ServiceImportView { formTarget = nil }
            } else if case .cloudflare = target {
                CloudflareSetupView { formTarget = nil }
            } else if case .add = target {
                ProviderPickerView(allowsImport: true) { pick in
                    switch pick {
                    case .quickR2: formTarget = .cloudflare
                    case .preset(let preset): formTarget = .provider(preset)
                    case .importFile:
                        formTarget = nil
                        DispatchQueue.main.async { importUploaderFile() }
                    }
                } onCancel: {
                    formTarget = nil
                }
            } else {
                DestinationFormView(existing: target.destination, prefill: target.prefill?.0, prefillToken: target.prefill?.1 ?? "", initialPreset: target.preset) { config, credentials in
                    if target.destination != nil {
                        appState.destinationStore.update(config)
                    } else {
                        appState.destinationStore.add(config)
                    }
                    try? KeychainService.save(credentials, for: config.id)
                    formTarget = nil
                }
            }
        }
        // aktar://import opens the import with its link filled in.
        .onAppear(perform: handlePendingImport)
        .onChange(of: appState.pendingImportLink) { handlePendingImport() }
    }

    private func importFromShareX() {
        switch ShareXImportView.chooseFile() {
        case .success(let result): formTarget = .sharex(result, UUID())
        case .failure(let error): shareXError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        case nil: break
        }
    }

    private func importUploaderFile() {
        switch ShareXImportView.chooseUploaderFile() {
        case .success(let result):
            if result.uploaders.count == 1, result.destinations.isEmpty, result.shorteners.isEmpty, result.skipped.isEmpty {
                formTarget = .uploaderConsent(result.uploaders[0])
            } else if result.uploaders.isEmpty, result.destinations.isEmpty, result.shorteners.isEmpty {
                uploaderFileError = result.skipped.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
            } else {
                formTarget = .uploaders(result, UUID())
            }
        case .failure(let error): uploaderFileError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        case nil: break
        }
    }

    private func handlePendingImport() {
        guard let link = appState.pendingImportLink else { return }
        appState.pendingImportLink = nil
        formTarget = .importing(link)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "externaldrive.badge.plus")
                .font(.title)
                .foregroundStyle(.secondary)
            Text("No destinations yet").font(.headline)
            Text("Connect an S3-compatible storage provider\nto start uploading files.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                formTarget = .cloudflare
            } label: {
                Text("Set Up Cloudflare R2\u{2026}")
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
            Text("Free up to 10 GB, set up in a minute")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Add Destination") { formTarget = .add }
                .buttonStyle(.bordered)
            Button("Import from Another Device\u{2026}") { formTarget = .importing(nil) }
                .buttonStyle(.bordered)
            Button("Import from ShareX\u{2026}") { importFromShareX() }
                .buttonStyle(.bordered)
            Button("Import Uploader File\u{2026}") { importUploaderFile() }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}

private struct DestinationRow: View {
    let destination: DestinationConfig
    let onEdit: () -> Void
    let onSetDefault: () -> Void
    let onDuplicate: () -> Void
    let onShare: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ProviderTile(preset: destination.preset)

            VStack(alignment: .leading, spacing: 2) {
                Text(destination.name).font(.system(size: 13, weight: .semibold))
                Text(verbatim: "\(destination.providerDisplayName) · \(destination.storageLocation)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            if destination.isDefault {
                Text("Default")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AktarColor.signalTextOnSoft)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(AktarColor.signalSoft))
            }

            Menu {
                Button("Edit", action: onEdit)
                if !destination.isDefault {
                    Button("Set as Default", action: onSetDefault)
                }
                Button("Duplicate", action: onDuplicate)
                if destination.preset.travels {
                    Button("Share to Another Device\u{2026}", action: onShare)
                } else {
                    Button("Share to Another Device\u{2026}", action: onShare)
                        .disabled(true)
                    Text("A folder destination stays on this computer.")
                }
                Divider()
                Button("Remove", role: .destructive, action: onRemove)
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 20)
        }
        .padding(12)
    }
}

/// A destination's provider as a small tile: "R2", "DAV", "B2", or the
/// provider's symbol when it has no short name.
struct ProviderTile: View {
    let preset: ProviderPreset
    var size: CGFloat = 32

    private var short: String? {
        switch preset {
        case .cloudflareR2: "R2"
        case .amazonS3, .customS3: "S3"
        case .backblazeB2: "B2"
        case .digitalOceanSpaces: "DO"
        case .minIO: "MinIO"
        case .webdav: "DAV"
        case .sftp: "SFTP"
        case .ftp: "FTP"
        case .ftps: "FTPS"
        case .scp: "SCP"
        case .nextcloud: "NC"
        case .pcloud: "pC"
        case .customHTTP, .github, .immich, .localFolder: nil
        }
    }

    var body: some View {
        Group {
            if let short {
                Text(verbatim: short)
                    .font(.system(size: short.count > 3 ? 9 : 12, weight: .bold))
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                    .padding(.horizontal, 2)
            } else {
                Image(systemName: preset.symbolName)
                    .font(.system(size: 13))
            }
        }
        .foregroundStyle(preset == .cloudflareR2 ? Color(red: 0.75, green: 0.36, blue: 0.05) : .secondary)
        .frame(width: size, height: size)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(preset == .cloudflareR2 ? Color(red: 0.96, green: 0.50, blue: 0.13).opacity(0.18) : Color.primary.opacity(0.07))
        )
    }
}

/// "Use for" across destinations: which destination each kind of file
/// goes to when an upload doesn't name one. A pick moves the kind to that
/// destination's Use for; "Everything else" is the default destination.
private struct UseForSummarySection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let store = appState.destinationStore
        SettingsSection(title: "Use For") {
            SettingsCard {
                ForEach(FileRouting.Kind.allCases) { kind in
                    HStack {
                        Text(kind.label)
                        Spacer()
                        Picker(kind.label, selection: binding(for: kind)) {
                            Text(defaultLabel).tag(UUID?.none)
                            Divider()
                            ForEach(store.destinations) { destination in
                                Text(destination.name).tag(Optional(destination.id))
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    SettingsCardDivider()
                }
                HStack {
                    Text("Everything else")
                    Spacer()
                    Picker("Everything else", selection: Binding(
                        get: { store.defaultDestination?.id },
                        set: { id in
                            if let destination = store.destinations.first(where: { $0.id == id }) {
                                store.setDefault(destination)
                            }
                        }
                    )) {
                        ForEach(store.destinations) { destination in
                            Text(destination.name).tag(Optional(destination.id))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            Text("A rule picks the destination by file type. Extensions and each destination\u{2019}s own shortcut are in its Advanced settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }

    private var defaultLabel: String {
        let name = appState.destinationStore.defaultDestination?.name ?? ""
        return String(localized: "Default (\(name))")
    }

    /// The destination whose Use for lists `kind`; nil follows the default.
    private func binding(for kind: FileRouting.Kind) -> Binding<UUID?> {
        let store = appState.destinationStore
        return Binding(
            get: { store.destinations.first { $0.useFor?.kinds.contains(kind) == true }?.id },
            set: { picked in
                for var destination in store.destinations {
                    var routing = destination.useFor ?? FileRouting()
                    let has = routing.kinds.contains(kind)
                    let wants = destination.id == picked
                    guard has != wants else { continue }
                    routing.kinds = wants
                        ? FileRouting.orderedKinds(routing.kinds + [kind])
                        : routing.kinds.filter { $0 != kind }
                    destination.useFor = routing.isEmpty ? nil : routing
                    store.update(destination)
                }
            }
        )
    }
}

private struct OutputSettingsView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        @Bindable var manager = appState.uploadManager

        SettingsPage(title: "Output", subtitle: "Choose what is copied after an upload.") {
            SettingsSection(title: "Copied link format") {
                SettingsCard {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Format")
                            Text("What lands on the clipboard after each upload")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Format", selection: $manager.outputMode) {
                            Text(verbatim: "URL").tag(OutputMode.url)
                            Text(verbatim: "Markdown").tag(OutputMode.markdown)
                            Text(verbatim: "HTML").tag(OutputMode.html)
                            Text("Custom").tag(OutputMode.custom)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    .padding(12)
                }
            }

            if manager.outputMode == .custom {
                SettingsSection(title: "Custom template") {
                    TextField("Template", text: $manager.customTemplate)
                        .textFieldStyle(.roundedBorder)
                        .font(AktarFont.mono)
                        .labelsHidden()
                    HStack(spacing: 6) {
                        Text("Insert").font(.caption).foregroundStyle(.secondary)
                        ForEach(["{url}", "{shortUrl}", "{file}", "{name}", "{ext}"], id: \.self) { variable in
                            Button {
                                manager.customTemplate += variable
                            } label: {
                                Text(verbatim: variable).font(.system(size: 11, design: .monospaced))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    Text("Also {longUrl} and {filename}. With a share page, {url} is the page and {file} the file itself.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            SettingsSection(title: "Preview") {
                Text(verbatim: preview(manager))
                    .font(AktarFont.mono)
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: AktarRadius.card).fill(Color.primary.opacity(0.06)))
            }
        }
    }

    /// The format applied to an example upload.
    private func preview(_ manager: UploadManager) -> String {
        let link = URL(string: "https://cdn.example.com/2026/12/k3f9a2.png")!
        return OutputFormatter.format(
            publicURL: link,
            mode: manager.outputMode,
            filename: "launch-hero.png",
            customTemplate: manager.customTemplate,
            fileURL: nil
        )
    }
}

/// Finder badges and menu (docs/checks-and-extras.md, part 5): the
/// extension is off until the user turns it on in System Settings. It
/// counts as on when the system says so or when the running extension
/// answers a ping (`FinderRequest.ping`): on macOS 27
/// `isExtensionEnabled` said no while the extension was on and running.
private struct FinderExtensionSection: View {
    @State private var systemSaysOn = FIFinderSyncController.isExtensionEnabled
    @State private var answered = false
    @State private var pongObserver: NSObjectProtocol?

    private var enabled: Bool { systemSaysOn || answered }

    var body: some View {
        SettingsSection(title: "Finder") {
            SettingsCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Badges and menu in Finder")
                        Text(enabled
                             ? "On: uploaded files show a badge, and right-clicking them copies their link."
                             : "Off: click Turn On\u{2026} and switch on Aktar in System Settings to see which files were uploaded and copy their links from Finder.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button(enabled ? "Manage\u{2026}" : "Turn On\u{2026}") {
                        FIFinderSyncController.showExtensionManagementInterface()
                    }
                }
                .padding(12)
            }
        }
        .onAppear {
            pongObserver = DistributedNotificationCenter.default().addObserver(forName: FinderRequest.pong, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { answered = true }
            }
            check()
        }
        .onDisappear {
            if let pongObserver { DistributedNotificationCenter.default().removeObserver(pongObserver) }
            pongObserver = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            check()
        }
    }

    /// Asks again, back from System Settings: the extension stops when it's
    /// turned off, so only a fresh answer counts.
    private func check() {
        systemSaysOn = FIFinderSyncController.isExtensionEnabled
        answered = false
        DistributedNotificationCenter.default().postNotificationName(FinderRequest.ping, object: nil, userInfo: nil, deliverImmediately: true)
    }
}
