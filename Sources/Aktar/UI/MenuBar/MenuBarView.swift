import SwiftUI
import AppKit
import SwiftData
import UniformTypeIdentifiers

struct MenuBarView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    /// The latest four outside the trash (RecentUploads).
    @Query(RecentUploads.descriptor) private var records: [UploadRecord]
    @State private var isTargeted = false
    @State private var isSettingUpExpiry = false

    var body: some View {
        Group {
            if appState.destinationStore.destinations.isEmpty {
                emptyStateView
            } else {
                uploadStateView
            }
        }
        .padding(12)
        .frame(width: 320)
        .background(PanelColor.background)
        .clipShape(RoundedRectangle(cornerRadius: AktarRadius.surface))
        .onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: handleDrop)
        .background(hiddenShortcuts)
    }

    /// Global-feeling shortcuts (⌘V paste-and-upload, ⌘, for Settings, ⌘Q to
    /// quit) that work whenever the popover has focus, since an accessory
    /// app like Aktar has no visible application menu to host them in.
    private var hiddenShortcuts: some View {
        Group {
            Button("") { uploadClipboard() }
                .keyboardShortcut("v", modifiers: [.command])
            Button("") { openAppWindow("settings") }
                .keyboardShortcut(",", modifiers: [.command])
            Button("") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q", modifiers: [.command])
        }
        .hidden()
        .frame(width: 0, height: 0)
    }

    // MARK: - Empty state

    /// No destination yet: connect one, import one, or follow the guide.
    private var emptyStateView: some View {
        VStack(alignment: .leading, spacing: 8) {
            appRow(showsMore: false)
            VStack(spacing: 0) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.system(size: 20))
                    .foregroundStyle(AktarColor.signalTextOnSoft)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(AktarColor.signalSoft))
                Text("Connect your storage")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.top, 12)
                Text("Connect your own S3-compatible storage to start uploading.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                Button {
                    openAppWindow("onboarding")
                } label: {
                    Text("Connect Storage").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 16)
                Button {
                    openOnboarding(.importing)
                } label: {
                    Label("Import from Another Device", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .padding(.top, 8)
                Button("No bucket yet? Create one step by step") { openOnboarding(.guide) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(AktarColor.signalText)
                    .padding(.top, 12)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .panelCard()
            Label("No account. Keys stay in your Keychain.", systemImage: "lock")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }

    private func openOnboarding(_ start: OnboardingStart) {
        appState.requestedOnboardingStart = start
        openAppWindow("onboarding")
    }

    // MARK: - Normal state

    private var uploadStateView: some View {
        VStack(alignment: .leading, spacing: 0) {
            appRow(showsMore: true)
            destinationCard.padding(.top, 8)
            dropzone.padding(.top, 12)
            statusStrips
            recentSection.padding(.top, 14)
        }
    }

    /// The logo and name, ••• (More) and ⚙ (Settings).
    private func appRow(showsMore: Bool) -> some View {
        HStack(spacing: 2) {
            HStack(spacing: 7) {
                Image("AktarMark")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 12)
                Text(verbatim: "Aktar").font(.system(size: 13, weight: .semibold))
            }
            .padding(.leading, 2)
            Spacer()
            if showsMore {
                moreMenu
            }
            Button {
                openAppWindow("settings")
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(PanelIconButtonStyle())
            .help("Settings…")
        }
        .frame(height: 24)
    }

    private var moreMenu: some View {
        Menu {
            if appState.destinationStore.destinations.contains(where: { $0.capabilities.fileRequests }) {
                Button("Request Files\u{2026}") { RequestFilesWindowController.shared.show(appState: appState) }
            }
            Button("Requests") { openAppWindow("library") }
            if !appState.destinationStore.destinations.isEmpty {
                Button("New Note\u{2026}") { NoteWindowController.shared.show(appState: appState) }
            }
            if !appState.uploadManager.shareOnceDestinations().isEmpty {
                Button("Share Text Once\u{2026}") { ShareOnceWindowController.shared.show(appState: appState) }
            }
            // Aktar Edge's download limits (docs/aktar-edge.md, E2).
            if appState.uploadManager.edgeLimitDestination != nil {
                Button("Upload with a Download Limit\u{2026}") { EdgeLinkActions.uploadWithLimit(appState: appState) }
            }
            Divider()
            Button("Copy Text from Screen\u{2026}") {
                NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
                Task { await ScreenTextReader.copyTextFromScreen() }
            }
            Button("Read QR Code\u{2026}") {
                NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
                Task { await QRCodeReader.readFromScreen() }
            }
            Divider()
            Button(RecordingSession.isRecording ? "Stop Recording" : "Record Screen\u{2026}") {
                appState.recordScreen()
            }
            if CaptureTool.current == .aktar {
                Button("Scrolling Capture\u{2026}") {
                    AktarCapture.start(paste: nil, appState: appState, intent: .scrolling)
                }
            }
            if StepSession.shared.isActive {
                Button("Finish Steps\u{2026}") {
                    NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
                    StepSession.shared.finish()
                }
            } else {
                Button("Start Steps") {
                    NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
                    StepSession.shared.start()
                }
            }
            Divider()
            RecentCapturesMenu()
        } label: {
            PanelIconLabel { Image(systemName: "ellipsis.circle") }
        }
        .panelMenuLook()
        .fixedSize()
        .help("More")
    }

    // MARK: - Destination card

    /// The destination (a menu of all of them) over its Delete after and
    /// Link choices, or a note where the destination can't do them. The
    /// card keeps its height either way, so the panel doesn't jump.
    private var destinationCard: some View {
        let destination = appState.destinationStore.defaultDestination
        let canExpire = destination?.capabilities.expiryRules ?? true
        let canTemporary = destination?.capabilities.temporaryLinks ?? true
        return VStack(spacing: 0) {
            destinationPicker(destination)
            Rectangle().fill(PanelColor.line).frame(height: 1)
            HStack(spacing: 0) {
                if canExpire || canTemporary {
                    if canExpire { expiryPicker }
                    if canExpire && canTemporary {
                        Rectangle().fill(PanelColor.line).frame(width: 1, height: 16)
                    }
                    if canTemporary { linkPicker }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").font(.system(size: 12))
                        Text("Links on this destination are permanent")
                            .lineLimit(1)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(height: 32)
        }
        .panelCard()
    }

    private func destinationPicker(_ current: DestinationConfig?) -> some View {
        Menu {
            ForEach(appState.destinationStore.destinations) { destination in
                Button {
                    appState.destinationStore.setDefault(destination)
                } label: {
                    if destination.id == current?.id {
                        Label(destinationLabel(destination), systemImage: "checkmark")
                    } else {
                        Text(destinationLabel(destination))
                    }
                }
            }
            Divider()
            Button("Add Destination\u{2026}") { appState.openSettings(tab: SettingsTab.destinations.rawValue) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: current.map { ProviderSymbol.name(for: $0.preset) } ?? "cloud")
                    .font(.system(size: 15))
                    .foregroundStyle(AktarColor.signalTextOnSoft)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(AktarColor.signalSoft))
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: current?.name ?? String(localized: "No destination"))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if let current {
                        Text(verbatim: destinationSubtitle(current))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 50)
            .contentShape(Rectangle())
        }
        .panelMenuLook()
        .help("Destination")
    }

    /// One half of the card's lower row: an icon, the choice, a chevron.
    /// The long label where it fits, else the short one (never two lines);
    /// the long one stays in the tooltip.
    private func pickerLabel(_ text: String, short: String, systemImage: String, tint: Color = .primary) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 12))
                .foregroundStyle(tint == .primary ? Color.secondary : tint)
            ViewThatFits(in: .horizontal) {
                Text(verbatim: text).fixedSize()
                Text(verbatim: short).fixedSize()
                Text(verbatim: short).truncationMode(.tail)
            }
            .font(.system(size: 12))
            .foregroundStyle(tint)
            .lineLimit(1)
            .help(text)
            Spacer(minLength: 2)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 32)
        .contentShape(Rectangle())
    }

    // MARK: - Link

    /// Public URL or a temporary link, for the selected destination.
    private var linkPicker: some View {
        let manager = appState.uploadManager
        let destination = appState.destinationStore.defaultDestination
        // With Aktar Edge, also 30 days and 1 year (docs/aktar-edge.md, E3).
        let current = destination.map(LinkChoice.current) ?? .presigned(nil)
        let selection = Binding(
            get: { current },
            set: { choice in destination.map { manager.setLinkChoice(choice, for: $0) } }
        )
        return Menu {
            Picker("Link", selection: selection) {
                ForEach(LinkChoice.choices(hasEdge: destination?.edge != nil)) { choice in
                    Text(choice.label).tag(choice)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            pickerLabel(PanelLabels.link(current), short: PanelLabels.shortLink(current), systemImage: "link")
        }
        .panelMenuLook()
        .disabled(destination == nil)
        .help("Copy the public URL after an upload, or a temporary link that stops working after this long. Temporary links also work for private buckets.")
    }

    // MARK: - Expiry

    /// Durations are only offered once the destination's bucket has the
    /// lifecycle rules; until then the menu offers to set them up.
    private var expiryPicker: some View {
        let manager = appState.uploadManager
        let destination = appState.destinationStore.defaultDestination
        let isReady = destination.map { ExpiryRuleStore.shared.isActive($0.id) } ?? false
        let selection = Binding(
            get: { destination.map(manager.expiryDays(for:)) ?? 0 },
            set: { days in destination.map { manager.setExpiryDays(days, for: $0) } }
        )
        let days = manager.effectiveExpiryDays(for: destination)
        return Menu {
            Picker("Delete after", selection: selection) {
                ForEach(UploadExpiry.choices(offered: isReady ? destination.map { ExpiryRuleStore.shared.durations($0.id) } ?? [] : UploadExpiry.options), id: \.self) { days in
                    Text(UploadExpiry.label(days: days)).tag(days)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(!isReady)
            if !isReady, let destination {
                Divider()
                Button(isSettingUpExpiry ? String(localized: "Setting Up\u{2026}") : String(localized: "Set Up Auto-Delete\u{2026}")) {
                    Task { await setUpExpiry(for: destination) }
                }
                .disabled(isSettingUpExpiry)
            }
        } label: {
            // In the warning colour while it's on, so a sticky "Delete
            // after" choice can't quietly apply to a file meant to stay.
            pickerLabel(PanelLabels.expiry(days: days), short: PanelLabels.shortExpiry(days: days), systemImage: "timer", tint: days > 0 ? AktarColor.warning : .primary)
        }
        .panelMenuLook()
        .help("Delete after")
    }

    private func setUpExpiry(for destination: DestinationConfig) async {
        isSettingUpExpiry = true
        defer { isSettingUpExpiry = false }
        // Files already in those folders would start expiring with the
        // rules, so that's confirmed first. A failed check is left to
        // setting up, which reports the same problem.
        if let inUse = try? await appState.uploadManager.expiryPrefixesInUse(for: destination),
           !inUse.isEmpty, !confirmSetUp(deleting: inUse) {
            return
        }
        do {
            try await appState.uploadManager.setUpExpiryRules(for: destination)
        } catch {
            showExpirySetupFailure(error)
        }
    }

    private func confirmSetUp(deleting prefixes: [String]) -> Bool {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Files already in these folders will be deleted")
        alert.informativeText = String(localized: "\(prefixes.joined(separator: ", ")) already hold files. Once the rules are set up, the bucket deletes them too when they're older than the folder's number of days.")
        let setUp = alert.addButton(withTitle: String(localized: "Set Up Anyway"))
        setUp.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// A real alert rather than text squeezed into the panel: the reason is
    /// long, and it's something to act on in the provider's dashboard.
    private func showExpirySetupFailure(_ error: Error) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.informativeText = DestinationFormView.refusedExplanation
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    private func destinationLabel(_ destination: DestinationConfig) -> String {
        "\(destination.name) · \(destination.providerDisplayName)"
    }

    /// "Cloudflare R2 · personal": the provider and, where there is one,
    /// the bucket.
    private func destinationSubtitle(_ destination: DestinationConfig) -> String {
        let bucket = destination.bucket.trimmingCharacters(in: .whitespaces)
        return bucket.isEmpty ? destination.providerDisplayName : "\(destination.providerDisplayName) · \(bucket)"
    }

    // MARK: - Dropzone

    /// Where "Use for" sends files instead of the selected destination, one
    /// short line per destination ("Images, Videos → Demo"); the full
    /// sentences are their tooltip.
    @ViewBuilder
    private var routingSummary: some View {
        let store = appState.destinationStore
        let defaultID = store.defaultDestination?.id
        let lines = DestinationRouting.summary(destinations: store.destinations, defaultID: defaultID)
        if !lines.isEmpty {
            VStack(spacing: 2) {
                ForEach(lines, id: \.self) { line in
                    Text(verbatim: line)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.top, 8)
            .help(DestinationRouting.hints(destinations: store.destinations, defaultID: defaultID).joined(separator: "\n"))
        }
    }

    private var dropzone: some View {
        VStack(spacing: 0) {
            Image(systemName: isTargeted ? "arrow.down" : "arrow.up")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isTargeted ? AktarColor.onSignal : AktarColor.signalTextOnSoft)
                .frame(width: 36, height: 36)
                .background(Circle().fill(isTargeted ? AktarColor.signal : AktarColor.signalSoft))
            Text(isTargeted ? "Release to upload" : "Drop files here")
                .font(.system(size: 13, weight: .semibold))
                .padding(.top, 8)
            Group {
                if isTargeted, let destination = appState.destinationStore.defaultDestination {
                    Text("to \(destinationLabel(destination))")
                } else {
                    Text("The link is copied before the upload finishes")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.top, 2)

            if isTargeted {
                dropHints.padding(.top, 12)
            } else {
                HStack(spacing: 6) {
                    Button { uploadClipboard() } label: { Label("Paste", systemImage: "clipboard") }
                        .buttonStyle(PanelTileButtonStyle())
                    Button { chooseFile() } label: { Label("Browse", systemImage: "folder") }
                        .buttonStyle(PanelTileButtonStyle())
                    Button { appState.capture(paste: false) } label: { Label("Capture", systemImage: "viewfinder") }
                        .buttonStyle(PanelTileButtonStyle())
                        .help("Select an area to upload, or press Space to pick a window")
                    Button { appState.recordScreen() } label: {
                        Label(RecordingSession.isRecording ? "Stop" : "Record", systemImage: RecordingSession.isRecording ? "stop.circle" : "record.circle")
                    }
                    .buttonStyle(PanelTileButtonStyle(iconColor: AktarColor.danger))
                    .help("Record an area, a window or the whole screen")
                }
                .padding(.top, 12)
                routingSummary
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 16)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .help("Hold Option to rename files before they upload")
        .background(
            RoundedRectangle(cornerRadius: AktarRadius.surface)
                .fill(isTargeted ? AktarColor.signalSoft : PanelColor.dropzone)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AktarRadius.surface)
                .strokeBorder(isTargeted ? AktarColor.signal : PanelColor.line, lineWidth: isTargeted ? 2 : 1)
        )
        .animation(.easeOut(duration: 0.15), value: isTargeted)
    }

    /// While files are held over the panel: what Option and Shift do.
    private var dropHints: some View {
        HStack(spacing: 6) {
            dropHint(key: "\u{2325}", text: String(localized: "Rename first"))
            if let shift = CopiedLink.shiftChoice {
                dropHint(key: "\u{21E7}", text: shift.label)
            }
        }
    }

    private func dropHint(key: String, text: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: key)
                .font(.system(size: 12))
                .frame(minWidth: 22, minHeight: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(PanelColor.fill))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(PanelColor.line))
            Text(verbatim: text)
                .font(.system(size: 11))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 52)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(AktarColor.signalText, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        )
    }

    // MARK: - Status strips

    /// Recording, a step capture, a capture tool being waited for, and the
    /// watched folders: one strip each, under the dropzone.
    @ViewBuilder
    private var statusStrips: some View {
        if let session = RecordingSession.current, RecordingSession.isRecording {
            RecordingStrip(session: session) { appState.recordScreen() }
                .padding(.top, 10)
        }
        if StepSession.shared.isActive {
            PanelStrip(text: String(localized: "Steps: \(StepSession.shared.steps.count)")) {
                Image(systemName: "list.number").foregroundStyle(AktarColor.signalText)
            } actions: {
                HStack(spacing: 4) {
                    Button("Show") { StepSession.shared.showList() }
                        .buttonStyle(PanelPillButtonStyle())
                    Button("Finish\u{2026}") {
                        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
                        StepSession.shared.finish()
                    }
                    .buttonStyle(PanelPillButtonStyle())
                }
            }
            .padding(.top, 10)
        }
        if let tool = CaptureWaiting.shared.tool {
            PanelStrip(text: String(localized: "Waiting for \(tool.name)\u{2026}")) {
                ProgressView().controlSize(.small).scaleEffect(0.7)
            } actions: {
                Button("Stop Waiting") { CaptureWaiting.shared.stop() }
                    .buttonStyle(PanelPillButtonStyle())
            }
            .padding(.top, 10)
        }
        if !appState.watchService.folders.isEmpty {
            WatchPanelSection().padding(.top, 10)
        }
    }

    // MARK: - Recent uploads

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Recent").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("See all") { openAppWindow("library") }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(AktarColor.signalText)
            }
            .padding(.horizontal, 4)
            .frame(height: 18)

            let queue = queueSummary
            if queue.rows.isEmpty && queue.watchedWaiting == 0 && recentRecords.isEmpty && GIFTasks.shared.items.isEmpty {
                emptyRecentState
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    GIFTaskRows()
                    ForEach(queue.rows) { job in
                        JobRowView(job: job)
                    }
                    if queue.watchedWaiting > 0 {
                        Label(String(localized: "Watched: \(queue.watchedWaiting) waiting"), systemImage: "eye")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .frame(height: 28)
                    }
                    ForEach(recentRecords(after: queue.rows.count)) { record in
                        RecentRowView(record: record, openLibrary: { openAppWindow("library") })
                    }
                }
            }
        }
    }

    private var emptyRecentState: some View {
        VStack(spacing: 4) {
            Image(systemName: "tray")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("No uploads yet").font(.system(size: 12)).foregroundStyle(.secondary)
            Text("Your recent uploads will appear here.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    /// The queue as the panel shows it: every upload made by hand, and of
    /// a watched folder's (possibly thousands) only the few uploading right
    /// now, the rest counted on one line. Cancelled jobs stay for a moment
    /// so the row can say so.
    private var queueSummary: (rows: [UploadJob], watchedWaiting: Int) {
        var rows: [UploadJob] = []
        var watchedWaiting = 0
        for job in appState.uploadManager.jobs {
            let watched = job.input.watch != nil
            // The rows follow their own progress.
            switch job.phase {
            case .uploading:
                rows.append(job)
            case .waiting where watched:
                watchedWaiting += 1
            case .waiting, .failed, .offline, .cancelled:
                rows.append(job)
            case .succeeded:
                break
            }
        }
        return (rows, watchedWaiting)
    }

    private var recentRecords: [UploadRecord] {
        Array(records.prefix(4))
    }

    /// Four rows in all: uploads in progress first, then the latest ones.
    /// At least one finished upload stays, for its Copy button.
    private func recentRecords(after jobRows: Int) -> [UploadRecord] {
        Array(records.prefix(max(1, 4 - jobRows)))
    }

    /// Aktar runs as an accessory app (no Dock icon), so a window opened
    /// while the app isn't the active app can appear without focus, or not
    /// come to the front at all. Activating first ensures it's visible.
    private func openAppWindow(_ id: String) {
        Self.openAppWindow(id, openWindow: openWindow)
    }

    /// Also used by the panel's window request listener (`PanelRoot`).
    static func openAppWindow(_ id: String, openWindow: OpenWindowAction) {
        LaunchPresentation.windowRequested()
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
    }

    /// Holding Option while dropping, pasting or choosing files asks for
    /// each one's name first.
    private var wantsRename: Bool {
        NSEvent.modifierFlags.contains(.option)
    }

    /// Holding Shift copies another link for these uploads, the one
    /// Settings > General picks (the file's own by default).
    private var shiftCopiedLink: CopiedLink? {
        NSEvent.modifierFlags.contains(.shift) ? CopiedLink.shiftChoice : nil
    }

    private func upload(_ inputs: [UploadInput], rename: Bool, copied: CopiedLink? = nil) {
        var named = rename ? RenamePrompt.rename(inputs) : inputs
        guard !named.isEmpty else { return }
        if let copied { named = named.map { var input = $0; input.copiedLink = copied; return input } }
        appState.uploadManager.upload(named)
    }

    private func chooseFile() {
        var copied = shiftCopiedLink
        var rename = wantsRename
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            rename = rename || wantsRename
            copied = copied ?? shiftCopiedLink
            let inputs = panel.urls.map {
                UploadInput(fileURL: $0, originalFilename: $0.lastPathComponent, source: .filePicker)
            }
            upload(inputs, rename: rename, copied: copied)
        }
    }

    private func uploadClipboard() {
        appState.uploadFromClipboard(rename: wantsRename, copied: shiftCopiedLink)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let rename = wantsRename
        let copied = shiftCopiedLink
        var inputs: [UploadInput] = []
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    inputs.append(UploadInput(fileURL: url, originalFilename: url.lastPathComponent, source: .dragDrop))
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if !inputs.isEmpty {
                upload(inputs, rename: rename, copied: copied)
            }
        }
        return true
    }
}

/// The card's short labels (docs: at most about 12 characters at 12 pt;
/// the menus have the full ones).
enum PanelLabels {
    static func expiry(days: Int) -> String {
        days == 0 ? String(localized: "Keep forever") : String(localized: "Keep \(UploadExpiry.label(days: days))")
    }

    static func link(_ choice: LinkChoice) -> String {
        if case .presigned(nil) = choice { return String(localized: "Public link") }
        return String(localized: "Link: \(choice.label)")
    }

    /// The short labels for a narrow picker, when the long one doesn't fit
    /// in its language: "Forever", "7 days", "Public", "1 hour".
    static func shortExpiry(days: Int) -> String {
        days == 0 ? String(localized: "Forever") : UploadExpiry.label(days: days)
    }

    static func shortLink(_ choice: LinkChoice) -> String {
        choice.label
    }
}

/// A row's second line: an optional icon and the text, in one colour.
private struct RowStatus: View {
    let text: String
    var systemImage: String?
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 10, weight: .semibold))
            }
            Text(verbatim: text).lineLimit(1)
        }
        .font(.system(size: 11))
        .foregroundStyle(color)
        .help(text)
    }
}

private struct JobRowView: View {
    let job: UploadJob
    @Environment(AppState.self) private var appState
    /// With Reduce Motion on, the bar moves in 4% steps.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            PanelThumbnail(image: nil, filename: job.displayName, dimmed: job.state == .cancelled)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: job.displayName)
                    .font(.system(size: 13))
                    .foregroundStyle(job.state == .cancelled ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                status
                if case .uploading(let progress) = job.state {
                    ProgressView(value: reduceMotion ? (progress * 25).rounded(.down) / 25 : progress)
                        .progressViewStyle(PanelProgressStyle())
                        .padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actions
        }
        .padding(.leading, 4)
        .padding(.trailing, 2)
        .frame(minHeight: isUploading ? 60 : 50)
    }

    private var isUploading: Bool {
        if case .uploading = job.state { return true }
        return false
    }

    @ViewBuilder
    private var status: some View {
        let watched = job.input.watch?.folderName
        switch job.state {
        case .waiting:
            RowStatus(text: watched.map { String(localized: "Watched: \($0)") } ?? String(localized: "Waiting"))
        case .uploading(let progress):
            let percent = Int((progress * 100).rounded())
            if job.isDownloading {
                RowStatus(text: String(localized: "Downloading the link\u{2026}"))
            } else if job.resuming {
                RowStatus(text: String(localized: "Resuming upload\u{2026}"))
            } else if job.earlyLink != nil {
                RowStatus(text: String(localized: "Link copied \u{00B7} uploading \(percent)%"), systemImage: "checkmark", color: AktarColor.signalText)
            } else if let size = job.fileSize, size > 0 {
                let sent = ByteCountFormatter.string(fromByteCount: Int64(Double(size) * progress), countStyle: .file)
                let total = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                RowStatus(text: String(localized: "Uploading \u{00B7} \(sent) of \(total) \u{00B7} \(percent)%"))
            } else {
                RowStatus(text: String(localized: "Uploading \u{00B7} \(percent)%"))
            }
        case .offline:
            RowStatus(
                text: job.earlyLink != nil ? String(localized: "Waiting for connection \u{00B7} link copied") : String(localized: "Waiting for a connection"),
                systemImage: "wifi.slash",
                color: AktarColor.warning
            )
        case .failed(let reason):
            RowStatus(text: String(localized: "Failed \u{00B7} \(reason)"), systemImage: "exclamationmark.triangle", color: AktarColor.danger)
        case .cancelled:
            RowStatus(text: String(localized: "Cancelled"))
        case .succeeded:
            RowStatus(text: String(localized: "Link copied"), systemImage: "checkmark.circle", color: AktarColor.success)
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 2) {
            switch job.state {
            case .offline:
                Button("Retry") { appState.uploadManager.retry(job) }
                    .buttonStyle(PanelPillButtonStyle())
                cancelButton
            case .failed(let reason):
                Button("Retry") { appState.uploadManager.retry(job) }
                    .buttonStyle(PanelPillButtonStyle())
                Menu {
                    Button("Copy Error") { ClipboardService.copy(reason) }
                    Divider()
                    Button(job.earlyLink != nil ? "Cancel and take back the copied link" : "Cancel") {
                        appState.uploadManager.cancel(job)
                    }
                } label: {
                    PanelIconLabel { Image(systemName: "ellipsis") }
                }
                .panelMenuLook()
                .fixedSize()
            case .waiting, .uploading:
                cancelButton
            case .cancelled:
                Button {
                    appState.uploadManager.dismiss(job)
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(PanelIconButtonStyle())
                .help("Dismiss")
            case .succeeded:
                EmptyView()
            }
        }
    }

    private var cancelButton: some View {
        Button {
            appState.uploadManager.cancel(job)
        } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(PanelIconButtonStyle())
        .help(job.earlyLink != nil ? "Cancel and take back the copied link" : "Cancel")
    }
}

/// The 3 pt progress bar under an uploading row.
private struct PanelProgressStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(PanelColor.fill)
                Capsule()
                    .fill(AktarColor.signal)
                    .frame(width: proxy.size.width * min(max(configuration.fractionCompleted ?? 0, 0), 1))
            }
        }
        .frame(height: 3)
    }
}

private struct RecentRowView: View {
    let record: UploadRecord
    let openLibrary: () -> Void
    @Environment(AppState.self) private var appState

    var body: some View {
        let undoDeadline = appState.uploadManager.undoDeadline(recordID: record.id)
        // Once the Library's details found this upload's own link used up,
        // the row copies, shows and opens nothing (docs/aktar-edge.md, E2).
        let usedUp = EdgeOwnLimitState.shared.isUsedUp(record)
        HStack(spacing: 10) {
            PanelThumbnail(image: ThumbnailStore.shared.image(for: record.id), filename: record.localFilename)

            Button {
                guard !usedUp else { return }
                ClipboardService.copy(appState.uploadManager.copyText(for: record))
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: record.localFilename)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let undoDeadline {
                        HStack(spacing: 6) {
                            RowStatus(text: String(localized: "Link copied"), systemImage: "checkmark.circle", color: AktarColor.success)
                                .fixedSize()
                            // Under the name, never in Copy's place: a
                            // click meant for Copy mustn't delete the upload.
                            UndoButton(deadline: undoDeadline) { appState.uploadManager.undoLatest() }
                        }
                    } else if let expiresAt = record.expiresAt {
                        RowStatus(text: UploadExpiry.deletionLabel(for: expiresAt), systemImage: "timer", color: AktarColor.warning)
                    } else {
                        Text(verbatim: displayURL)
                            .font(AktarFont.mono)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(record.shareURLString)

            HStack(spacing: 2) {
                if usedUp {
                    // In Copy's place, the pill's text without its fill.
                    Text("Used up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .fixedSize()
                } else {
                    Button("Copy") { ClipboardService.copy(appState.uploadManager.copyText(for: record)) }
                        .buttonStyle(PanelPillButtonStyle())
                }
                moreMenu(usedUp: usedUp)
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 2)
        .frame(height: 50)
    }

    private func moreMenu(usedUp: Bool) -> some View {
        Menu {
            if !usedUp {
                RecordShortLinkMenuItems(record: record)
                Button("Copy Markdown") { copy(mode: .markdown) }
                Button("Copy HTML") { copy(mode: .html) }
                RecordTemporaryLinkMenu(record: record)
                RecordLimitedLinkMenuItem(record: record)
                Button("Show QR Code") {
                    QRCodeWindowController.shared.show(for: record, uploadManager: appState.uploadManager)
                }
                Divider()
                Button("Open in Browser") {
                    if let url = record.shareURL { NSWorkspace.shared.open(url) }
                }
            }
            Button("Show in Library") { openLibrary() }
            Divider()
            Button("Delete", role: .destructive) {
                let copies = MirrorCopiesPrompt.ask(for: [record])
                guard copies != .cancel else { return }
                Task { try? await appState.uploadManager.deleteRemote(record, deleteCopies: copies == .deleteCopies) }
            }
        } label: {
            PanelIconLabel { Image(systemName: "ellipsis") }
        }
        .panelMenuLook()
        .fixedSize()
    }

    private var displayURL: String {
        record.shareURLString
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    private func copy(mode: OutputMode) {
        ClipboardService.copy(appState.uploadManager.formattedLink(for: record, mode: mode))
    }
}

/// "Undo · 8s" with a ring that empties as the time runs out. Undo stays
/// while a file of the upload still goes, so the count stops at 0 then.
private struct UndoButton: View {
    let deadline: Date
    let undo: () -> Void
    /// With Reduce Motion on, only the number counts down.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            let left = max(0, deadline.timeIntervalSince(context.date))
            Button(action: undo) {
                HStack(spacing: 4) {
                    if !reduceMotion {
                        ZStack {
                            Circle().stroke(PanelColor.fill, lineWidth: 1.5)
                            Circle()
                                .trim(from: 0, to: left / UploadManager.undoWindow)
                                .stroke(AktarColor.signalText, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 10, height: 10)
                    }
                    Text("Undo \u{00B7} \(Int(left.rounded(.up)))s")
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(AktarColor.signalText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Delete this upload and its short link, and put back what was on the clipboard")
        }
    }
}

/// While recording: the red dot, the time and Stop.
private struct RecordingStrip: View {
    let session: RecordingSession
    let stop: () -> Void

    var body: some View {
        let seconds = Int(session.elapsed)
        PanelStrip(text: String(localized: "Recording \u{00B7} \(String(format: "%d:%02d", seconds / 60, seconds % 60))")) {
            Circle().fill(AktarColor.danger).frame(width: 8, height: 8)
        } actions: {
            Button("Stop", action: stop)
                .buttonStyle(PanelPillButtonStyle())
        }
    }
}

/// Watched Folders in the panel: what they're doing, Pause or Resume, and
/// large batches waiting for Upload or Skip.
private struct WatchPanelSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let service = appState.watchService
        VStack(alignment: .leading, spacing: 6) {
            PanelStrip(text: statusText, detail: activity) {
                Image(systemName: service.isPaused ? "pause.circle.fill" : "eye")
                    .foregroundStyle(service.isPaused ? AktarColor.warningIcon : AktarColor.signalText)
            } actions: {
                if service.manualPause != nil {
                    Button("Resume") { service.resume() }
                        .buttonStyle(PanelPillButtonStyle())
                } else {
                    Menu {
                        Section("Pause Watching") {
                            Button("For 1 Hour") { service.pause(minutes: 60) }
                            Button("Until Tomorrow") { service.pauseUntilTomorrow() }
                            Button("Until I Resume") { service.pause(minutes: nil) }
                        }
                        Divider()
                        Button("Watched Folders\u{2026}") { appState.openSettings(tab: SettingsTab.watchedFolders.rawValue) }
                    } label: {
                        HStack(spacing: 3) {
                            Text("Pause")
                            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                        }
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 9)
                            .frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: AktarRadius.control).fill(PanelColor.fill))
                            .contentShape(Rectangle())
                    }
                    .panelMenuLook()
                    .fixedSize()
                }
            }
            ForEach(service.confirmations, id: \.folder.id) { item in
                WatchConfirmationBanner(folder: item.folder, count: item.count, compact: true)
            }
            ForEach(service.deleteConfirmations, id: \.folder.id) { item in
                WatchDeleteConfirmationBanner(folder: item.folder, names: item.names, compact: true)
            }
        }
    }

    /// "Watching “Screenshots”" for one folder, otherwise the service's
    /// own line ("Watching 3 folders", "Paused until 14:00").
    private var statusText: String {
        let service = appState.watchService
        let enabled = service.folders.filter(\.enabled)
        if !service.isPaused, enabled.count == 1, let folder = enabled.first {
            return String(localized: "Watching \u{201C}\(folder.name)\u{201D}")
        }
        return service.statusLine
    }

    /// "3 waiting · 2 uploading", or nothing when idle.
    private var activity: String? {
        let service = appState.watchService
        var parts: [String] = []
        if service.totalWaiting > 0 { parts.append(String(localized: "\(service.totalWaiting) waiting")) }
        if service.totalUploading > 0 { parts.append(String(localized: "\(service.totalUploading) uploading")) }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}
