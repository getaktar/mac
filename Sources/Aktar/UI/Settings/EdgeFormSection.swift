import SwiftUI

/// The destination form's Advanced > Aktar Edge (docs/aktar-edge.md, "Where"):
/// Set Up Aktar Edge… without it; with it the address, the version and its
/// health, and Update and Remove. Changes here are saved at once, like the
/// setup itself, not with the form's Save.
struct EdgeFormSection: View {
    let destinationID: UUID
    /// A destination that isn't saved yet can't have Edge.
    let isSaved: Bool

    @Environment(AppState.self) private var appState

    private enum Health: Equatable {
        case checking
        case answering(EdgeInfo)
        case failing(String)
    }

    @State private var health: Health = .checking
    @State private var sheet: EdgeSetupView.Mode?
    /// Move and Keep Links (O4): true to pick a target, false for the saved move.
    @State private var moveSheet: Bool?
    /// Also send to (E1): the Worker's own settings, read when the section opens.
    @State private var notifyURL = ""
    @State private var notifyFormat: EdgeRemoteConfig.Format = EdgeRemoteConfig.defaultFormat
    @State private var sendState: SendState = .idle

    private enum SendState: Equatable {
        case idle, loading, saving, saved
        case failed(String)
    }

    private var destination: DestinationConfig? {
        appState.destinationStore.destinations.first { $0.id == destinationID }
    }

    var body: some View {
        Group {
            if let destination, let edge = destination.edge {
                edgeSections(edge, destination: destination)
            } else {
                setUpSection
            }
        }
        .sheet(item: Binding(get: { sheet.map(SheetItem.init) }, set: { sheet = $0?.mode })) { item in
            if let destination {
                EdgeSetupView(mode: item.mode, destination: destination)
                    .environment(appState)
            }
        }
        .sheet(item: Binding(get: { moveSheet.map(MoveSheetItem.init) }, set: { moveSheet = $0?.picking })) { item in
            if let destination {
                EdgeMoveView(destination: destination, picking: item.picking)
                    .environment(appState)
            }
        }
    }

    private struct MoveSheetItem: Identifiable {
        let picking: Bool
        var id: Bool { picking }
    }

    private var moveService: EdgeMoveService { EdgeMoveService.shared }

    /// The move this destination is part of, as source or target.
    private var liveMove: EdgeMoveState? {
        moveService.liveState(for: destinationID, store: appState.destinationStore)
    }

    private struct SheetItem: Identifiable {
        let mode: EdgeSetupView.Mode
        var id: String { "\(mode)" }
    }

    /// Another destination whose Edge already is this bucket's Worker.
    private var workerOwner: DestinationConfig? {
        destination.flatMap { EdgeMove.workerOwner(for: $0, among: appState.destinationStore.destinations) }
    }

    private var setUpSection: some View {
        let option = destination.flatMap(EdgeMove.setupOption) ?? .r2
        return Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Counts, download limits, longer private links and comments, run by a Worker in your own Cloudflare account.")
                    .fixedSize(horizontal: false, vertical: true)
                if case .unavailable(let reason) = option {
                    Text(verbatim: reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if liveMove == nil {
                    // A move's destinations get Edge from the move.
                    Button("Set Up Aktar Edge\u{2026}") { sheet = .install }
                        .disabled(!isSaved || workerOwner != nil)
                    if let workerOwner {
                        Text(verbatim: EdgeMove.workerTakenMessage(workerOwner))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let move = liveMove {
                moveRows(move)
            }
        } header: {
            Text(verbatim: "Aktar Edge")
        } footer: {
            if !isSaved {
                Text("Save the destination first, then set up Aktar Edge.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if option == .s3, liveMove == nil {
                Text("Edge runs on this destination\u{2019}s own domain, which has to be on your Cloudflare account.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Move and Keep Links (O4)

    /// Offered in route mode (links on the destination's own domain).
    @ViewBuilder
    private func moveSection(_ edge: EdgeSettings, destination: DestinationConfig) -> some View {
        if let move = liveMove {
            Section {
                moveRows(move)
            } header: {
                Text("Move and Keep Links")
            }
        } else if EdgeMove.canMove(destination), moveService.liveState(appState.destinationStore) == nil {
            // One move at a time on this Mac.
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Copy the files to another S3-compatible destination. Links on \(edge.host) keep working during and after the move.")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Move and Keep Links\u{2026}") { moveSheet = true }
                }
            } header: {
                Text("Move and Keep Links")
            }
        }
    }

    /// "Moving to <target>…" with Continue Move…, or after it finished
    /// Stop Reading the Old Bucket.
    @ViewBuilder
    private func moveRows(_ move: EdgeMoveState) -> some View {
        let destinations = appState.destinationStore.destinations
        let source = destinations.first { $0.id.uuidString == move.sourceId }
        let target = destinations.first { $0.id.uuidString == move.targetId }
        switch move.phase {
        case .copying:
            VStack(alignment: .leading, spacing: 8) {
                Text(move.sourceId == destinationID.uuidString
                    ? String(localized: "Moving to \(target?.name ?? "")\u{2026}")
                    : String(localized: "Moving from \(source?.name ?? "")\u{2026}"))
                if case .copying(let progress) = moveService.run {
                    Text(verbatim: progress.listing ? EdgeMove.listingText(progress.total) : EdgeMove.copiedText(progress))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Button(moveService.isRunning ? LocalizedStringKey("Show Progress") : LocalizedStringKey("Continue Move\u{2026}")) { moveSheet = false }
            }
        case .finished:
            VStack(alignment: .leading, spacing: 8) {
                Text("Moved to \(target?.name ?? ""). Edge still reads \(source?.name ?? "") for anything missing.")
                    .fixedSize(horizontal: false, vertical: true)
                // Until it's given an address again.
                if source?.id == destinationID, EdgeMove.showsNoPublicAddress(source, state: move), let host = target?.edge?.host {
                    Text(verbatim: EdgeMove.noPublicAddressText(source: source?.name ?? "", host: host, target: target?.name ?? ""))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Stop Reading the Old Bucket") { moveSheet = false }
            }
        }
    }

    @ViewBuilder
    private func edgeSections(_ edge: EdgeSettings, destination: DestinationConfig) -> some View {
        Section {
            LabeledContent("Address") {
                Text(verbatim: edge.url)
                    .font(AktarFont.Sheet.mono)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent("Runs") {
                Text(edge.mode == .route ? LocalizedStringKey("On your domain") : LocalizedStringKey("On a workers.dev address"))
            }
            versionRow(edge)
        } header: {
            Text(verbatim: "Aktar Edge")
        } footer: {
            Text(edge.mode == .route
                ? LocalizedStringKey("Views of every link are counted.")
                : LocalizedStringKey("Views are counted for share pages and links made with Edge."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: edge.url) { await checkHealth(edge) }

        notificationsSection(edge)
        alsoSendToSection(edge)
        commentsSection(edge)
        moveSection(edge, destination: destination)

        Section {
            HStack {
                Button("Remove Edge\u{2026}") { sheet = .remove }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func versionRow(_ edge: EdgeSettings) -> some View {
        switch health {
        case .checking:
            LabeledContent("Version") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    if let version = edge.version { Text(verbatim: version) }
                }
            }
        case .answering(let info):
            LabeledContent("Version") {
                Text(verbatim: info.version)
            }
            switch EdgeVersion.state(deployed: info.version) {
            case .upToDate:
                Label("Up to date", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .updateAvailable(let version):
                HStack {
                    Label(String(localized: "Version \(version) available"), systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(AktarColor.signal)
                    Spacer()
                    Button("Update Edge\u{2026}") { sheet = .update }
                }
            case .newerThanApp:
                Text("Edge is newer than this app. Update Aktar to manage it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failing(let message):
            VStack(alignment: .leading, spacing: 2) {
                Label("Edge doesn\u{2019}t answer", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Try Again") { Task { await checkHealth(edge) } }
        }
    }

    // MARK: - Notifications (E1)

    private func notifyBinding(_ keyPath: WritableKeyPath<EdgeSettings.Notify, Bool>) -> Binding<Bool> {
        Binding(
            get: { destination?.edge?.effectiveNotify[keyPath: keyPath] ?? true },
            set: { value in
                appState.destinationStore.updateEdge(for: destinationID) { edge in
                    var notify = edge.effectiveNotify
                    notify[keyPath: keyPath] = value
                    edge.notify = notify
                }
                // The Worker sends the same kinds to Also send to; best effort.
                if let edge = destination?.edge, let key = EdgeKeychain.load(for: destinationID) {
                    let kinds = edge.effectiveNotify.kinds
                    Task { try? await EdgeClient(base: edge.url, edgeKey: key).putConfig(["notifyKinds": kinds]) }
                }
            }
        )
    }

    private func notificationsSection(_ edge: EdgeSettings) -> some View {
        Section {
            Toggle("First view", isOn: notifyBinding(\.firstView))
            Toggle("Download limit reached", isOn: notifyBinding(\.limit))
            Toggle("New comment", isOn: notifyBinding(\.comments))
        } header: {
            Text("Notifications")
        } footer: {
            Text("Aktar checks for new events when it starts and every 15 minutes while it\u{2019}s running.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Comments (E4)

    private var commentsBinding: Binding<Bool> {
        Binding(
            get: { destination?.edge?.comments ?? false },
            set: { value in appState.destinationStore.updateEdge(for: destinationID) { $0.comments = value } }
        )
    }

    private func commentsSection(_ edge: EdgeSettings) -> some View {
        Section {
            Toggle("Comments and reactions on new share pages", isOn: commentsBinding)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(edge.turnstileSiteKey != nil
                    ? LocalizedStringKey("Comments are checked by Turnstile.")
                    : LocalizedStringKey("Comments are checked by rate limits only."))
                Text("Turn them on or off for one page, and delete comments, in the Library details.")
                if edge.mode == .workersDev {
                    Text("A page with comments is copied with its workers.dev link, since only pages served by Edge show them.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func alsoSendToSection(_ edge: EdgeSettings) -> some View {
        Section {
            TextField("Address", text: $notifyURL, prompt: Text(verbatim: notifyFormat.placeholder))
                .onChange(of: notifyURL) { if sendState != .loading { sendState = .idle } }
            Picker("Format", selection: $notifyFormat) {
                Text(verbatim: "ntfy").tag(EdgeRemoteConfig.Format.ntfy)
                Text("Webhook (JSON)").tag(EdgeRemoteConfig.Format.json)
            }
            .onChange(of: notifyFormat) { if sendState != .loading { sendState = .idle } }
            HStack {
                switch sendState {
                case .loading, .saving:
                    ProgressView().controlSize(.small)
                case .saved:
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                case .failed(let message):
                    Text(verbatim: message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                case .idle:
                    EmptyView()
                }
                Spacer()
                Button("Save") { Task { await saveAlsoSendTo(edge) } }
                    .disabled(sendState == .loading || sendState == .saving || !isNotifyURLValid)
            }
        } header: {
            Text("Also send to")
        } footer: {
            Text("Edge sends each event here as it happens, also while Aktar is closed, so it reaches your phone too. ntfy gets a short message, a webhook the event as JSON. Leave it empty to send nothing.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: edge.url) { await loadAlsoSendTo(edge) }
    }

    private var trimmedNotifyURL: String {
        notifyURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isNotifyURLValid: Bool {
        trimmedNotifyURL.isEmpty || (trimmedNotifyURL.lowercased().hasPrefix("https://") && URL(string: trimmedNotifyURL)?.host != nil && !trimmedNotifyURL.contains(" "))
    }

    private func loadAlsoSendTo(_ edge: EdgeSettings) async {
        guard let key = EdgeKeychain.load(for: destinationID) else { return }
        sendState = .loading
        do {
            let status = try await EdgeClient(base: edge.url, edgeKey: key).status()
            notifyURL = status.config.notifyUrl ?? ""
            // What the Worker has, its default (Webhook JSON) on a new one.
            notifyFormat = status.config.notifyFormat
            sendState = .idle
        } catch {
            sendState = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func saveAlsoSendTo(_ edge: EdgeSettings) async {
        guard let key = EdgeKeychain.load(for: destinationID) else {
            sendState = .failed(EdgeError.refusedKey.errorDescription ?? "")
            return
        }
        sendState = .saving
        let url = trimmedNotifyURL
        let values: [String: Any] = [
            "notifyUrl": url.isEmpty ? NSNull() : url,
            "notifyFormat": notifyFormat.rawValue,
            "notifyKinds": edge.effectiveNotify.kinds,
        ]
        do {
            try await EdgeClient(base: edge.url, edgeKey: key).putConfig(values)
            sendState = .saved
        } catch {
            sendState = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func checkHealth(_ edge: EdgeSettings) async {
        health = .checking
        do {
            let info = try await EdgeClient(base: edge.url, edgeKey: nil).info()
            health = .answering(info)
            appState.destinationStore.noteEdgeVersion(info.version, for: destinationID)
        } catch let error as EdgeError {
            health = .failing(error.detail ?? error.errorDescription ?? "")
        } catch {
            health = .failing(error.localizedDescription)
        }
    }
}

extension DestinationStore {
    /// Changes a destination's Edge settings in place (the notification
    /// toggles), saved at once.
    func updateEdge(for destinationID: UUID, _ change: (inout EdgeSettings) -> Void) {
        guard var config = destinations.first(where: { $0.id == destinationID }), var edge = config.edge else { return }
        change(&edge)
        config.edge = edge
        update(config)
    }
}
