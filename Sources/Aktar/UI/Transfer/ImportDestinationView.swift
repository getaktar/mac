import AppKit
import SwiftUI

/// "Import from Another Device": a transfer link, scanned with the camera
/// or pasted, and the transfer code shown on the other device. Where the
/// destination it carries sends files and links is shown for review first
/// (its webhooks, scripts, "Use for" rules and template only come along if
/// they're kept there), then it's saved, Test Connection runs by itself and
/// its result is shown, with Edit for anything to change.
struct ImportDestinationView: View {
    /// A link from aktar://import, already filled in.
    var initialLink: String?
    /// Done, or the destination saved again from Edit.
    var onImported: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var link = ""
    @State private var linkError: String?
    @State private var code = ""
    @State private var codeError: String?
    @State private var isOpening = false
    @State private var scanner = TransferScanner()
    /// Bumped to put the keyboard focus in the code field.
    @State private var codeFocusRequest = 0
    @State private var step = Step.link
    @State private var testResult: ConnectionResult?
    /// Why the test couldn't reach the bucket at all.
    @State private var testError: String?
    @State private var isTesting = false
    @State private var keepHooks = false
    @State private var keepUseFor = false
    @State private var keepTemplate = false
    /// History sync's key from the transfer, when it carried one and sync
    /// isn't on here yet (docs/history-sync.md, "With a QR transfer").
    @State private var syncKey: SyncKeyMaterial?
    @State private var joinSync = true
    @State private var isJoiningSync = false
    @State private var syncError: String?

    init(initialLink: String? = nil, onImported: @escaping () -> Void) {
        self.initialLink = initialLink
        self.onImported = onImported
    }

    private enum Step {
        case link
        /// Opened: what it brings, before it's saved.
        case review(DestinationTransfer.Payload, existing: DestinationConfig?)
        /// Saved: the test and its result.
        case saved(DestinationConfig, updated: Bool)
        /// Edit, the usual form for the saved destination.
        case editing(DestinationConfig)
    }

    var body: some View {
        switch step {
        case .link:
            linkAndCode
        case .review(let payload, let existing):
            review(payload, existing: existing)
        case .saved(let config, let updated):
            savedResult(config, updated: updated)
        case .editing(let config):
            DestinationFormView(existing: config) { config, credentials in
                appState.destinationStore.update(config)
                try? KeychainService.save(credentials, for: config.id)
                onImported()
            }
        }
    }

    private var linkAndCode: some View {
        VStack(spacing: 0) {
            header("Import from Another Device", symbol: "qrcode.viewfinder", subtitle: "Scan the code on your other device, or paste its transfer link.")

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    scanCard

                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Paste Transfer Link", text: $link, prompt: Text("Paste the transfer link here"))
                            .textFieldStyle(.plain)
                            .font(AktarFont.Sheet.mono)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(card(cornerRadius: AktarRadius.control))
                            .onChange(of: link) { checkLink() }
                        if let linkError {
                            Label(linkError, systemImage: "xmark.circle.fill")
                                .font(AktarFont.Sheet.small)
                                .foregroundStyle(AktarColor.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if hasValidLink {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Transfer Code").font(AktarFont.Sheet.body)
                                Spacer()
                                TransferCodeField(text: $code, focusRequest: codeFocusRequest)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(card(cornerRadius: AktarRadius.card))
                            .onChange(of: code) { codeError = nil }
                            if let codeError {
                                Label(codeError, systemImage: "xmark.circle.fill")
                                    .font(AktarFont.Sheet.small)
                                    .foregroundStyle(AktarColor.danger)
                            } else {
                                Text("Enter the transfer code shown on the other device.")
                                    .font(AktarFont.Sheet.small)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Label("Only import this if you trust where the link came from.", systemImage: "lock")
                        .font(AktarFont.Sheet.small)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: AktarRadius.card).fill(Color.primary.opacity(0.06)))
                }
                .padding(20)
            }

            Divider()

            HStack {
                if isOpening {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Continue") { openLink() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasValidLink || code.isEmpty || isOpening)
            }
            .padding(14)
        }
        .frame(width: 460, height: 560)
        .background(SettingsColor.page)
        .onAppear {
            scanner.onFound = { text in
                link = text
                checkLink()
            }
            if let initialLink {
                link = initialLink
                checkLink()
            }
        }
        .onDisappear { scanner.stop() }
    }

    /// The title row of each step: an icon tile, a title and a line under it.
    private func header(_ title: LocalizedStringKey, symbol: String, subtitle: LocalizedStringKey? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(AktarColor.signal)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10).fill(AktarColor.signalSoft))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AktarFont.Sheet.title)
                if let subtitle {
                    Text(subtitle)
                        .font(AktarFont.Sheet.small)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
        }
        .padding(16)
    }

    private func card(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(SettingsColor.card)
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(SettingsColor.line))
    }

    /// The camera, or what stands in for it: a card of the same height in
    /// every state, so the fields under it don't move.
    private var scanCard: some View {
        ZStack {
            switch scanner.state {
            case .scanning, .starting:
                CameraPreview(session: scanner.capture.session)
                    .background(Color.black)
                    .overlay { ScanFrame().frame(width: 150, height: 150) }
                    .overlay(alignment: .bottom) {
                        HStack(spacing: 8) {
                            Text("Point the camera at the QR code on your other device.")
                                .font(AktarFont.Sheet.small)
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            Button("Cancel") { scanner.stop() }
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.55))
                    }
            case .noCamera:
                scanPlaceholder(symbol: "video.slash") {
                    Text("No camera found. Paste the transfer link instead.")
                }
            case .denied:
                scanPlaceholder(symbol: "video.slash") {
                    Text("Camera access is off. Turn it on in Settings, or paste the transfer link instead.")
                    Button("Open System Settings") { PermissionWindow.shared.show(.camera) }
                        .controlSize(.small)
                }
            case .idle:
                if hasValidLink {
                    scanPlaceholder(symbol: "checkmark.circle.fill", tint: AktarColor.successIcon) {
                        Text("Transfer link ready")
                    }
                } else {
                    scanPlaceholder(symbol: "qrcode.viewfinder") {
                        Button {
                            linkError = nil
                            scanner.start()
                        } label: {
                            Label("Scan QR Code", systemImage: "camera")
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
        .background(card(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func scanPlaceholder<Content: View>(symbol: String, tint: Color = AktarColor.signal, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.12)))
                .accessibilityHidden(true)
            content()
                .font(AktarFont.Sheet.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
    }

    private var hasValidLink: Bool {
        !link.isEmpty && linkError == nil
    }

    /// A link that can't work is turned away before a code is asked for.
    private func checkLink() {
        codeError = nil
        guard !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            linkError = nil
            return
        }
        do {
            try DestinationTransfer.envelope(from: link)
            linkError = nil
            scanner.stop()
            codeFocusRequest += 1
        } catch {
            linkError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func openLink() {
        guard hasValidLink, !isOpening else { return }
        guard DestinationTransfer.normalizeCode(code) != nil else {
            codeError = DestinationTransferError.wrongCode.errorDescription
            codeFocusRequest += 1
            return
        }
        isOpening = true
        let link = link
        let code = code
        Task {
            defer { isOpening = false }
            do {
                // The key derivation is slow on purpose; keep it off the main thread.
                let payload = try await Task.detached(priority: .userInitiated) {
                    try DestinationTransfer.open(link, code: code)
                }.value
                resolveDuplicate(payload)
            } catch let error as DestinationTransferError where error == .wrongCode {
                codeError = error.errorDescription
                codeFocusRequest += 1
            } catch {
                linkError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// The same destination (by ID) is already here: update it, or keep
    /// both under a new ID and a "Copy" name.
    private func resolveDuplicate(_ payload: DestinationTransfer.Payload) {
        guard let existing = appState.destinationStore.destinations.first(where: { $0.id == payload.destination.id }) else {
            startReview(payload, updating: nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "\u{201C}\(existing.name)\u{201D} is already on this device.")
        if !DestinationTransfer.uploadsToSamePlace(payload.destination, as: existing) {
            alert.informativeText = String(localized: "The imported settings upload to a different place than \u{201C}\(existing.name)\u{201D} does now. Only update it if you trust where this link came from.")
        }
        alert.addButton(withTitle: String(localized: "Update Existing"))
        alert.addButton(withTitle: String(localized: "Add as Copy"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            startReview(payload, updating: existing)
        case .alertSecondButtonReturn:
            var payload = payload
            payload.destination.id = UUID()
            payload.destination.name = String(localized: "\(payload.destination.name) Copy")
            startReview(payload, updating: nil)
        default:
            break
        }
    }

    private func startReview(_ payload: DestinationTransfer.Payload, updating existing: DestinationConfig?) {
        keepHooks = false
        keepUseFor = false
        keepTemplate = false
        step = .review(payload, existing: existing)
    }

    /// The template is app-wide here, so it's only taken over while this
    /// Mac still has the default one.
    private func templateApplies(_ payload: DestinationTransfer.Payload) -> Bool {
        payload.customTemplate != nil && appState.uploadManager.customTemplate == UploadManager.defaultCustomTemplate
    }

    private func review(_ payload: DestinationTransfer.Payload, existing: DestinationConfig?) -> some View {
        let config = payload.destination
        let hookCount = config.hooks?.count ?? 0
        return VStack(spacing: 0) {
            header("Review Before Importing", symbol: "checklist")

            Divider()

            Form {
                Section {
                    LabeledContent("Name", value: config.name)
                    LabeledContent("Storage", value: config.kind == .s3 ? "\(payload.endpointHost) \u{00B7} \(config.bucket)" : config.storageLocation)
                    LabeledContent("Links", value: payload.publicHost)
                    if let shortLinkHost = payload.shortLinkHost {
                        LabeledContent("Short Links", value: shortLinkHost)
                    }
                } header: {
                    Text("Where Files and Links Go")
                } footer: {
                    Text("Only import this if you trust where the link came from.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if hookCount > 0 {
                    Section {
                        ForEach(Array(payload.webhookHosts.enumerated()), id: \.offset) { _, host in
                            Label(host, systemImage: "network")
                        }
                        ForEach(Array(payload.scriptNames.enumerated()), id: \.offset) { _, name in
                            Label(name, systemImage: "terminal")
                        }
                        Toggle("Keep webhooks and scripts (\(hookCount))", isOn: $keepHooks)
                    } header: {
                        Text("After Upload")
                    } footer: {
                        Text("Webhooks receive each upload\u{2019}s link and file name, and scripts run on this Mac. Left off, they\u{2019}re imported turned off.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let routing = config.useFor, !routing.isEmpty {
                    Section {
                        Text(verbatim: ListFormatter.localizedString(byJoining: routing.kinds.map(\.label) + routing.extensions.map { "." + $0 }))
                        Toggle("Keep \u{201C}Use for\u{201D} rules", isOn: $keepUseFor)
                    } header: {
                        Text("Use For")
                    } footer: {
                        Text("These files would go to this destination instead of your default one.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if templateApplies(payload), let template = payload.customTemplate {
                    Section {
                        Text(verbatim: template)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                        Toggle("Use this output template", isOn: $keepTemplate)
                    } header: {
                        Text("Output Template")
                    } footer: {
                        Text("What Aktar copies after an upload.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(existing == nil ? String(localized: "Import") : String(localized: "Update Existing")) {
                    save(
                        payload.reviewed(
                            keepHooks: keepHooks,
                            keepUseFor: keepUseFor,
                            keepTemplate: keepTemplate && templateApplies(payload),
                            updating: existing
                        ),
                        updating: existing
                    )
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 460, height: 560)
    }

    /// Saves the destination as reviewed, keys included, then tests it. A
    /// failed test leaves it saved; Edit is there to fix it.
    private func save(_ payload: DestinationTransfer.Payload, updating existing: DestinationConfig?) {
        let store = appState.destinationStore
        var config = payload.destination
        try? KeychainService.save(payload.credentials, for: config.id)
        // Aktar Edge: the sent key, or (from an app without Edge, for the
        // same bucket) what this Mac already has.
        if config.edge != nil, let key = payload.edgeKey {
            try? EdgeKeychain.save(key, for: config.id)
        } else if let existing, existing.edge != nil, DestinationFormView.Connection(existing) == DestinationFormView.Connection(config) {
            config.edge = existing.edge
        } else {
            config.edge = nil
            EdgeKeychain.delete(for: config.id)
        }
        if let existing {
            config.isDefault = existing.isDefault
            // Copies and fallback name destinations on this Mac: kept.
            config.mirrors = existing.mirrors
            config.fallback = existing.fallback
            // Auto-delete stays as it was while it's the same bucket; another
            // bucket hasn't been checked for the rules.
            let sameBucket = DestinationFormView.Connection(existing) == DestinationFormView.Connection(config)
            ExpiryRuleStore.shared.set(config.id, durations: sameBucket ? ExpiryRuleStore.shared.durations(existing.id) : [])
            store.update(config)
        } else {
            // A new destination hasn't been checked for the rules either.
            ExpiryRuleStore.shared.set(config.id, active: false)
            // `add` makes it the default when it's the first one here.
            store.add(config)
        }
        // Only when it was kept in the review, which offers it only while
        // this Mac still has the default one.
        let manager = appState.uploadManager
        if let template = payload.customTemplate, manager.customTemplate == UploadManager.defaultCustomTemplate {
            manager.customTemplate = template
        }
        syncKey = appState.sync.isEnabled || !config.canHoldSync ? nil : payload.sync
        step = .saved(config, updated: existing != nil)
        // Before the result step first draws, so it starts on "Testing…".
        isTesting = true
        Task { await testConnection(config, credentials: payload.credentials) }
    }

    private func testConnection(_ config: DestinationConfig, credentials: StorageCredentials) async {
        isTesting = true
        defer { isTesting = false }
        do {
            testResult = try await StorageBackends.make(config: config, credentials: credentials).testConnection()
            testError = nil
        } catch {
            testResult = nil
            testError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func savedResult(_ config: DestinationConfig, updated: Bool) -> some View {
        VStack(spacing: 0) {
            header("Import from Another Device", symbol: "qrcode.viewfinder")

            Divider()

            Form {
                Section {
                    Label(
                        updated
                            ? String(localized: "\u{201C}\(config.name)\u{201D} was updated.")
                            : String(localized: "\u{201C}\(config.name)\u{201D} was added."),
                        systemImage: "checkmark.circle.fill"
                    )
                    .foregroundStyle(AktarColor.success)
                    Text(verbatim: "\(config.providerDisplayName) · \(config.storageLocation)")
                        .foregroundStyle(.secondary)
                }

                if isTesting {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Testing…")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ConnectionTestSection(result: testResult, error: testError, kind: config.kind)
                }

                if syncKey != nil {
                    Section {
                        Toggle("Also turn on History Sync with this destination", isOn: $joinSync)
                            .disabled(isJoiningSync)
                        if isJoiningSync {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(appState.sync.statusText)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let syncError {
                            Text(syncError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Edit") {
                    // The stored copy: the store may have changed the
                    // default flag on the way in.
                    step = .editing(appState.destinationStore.destinations.first { $0.id == config.id } ?? config)
                }
                Button("Done") { finish(config) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isJoiningSync)
            }
            .padding(14)
        }
        .frame(width: 460, height: 560)
    }

    /// Joins history sync with the transferred key first when asked. A key
    /// from before a passphrase change doesn't match: then Settings > Sync
    /// asks for the passphrase.
    private func finish(_ config: DestinationConfig) {
        guard let key = syncKey, joinSync, syncError == nil else {
            onImported()
            return
        }
        isJoiningSync = true
        Task {
            defer { isJoiningSync = false }
            let stored = appState.destinationStore.destinations.first { $0.id == config.id } ?? config
            do {
                try await appState.sync.turnOn(destination: stored, passphrase: nil, creating: false, transferredKey: key)
                onImported()
            } catch {
                syncKey = nil
                syncError = SyncService.message(for: error, destination: stored.name)
                    + " " + String(localized: "Turn on History Sync in Settings > Sync with the passphrase.")
            }
        }
    }
}

/// The four corners a QR code is lined up in, over the camera picture.
private struct ScanFrame: View {
    var body: some View {
        Canvas { context, size in
            let length: CGFloat = 26
            let w = size.width, h = size.height
            var path = Path()
            let corners: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(0, 0, 1, 1), (w, 0, -1, 1), (0, h, 1, -1), (w, h, -1, -1)]
            for (x, y, dx, dy) in corners {
                path.move(to: CGPoint(x: x + dx * length, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy * length))
            }
            context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
