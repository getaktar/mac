import AppKit
import FinderSync
import KeyboardShortcuts
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var selectedTab: SettingsTab? = .general
    @State private var path: [SettingsSubpage] = []
    @State private var query = ""

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 215, ideal: 230, max: 280)
        } detail: {
            NavigationStack(path: $path) {
                detail
                    .environment(\.settingsTab, selectedTab ?? .general)
                    .navigationDestination(for: SettingsSubpage.self) { page in
                        SettingsSubpageContent(page: page)
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(width: .infinity, height: .infinity)
        // aktar://watch and "Watch Folder with Aktar" open a given tab.
        .onAppear(perform: showRequestedTab)
        .onChange(of: appState.requestedSettingsTab) { showRequestedTab() }
        .onChange(of: selectedTab) { path = [] }
    }

    private func showRequestedTab() {
        guard let raw = appState.requestedSettingsTab else { return }
        appState.requestedSettingsTab = nil
        if let tab = SettingsTab(requested: raw) { selectedTab = tab }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selectedTab) {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Section {
                    DestinationsSidebarCard()
                        .tag(SettingsTab.destinations)
                }
                ForEach(SettingsTabGroup.allCases) { group in
                    Section(group.title) {
                        ForEach(group.tabs) { tab in
                            row(tab)
                        }
                    }
                }
            } else {
                let matches = SettingsTab.allCases.filter { $0.matches(query) }
                if matches.isEmpty {
                    Text("No Results").foregroundStyle(.secondary)
                } else {
                    ForEach(matches) { tab in
                        row(tab)
                    }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: Text("Search"))
        .onChange(of: query) {
            // The first match opens as you type, as in System Settings.
            let matches = SettingsTab.allCases.filter { $0.matches(query) }
            if let selectedTab, matches.contains(selectedTab) { return }
            if let first = matches.first { selectedTab = first }
        }
        .navigationTitle("Settings")
        .ignoresSafeArea(.container, edges: .leading)
        .safeAreaInset(edge: .bottom) {
            sidebarFooter
        }
    }

    private func row(_ tab: SettingsTab) -> some View {
        Label {
            Text(tab.title)
        } icon: {
            SettingsTabIcon(tab: tab)
        }
        .tag(tab)
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch selectedTab ?? .general {
        case .destinations: DestinationsSettingsView()
        case .screenshots: ScreenshotsSettingsView()
        case .recording: RecordingSettingsView()
        case .shortcuts: ShortcutsSettingsView()
        case .uploads: UploadsSettingsView()
        case .watchedFolders: WatchedFoldersSettingsView()
        case .library: LibrarySettingsView()
        case .sync: SyncSettingsView()
        case .privacy: PrivacySettingsView()
        case .general: GeneralSettingsView()
        case .integrations: IntegrationsSettingsView()
        case .about: AboutSettingsView()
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

/// Destinations on top of the sidebar, larger than the other rows (like
/// the account card in System Settings): where uploads go comes first.
private struct DestinationsSidebarCard: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 10) {
            SettingsIconTile(symbolName: SettingsTab.destinations.symbolName, tint: SettingsTab.destinations.tint, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Destinations").font(.system(size: 13, weight: .semibold))
                Group {
                    if let name = appState.destinationStore.defaultDestination?.name {
                        Text("Default: \(name)")
                    } else {
                        Text("No destinations yet")
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 5)
    }
}

private struct GeneralSettingsView: View {
    @Environment(AppState.self) private var appState
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage(DockIcon.defaultsKey) private var showDockIcon = true
    @State private var language = AppLanguage.override

    /// The three update settings as one choice.
    private enum UpdateMode: Hashable {
        case install, check, off
    }

    var body: some View {
        SettingsPage(title: "General", subtitle: "Control how the app behaves.") {
            SettingsSection(title: "App") {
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
                }
            }

            SettingsSection(title: "Updates") {
                let updater = appState.updater
                SettingsCard {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Updates")
                            Text(verbatim: versionText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("Updates", selection: updateModeBinding) {
                            Text("Install Automatically").tag(UpdateMode.install)
                            Text("Only Check").tag(UpdateMode.check)
                            Text("Off").tag(UpdateMode.off)
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button("Check Now") { updater.checkForUpdates() }
                            .disabled(!updater.canCheckForUpdates)
                    }
                    .padding(12)
                }
            }
        }
    }

    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return String(localized: "Version \(version)")
    }

    private var updateModeBinding: Binding<UpdateMode> {
        let updater = appState.updater
        return Binding(
            get: {
                guard updater.automaticallyChecksForUpdates else { return .off }
                return updater.automaticallyDownloadsUpdates ? .install : .check
            },
            set: { mode in
                updater.automaticallyChecksForUpdates = mode != .off
                updater.automaticallyDownloadsUpdates = mode == .install
            }
        )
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
struct ShortcutRow: View {
    let name: KeyboardShortcuts.Name
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            KeyboardShortcuts.Recorder(for: name)
        }
        .padding(12)
    }
}

/// A macOS permission Aktar needs for a feature: allowed, or a button
/// that asks for it (or opens its page in System Settings).
struct PermissionRow: View {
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

/// Finder badges and menu (docs/checks-and-extras.md, part 5): the
/// extension is off until the user turns it on in System Settings. It
/// counts as on when the system says so or when the running extension
/// answers a ping (`FinderRequest.ping`): on macOS 27
/// `isExtensionEnabled` said no while the extension was on and running.
struct FinderExtensionSection: View {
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
