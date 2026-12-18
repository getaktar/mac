import AppKit
import SwiftUI

/// Set Up, Update and Remove Aktar Edge (docs/aktar-edge.md, "E0"), in the
/// R2 setup sheet's layout: a pasted Cloudflare token, then the steps. The
/// token isn't kept; the edge key goes to the Keychain. Import from Another
/// Service (N4) opens it for Add <old host> to Edge: a route for that host
/// to the same Worker, kept in `edge.hosts`.
struct EdgeSetupView: View {
    enum Mode: Equatable {
        case install
        case update
        case remove
        /// Add <old host> to Edge (N4).
        case addHost(String)
    }

    let mode: Mode
    let destination: DestinationConfig

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    private enum Step: Equatable {
        case confirmRemove
        case token
        case options
        case working
        case done
    }

    private enum StageState: Equatable {
        case waiting, running, done, failed
    }

    @State private var step: Step
    @State private var token = ""
    @State private var tokenError: String?
    @State private var isChecking = false
    @State private var accounts: [CloudflareSetup.Account] = []
    @State private var accountID = ""
    @State private var plan: EdgeInstaller.Plan?
    @State private var isPlanning = false
    @State private var planError: String?
    @State private var deleteData = false

    @State private var progress: [EdgeInstaller.Stage: StageState] = [:]
    @State private var removeState: StageState = .waiting
    @State private var setupError: String?
    @State private var showsDashboardLink = false
    @State private var result: EdgeInstaller.Result?
    @State private var updatedVersion: String?

    init(mode: Mode, destination: DestinationConfig) {
        self.mode = mode
        self.destination = destination
        _step = State(initialValue: mode == .remove ? .confirmRemove : .token)
        _accountID = State(initialValue: destination.edge?.accountId ?? destination.accountID ?? "")
    }

    var body: some View {
        switch step {
        case .confirmRemove:
            page(continueTitle: "Continue", canContinue: true, busy: false, action: { step = .token }, secondary: AnyView(forgetButton)) {
                confirmRemoveForm
            }
        case .token:
            page(continueTitle: "Continue", canContinue: !trimmedToken.isEmpty && !isChecking, busy: isChecking,
                 back: mode == .remove ? { step = .confirmRemove } : nil, action: checkToken) {
                tokenForm
            }
        case .options:
            page(continueTitle: "Set Up", canContinue: plan != nil && !isPlanning && !accountID.isEmpty, busy: isPlanning, back: { step = .token }, action: run) {
                optionsForm
            }
        case .working:
            page(continueTitle: workingTitle, canContinue: false, busy: setupError == nil,
                 back: setupError == nil ? nil : { step = mode == .install ? .options : .token }, action: {}) {
                workingForm
            }
        case .done:
            page(continueTitle: "Done", canContinue: true, busy: false, showsCancel: false, action: { dismiss() }) {
                doneForm
            }
        }
    }

    private var workingTitle: LocalizedStringKey {
        switch mode {
        case .install: "Set Up"
        case .update: "Update Edge"
        case .remove: "Remove Edge"
        case .addHost(let host): "Add \(host) to Edge"
        }
    }

    // MARK: - Remove

    @ViewBuilder
    private var confirmRemoveForm: some View {
        Section {
            Text("Remove Aktar Edge? Normal links keep working. Links with a download limit and private links longer than 7 days stop working. Counts and comments stay in your Cloudflare account unless you delete them.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Also delete counts and comments", isOn: $deleteData)
        } footer: {
            Text("Forget Edge removes it from this Mac only, without a token. The Worker keeps running in your Cloudflare account.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var forgetButton: some View {
        Button("Forget Edge") {
            appState.destinationStore.setEdge(nil, key: nil, for: destination.id)
            dismiss()
        }
    }

    // MARK: - Token

    private var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var tokenForm: some View {
        Section {
            Text(intro)
                .fixedSize(horizontal: false, vertical: true)
        }

        Section {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    NSWorkspace.shared.open(EdgeInstaller.tokenURL)
                } label: {
                    Label("Open Cloudflare", systemImage: "arrow.up.right.square")
                }
                Text("The permissions are already filled in (Workers Scripts, Workers Routes, D1 and R2 Storage: Edit, Zone: Read, Turnstile: Edit). Scroll down, select Continue to summary, then Create Token, and copy the token.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("1. Create a token")
        }

        Section {
            SecureField("API Token", text: $token, prompt: Text("Paste the token here"))
                .onChange(of: token) { tokenError = nil }
                .onSubmit(checkToken)
            if let tokenError {
                Label(tokenError, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
        } header: {
            Text("2. Paste it")
        } footer: {
            Text("The token isn\u{2019}t stored. Aktar uses it for this step only; day to day it talks to Edge with a key of its own, kept in your Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var intro: LocalizedStringKey {
        switch mode {
        case .install: "Counts, download limits, longer private links and comments, run by a Worker in your own Cloudflare account. Aktar sets it up with an API token."
        case .update: "Aktar uploads the new Worker with the same database and key, so counts and links stay as they are."
        case .remove: "Aktar removes the Worker with an API token from your Cloudflare account."
        case .addHost(let host): "Aktar adds a route for \(host) to this destination\u{2019}s Worker, so the old links reach their new places."
        }
    }

    private var installer: EdgeInstaller {
        EdgeInstaller(api: CloudflareAPI(token: trimmedToken))
    }

    private func checkToken() {
        guard !trimmedToken.isEmpty, !isChecking else { return }
        isChecking = true
        tokenError = nil
        let installer = installer
        Task {
            defer { isChecking = false }
            do {
                try await installer.verifyToken()
                switch mode {
                case .install:
                    if accountID.isEmpty {
                        let found = try await installer.accounts()
                        guard let first = found.first else {
                            tokenError = String(localized: "This token can\u{2019}t see any Cloudflare account. Create it with the button above, for all accounts.")
                            return
                        }
                        accounts = found
                        accountID = first.id
                    }
                    step = .options
                    await makePlan()
                case .update, .remove, .addHost:
                    run()
                }
            } catch {
                tokenError = message(for: error)
            }
        }
    }

    // MARK: - Options

    @ViewBuilder
    private var optionsForm: some View {
        if accounts.count > 1 {
            Section {
                Picker("Account", selection: Binding(get: { accountID }, set: { id in
                    accountID = id
                    Task { await makePlan() }
                })) {
                    ForEach(accounts) { account in
                        Text(account.name).tag(account.id)
                    }
                }
            }
        }

        if let planError {
            Section {
                Label(planError, systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
        }

        if let plan {
            Section {
                if plan.mode == .route, let host = plan.host {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On your domain")
                                .font(AktarFont.Sheet.title)
                            Text("Edge answers on \(host), your destination\u{2019}s own domain, which is on this Cloudflare account. Views of every link are counted.")
                                .font(AktarFont.Sheet.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "globe")
                    }
                } else {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("On a workers.dev address")
                                .font(AktarFont.Sheet.title)
                            Text(workersDevReason)
                                .font(AktarFont.Sheet.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Normal links keep going straight to the bucket. Views are counted for share pages and links made with Edge.")
                                .font(AktarFont.Sheet.body)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "network")
                    }
                }
            } header: {
                Text("Where Edge runs")
            } footer: {
                if plan.mode == .workersDev {
                    Text("A domain of your own on Cloudflare, set as the destination\u{2019}s public base URL, lets Edge count every link and keeps the bucket\u{2019}s own address out of links.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("Worker") {
                    Text(verbatim: EdgeNames.worker(bucket: destination.bucket))
                        .font(AktarFont.Sheet.mono)
                        .textSelection(.enabled)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if !isR2 {
                        Label("Your access keys for this bucket are kept in the Worker, encrypted with the edge key.", systemImage: "lock")
                    }
                    Text("Workers Free covers 100,000 requests a day. Aktar runs no server and gets no data: counts stay in your Cloudflare account.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isR2: Bool { destination.preset == .cloudflareR2 }

    private var workersDevReason: String {
        if EdgeInstaller.routableHost(publicBaseURL: destination.publicBaseURL) == nil {
            return String(localized: "The destination\u{2019}s public base URL isn\u{2019}t a domain of your own (an r2.dev address, say).")
        }
        return String(localized: "The destination\u{2019}s domain isn\u{2019}t on this Cloudflare account.")
    }

    private func makePlan() async {
        isPlanning = true
        planError = nil
        plan = nil
        defer { isPlanning = false }
        do {
            let made = try await installer.plan(publicBaseURL: destination.publicBaseURL, account: accountID)
            // A non-R2 destination needs route mode (O4).
            if let problem = EdgeMove.planProblem(made, isR2: isR2) {
                planError = problem
            } else {
                plan = made
            }
        } catch {
            planError = message(for: error)
        }
    }

    // MARK: - Running

    private var stages: [EdgeInstaller.Stage] {
        switch mode {
        case .install: EdgeInstaller.Stage.allCases
        case .update: [.worker, .check]
        case .remove, .addHost: []
        }
    }

    private func title(_ stage: EdgeInstaller.Stage) -> LocalizedStringKey {
        switch stage {
        case .database: "Create the database"
        case .worker: "Upload the Worker"
        case .reach: plan?.mode == .route ? "Add the route on your domain" : "Turn on the workers.dev address"
        case .turnstile: "Set up Turnstile against spam"
        case .check: "Check that Edge answers"
        }
    }

    @ViewBuilder
    private var workingForm: some View {
        Section {
            if mode == .remove {
                stageRow(removeState, title: deleteData ? "Remove the Worker, its counts and comments" : "Remove the Worker")
            } else if case .addHost(let host) = mode {
                stageRow(removeState, title: "Add a route on \(host)")
            } else {
                ForEach(stages, id: \.self) { stage in
                    stageRow(progress[stage] ?? .waiting, title: title(stage))
                }
            }
            if let setupError {
                Label(setupError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                if showsDashboardLink {
                    Button("Open Workers & Pages") { NSWorkspace.shared.open(EdgeInstaller.workersDashboard) }
                }
            }
        }
    }

    private func stageRow(_ state: StageState, title: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            switch state {
            case .waiting:
                Image(systemName: "circle").foregroundStyle(.tertiary)
            case .running:
                ProgressView().controlSize(.small)
            case .done:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            }
            Text(title)
        }
    }

    private func run() {
        step = .working
        setupError = nil
        showsDashboardLink = false
        progress = [:]
        removeState = .waiting
        let installer = installer
        // A separate name first: Xcode 26.3's compiler crashes on a constant
        // that reads the property it shadows in its own initializer.
        let shown = self.destination
        let destination = appState.destinationStore.destinations.first { $0.id == shown.id } ?? shown
        guard let script = EdgeBundle.script() else {
            setupError = EdgeInstaller.InstallError.noScript.errorDescription
            return
        }
        Task {
            do {
                switch mode {
                case .install:
                    guard let plan else { return }
                    let r2 = destination.preset == .cloudflareR2
                    // O4: a non-R2 destination is the Worker's only origin, with its keys.
                    let origins = r2 ? nil : [try EdgeMove.origin(for: destination, credentials: try KeychainService.load(for: destination.id))]
                    let result = try await installer.install(
                        account: accountID,
                        bucket: destination.bucket,
                        r2: r2,
                        plan: plan,
                        existingKey: EdgeKeychain.load(for: destination.id),
                        existing: destination.edge,
                        script: script,
                        origins: origins
                    ) { stage in
                        finishRunning(as: .done)
                        progress[stage] = .running
                    } keyMade: { key in
                        // Before the upload: a run after a failed one uses
                        // the key of the Worker already deployed.
                        try? EdgeKeychain.save(key, for: destination.id)
                    }
                    finishRunning(as: .done)
                    appState.destinationStore.setEdge(result.edge, key: result.edgeKey, for: destination.id)
                    self.result = result
                    step = .done
                case .update:
                    guard let edge = destination.edge, let key = EdgeKeychain.load(for: destination.id) else {
                        throw EdgeError.refusedKey
                    }
                    progress[.worker] = .running
                    // After a move from R2 the old bucket stays bound until Edge stops reading it.
                    let store = appState.destinationStore
                    let binding = EdgeMove.r2BindingBucket(for: destination, state: EdgeMoveService.shared.liveState(store), destinations: store.destinations)
                    let version = try await installer.update(edge: edge, bucket: binding ?? destination.bucket, r2: binding != nil, edgeKey: key, script: script)
                    progress[.worker] = .done
                    progress[.check] = .done
                    var updated = edge
                    updated.version = version
                    appState.destinationStore.setEdge(updated, key: key, for: destination.id)
                    updatedVersion = version
                    step = .done
                case .remove:
                    guard let edge = destination.edge else { return }
                    removeState = .running
                    try await installer.remove(edge: edge, deleteData: deleteData)
                    removeState = .done
                    appState.destinationStore.setEdge(nil, key: nil, for: destination.id)
                    step = .done
                case .addHost(let host):
                    guard let edge = destination.edge else { return }
                    removeState = .running
                    let added = try await installer.addHost(host, edge: edge)
                    // Kept so Remove Edge deletes this route too.
                    if var latest = appState.destinationStore.destinations.first(where: { $0.id == destination.id }), var latestEdge = latest.edge {
                        latestEdge.hosts = latestEdge.withHost(added)
                        latest.edge = latestEdge
                        appState.destinationStore.update(latest)
                    }
                    removeState = .done
                    step = .done
                }
            } catch {
                finishRunning(as: .failed)
                // A key saved for a destination that's gone meanwhile goes too.
                if mode == .install, !appState.destinationStore.destinations.contains(where: { $0.id == destination.id }) {
                    EdgeKeychain.delete(for: destination.id)
                }
                if mode == .remove || removeState == .running { removeState = .failed }
                setupError = message(for: error)
                showsDashboardLink = (error as? EdgeInstaller.InstallError) == .noWorkersDev
            }
        }
    }

    private func finishRunning(as state: StageState) {
        for (stage, value) in progress where value == .running {
            progress[stage] = state
        }
    }

    // MARK: - Done

    @ViewBuilder
    private var doneForm: some View {
        switch mode {
        case .install:
            if let result {
                Section {
                    Label("Aktar Edge is set up.", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    LabeledContent("Address") {
                        Text(verbatim: result.edge.url)
                            .font(AktarFont.Sheet.mono)
                            .textSelection(.enabled)
                    }
                    if let version = result.edge.version {
                        LabeledContent("Version") { Text(verbatim: version) }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(result.edge.mode == .route
                            ? LocalizedStringKey("Views of every link are counted.")
                            : LocalizedStringKey("Views are counted for share pages and links made with Edge."))
                        if result.turnstileSkipped {
                            Text("Comments will be checked by rate limits only.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        case .update:
            Section {
                Label("Aktar Edge is up to date.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if let updatedVersion {
                    LabeledContent("Version") { Text(verbatim: updatedVersion) }
                }
            }
        case .remove:
            Section {
                Label("Aktar Edge was removed.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Normal links are served by the bucket again.")
                    .foregroundStyle(.secondary)
            }
        case .addHost(let host):
            Section {
                Label("Old links on \(host) go through Aktar Edge now.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("\(host) has to point at Cloudflare (proxied) for its requests to reach the Worker.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Layout

    private var stepTitles: [String] {
        switch mode {
        case .install:
            [String(localized: "API token"), String(localized: "Options"), String(localized: "Set Up"), String(localized: "Done")]
        case .update:
            [String(localized: "API token"), String(localized: "Update"), String(localized: "Done")]
        case .remove:
            [String(localized: "Confirm"), String(localized: "API token"), String(localized: "Remove"), String(localized: "Done")]
        case .addHost:
            [String(localized: "API token"), String(localized: "Set Up"), String(localized: "Done")]
        }
    }

    private var stepIndex: Int {
        switch (mode, step) {
        case (.remove, .confirmRemove): 0
        case (.remove, .token): 1
        case (.remove, .working): 2
        case (.remove, _): 4
        case (.update, .token), (.addHost, .token): 0
        case (.update, .working), (.addHost, .working): 1
        case (.update, _), (.addHost, _): 3
        case (_, .token): 0
        case (_, .options): 1
        case (_, .working): 2
        default: 4
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "bolt.horizontal.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(red: 0.66, green: 0.29, blue: 0.0))
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.50, blue: 0.13).opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "Aktar Edge").font(AktarFont.Sheet.title)
                    Text(verbatim: "\(destination.name) \u{00B7} \(destination.bucket)")
                        .font(AktarFont.Sheet.small)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            SetupStepper(titles: stepTitles, current: stepIndex)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
    }

    private func page<Content: View>(
        continueTitle: LocalizedStringKey,
        canContinue: Bool,
        busy: Bool,
        showsCancel: Bool = true,
        back: (() -> Void)? = nil,
        action: @escaping () -> Void,
        secondary: AnyView? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form { content() }
                .formStyle(.grouped)
            Divider()
            HStack {
                if let secondary { secondary }
                if busy {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if let back {
                    Button("Back", action: back)
                }
                if showsCancel {
                    Button("Cancel") { dismiss() }
                }
                Button(continueTitle, action: action)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canContinue)
            }
            .padding()
        }
        .frame(width: 520, height: 580)
    }

    /// An Edge error keeps its detail: "... (HTTP 503)".
    private func message(for error: Error) -> String {
        EdgeError.message(for: error)
    }
}

extension DestinationStore {
    /// Saves a destination's Edge and its key (step 7), or removes both.
    /// Removing takes `linkDays` with it; `temporaryLink` stays.
    func setEdge(_ edge: EdgeSettings?, key: String?, for destinationID: UUID) {
        guard var config = destinations.first(where: { $0.id == destinationID }) else { return }
        // A new Worker's events start over: the first pull only stores the id.
        if config.edge?.databaseId != edge?.databaseId {
            EdgeEventsStore.forget(destinationID)
            EdgeStatsCache.shared.forget(destinationID: destinationID)
        }
        if let edge, let key {
            try? EdgeKeychain.save(key, for: destinationID)
            config.edge = edge
        } else {
            EdgeKeychain.delete(for: destinationID)
            config.edge = nil
        }
        update(config)
    }

    /// Records the version `info` reported, when it changed.
    func noteEdgeVersion(_ version: String, for destinationID: UUID) {
        guard var config = destinations.first(where: { $0.id == destinationID }), var edge = config.edge, edge.version != version else { return }
        edge.version = version
        config.edge = edge
        update(config)
    }
}
