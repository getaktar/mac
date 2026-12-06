import AppKit
import SwiftUI

/// Settings > Sync (docs/history-sync.md, "Settings UI").
struct SyncSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var showingTurnOn = false
    @State private var showingChangePassphrase = false
    @State private var confirmingTurnOff = false
    @State private var confirmingReset = false
    @State private var removing: SyncDatabase.Device?
    @State private var alsoChangePassphrase = false
    @State private var passphrase = ""
    @State private var actionError: String?
    @State private var isWorking = false

    static let howItWorks = URL(string: "https://getaktar.com/guides/history-sync/")!

    var body: some View {
        let sync = appState.sync
        SettingsPage(title: "History Sync", subtitle: "Keep your upload history, tags, notes and short links the same on all your devices, through your own storage. Everything is encrypted with a passphrase only you know.") {
            if sync.isEnabled {
                enabledContent(sync)
            } else {
                offContent(sync)
            }
        }
        .sheet(isPresented: $showingTurnOn) {
            SyncTurnOnSheet()
        }
        .sheet(isPresented: $showingChangePassphrase) {
            SyncChangePassphraseSheet()
        }
        .confirmationDialog("Turn off History Sync on this device?", isPresented: $confirmingTurnOff) {
            Button("Turn Off", role: .destructive) {
                Task { await sync.turnOff() }
            }
        } message: {
            Text("Your history stays here and on your other devices.")
        }
        .confirmationDialog(Text("Delete History Sync data from \(sync.syncDestinationName)?"), isPresented: $confirmingReset) {
            Button("Delete Sync Data", role: .destructive) {
                Task {
                    do {
                        try await sync.reset()
                    } catch {
                        actionError = SyncService.message(for: error, destination: sync.syncDestinationName)
                    }
                }
            }
        } message: {
            Text("Sync stops on all your devices. History on each device is kept.")
        }
        .sheet(item: $removing) { device in
            removeSheet(device)
        }
    }

    // MARK: - Off

    @ViewBuilder
    private func offContent(_ sync: SyncService) -> some View {
        if let problem = sync.problem, problem == .reset || isRemoved(problem) {
            Label(SyncService.text(for: problem), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        SettingsSection(title: "Privacy") {
            Text("History Sync keeps your upload history the same on your devices. It stores encrypted files in a folder named .aktar/sync in the storage you choose; nothing goes to Aktar or anyone else. They\u{2019}re encrypted on your device with a key made from your passphrase, which never leaves your devices. They contain your history: file names, links, notes, tags, collections, short links, and the keys of encrypted links (text found in images stays on each device). Your storage provider can see how many sync files there are, their sizes and when they change, but not what\u{2019}s in them. If your storage is public, anyone who finds the folder can download the encrypted files; without your passphrase they can\u{2019}t read them, so choose a long one. Aktar can\u{2019}t recover a forgotten passphrase: set a new one by resetting sync.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Link("How it works", destination: Self.howItWorks)
                .font(.callout)
        }
        HStack {
            Button("Turn On\u{2026}") {
                sync.clearNotices()
                showingTurnOn = true
            }
            .disabled(appState.destinationStore.destinations.allSatisfy { !$0.canHoldSync })
            if appState.destinationStore.destinations.allSatisfy({ !$0.canHoldSync }) {
                Text("Add an S3, WebDAV, SFTP, FTP or folder destination first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func isRemoved(_ problem: SyncService.Problem) -> Bool {
        if case .removed = problem { return true }
        return false
    }

    // MARK: - On

    @ViewBuilder
    private func enabledContent(_ sync: SyncService) -> some View {
        SettingsSection(title: "Status") {
            SettingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        if sync.isRunning { ProgressView().controlSize(.small) }
                        Image(systemName: sync.problem == nil ? "checkmark.circle" : "exclamationmark.triangle.fill")
                            .foregroundStyle(sync.problem == nil ? Color.secondary : Color.orange)
                            .opacity(sync.isRunning ? 0 : 1)
                        Text(sync.statusText)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Sync Now") { sync.syncNow() }
                            .disabled(sync.isRunning)
                    }
                    ForEach(sync.notices, id: \.self) { notice in
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if needsPassphrase(sync.problem) {
                        HStack {
                            SecureField("Passphrase", text: $passphrase)
                                .textFieldStyle(.roundedBorder)
                            Button("Enter Passphrase") { enterPassphrase(sync) }
                                .disabled(passphrase.isEmpty || isWorking)
                        }
                    }
                    if let actionError {
                        Text(actionError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }
        }

        SettingsSection(title: "Sync destination") {
            HStack {
                Text(sync.syncDestination?.name ?? String(localized: "Removed"))
                Spacer()
                Button("Change\u{2026}") {
                    Task {
                        await sync.turnOff()
                        showingTurnOn = true
                    }
                }
            }
        }

        SettingsSection(title: "Devices") {
            SettingsCard {
                let devices = orderedDevices(sync)
                ForEach(Array(devices.enumerated()), id: \.element.id) { index, device in
                    if index > 0 { SettingsCardDivider() }
                    deviceRow(device, isThisMac: device.id == sync.thisDeviceID)
                }
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("Change Passphrase\u{2026}") { showingChangePassphrase = true }
                Button("Turn Off\u{2026}") { confirmingTurnOff = true }
            }
            Button("Delete Sync Data\u{2026}", role: .destructive) { confirmingReset = true }
                .foregroundStyle(.red)
        }
        .disabled(sync.isRunning)
    }

    private func needsPassphrase(_ problem: SyncService.Problem?) -> Bool {
        switch problem {
        case .passphraseChanged?, .noKey?: return true
        default: return false
        }
    }

    private func enterPassphrase(_ sync: SyncService) {
        isWorking = true
        actionError = nil
        let entered = passphrase
        Task {
            defer { isWorking = false }
            do {
                try await sync.enterPassphrase(entered)
                passphrase = ""
            } catch {
                actionError = SyncService.message(for: error, destination: sync.syncDestinationName)
            }
        }
    }

    /// This Mac first.
    private func orderedDevices(_ sync: SyncService) -> [SyncDatabase.Device] {
        let info = SyncService.deviceInfo()
        let me = SyncDatabase.Device(id: sync.thisDeviceID ?? "", name: info.name, platform: "macos", app: info.app,
                                     lastSeen: sync.lastSyncAt, left: false, removed: false, infoAt: nil)
        return [me] + sync.devices.filter { $0.id != sync.thisDeviceID }
    }

    private func deviceRow(_ device: SyncDatabase.Device, isThisMac: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: Self.symbol(for: device.platform))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(isThisMac ? String(localized: "This Mac") : (device.name.isEmpty ? String(localized: "Another device") : device.name))
                Text(verbatim: detail(device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !isThisMac {
                Menu {
                    Button("Remove\u{2026}", role: .destructive) {
                        alsoChangePassphrase = false
                        removing = device
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 20)
            }
        }
        .padding(12)
    }

    private func detail(_ device: SyncDatabase.Device) -> String {
        var parts: [String] = []
        if !device.app.isEmpty { parts.append("Aktar \(device.app)") }
        if device.left { parts.append(String(localized: "Turned off")) }
        if let lastSeen = device.lastSeen {
            parts.append(String(localized: "Last seen \(lastSeen.formatted(.relative(presentation: .named)))"))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    static func symbol(for platform: String) -> String {
        switch platform {
        case "macos": "laptopcomputer"
        case "windows", "linux": "pc"
        case "ios": "iphone"
        case "android": "candybarphone"
        default: "questionmark.circle"
        }
    }

    private func removeSheet(_ device: SyncDatabase.Device) -> some View {
        let name = device.name.isEmpty ? String(localized: "this device") : device.name
        return VStack(alignment: .leading, spacing: 14) {
            Text("Remove \(name) from History Sync?")
                .font(.headline)
            Text("Its synced history stays on your other devices. If the device is lost or not yours any more, also change the passphrase: otherwise it can still read sync data.")
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Also change the passphrase", isOn: $alsoChangePassphrase)
            HStack {
                Spacer()
                Button("Cancel") { removing = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Remove", role: .destructive) {
                    appState.sync.removeDevice(device.id)
                    let change = alsoChangePassphrase
                    removing = nil
                    if change { showingChangePassphrase = true }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Turn On (docs/history-sync.md, "Turn On"): pick the destination, probe
/// it, then Start (no sync there yet) or Join.
struct SyncTurnOnSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    private enum Step {
        case pick
        case start(DestinationConfig)
        case join(DestinationConfig)
    }

    @State private var step = Step.pick
    @State private var destinationID: UUID?
    @State private var passphrase = ""
    @State private var confirmation = ""
    @State private var isWorking = false
    @State private var progress: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch step {
            case .pick: pick
            case .start(let destination): start(destination)
            case .join(let destination): join(destination)
            }
            if let progress, isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(progress).foregroundStyle(.secondary)
                }
            }
            if let error {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            destinationID = destinationID ?? appState.destinationStore.destinations.first(where: \.canHoldSync)?.id
        }
    }

    private var pick: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Turn On History Sync")
                .font(.headline)
            Text("Pick the destination whose storage holds the sync data. Your other devices use the same storage.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Sync destination", selection: $destinationID) {
                ForEach(appState.destinationStore.destinations) { destination in
                    if let reason = destination.syncIneligibleReason {
                        Text(verbatim: "\(destination.name) (\(reason))")
                            .tag(Optional(destination.id))
                            .selectionDisabled(true)
                    } else {
                        Text(verbatim: destination.name).tag(Optional(destination.id))
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Continue") { prepare() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil || isWorking)
            }
        }
    }

    private var selected: DestinationConfig? {
        appState.destinationStore.destinations.first { $0.id == destinationID && $0.canHoldSync }
    }

    private func prepare() {
        guard let destination = selected else { return }
        isWorking = true
        progress = String(localized: "Checking \(destination.name)\u{2026}")
        error = nil
        Task {
            defer { isWorking = false }
            do {
                let header = try await appState.sync.prepare(destination: destination)
                step = header == nil ? .start(destination) : .join(destination)
            } catch {
                self.error = SyncService.message(for: error, destination: destination.name)
            }
        }
    }

    private func start(_ destination: DestinationConfig) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Start History Sync in \(destination.name)")
                .font(.headline)
            HStack {
                SecureField("Passphrase", text: $passphrase)
                    .textFieldStyle(.roundedBorder)
                Button("Suggest") {
                    let suggestion = SyncCrypto.suggestPassphrase()
                    passphrase = suggestion
                    confirmation = suggestion
                }
            }
            if !passphrase.isEmpty, passphrase == confirmation, passphrase.count >= 20, passphrase.contains("-") {
                Text(verbatim: passphrase)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
            SecureField("Passphrase again", text: $confirmation)
                .textFieldStyle(.roundedBorder)
            Text("Write it down. Aktar can\u{2019}t recover it; you\u{2019}ll need it on your other devices.")
                .font(.callout)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            if !passphrase.isEmpty, !SyncCrypto.isLongEnough(passphrase) {
                Text("Use at least \(SyncCrypto.minPassphraseLength) characters.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !confirmation.isEmpty, passphrase != confirmation {
                Text("The passphrases don\u{2019}t match.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Back") { step = .pick }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start") { turnOn(destination, creating: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || !SyncCrypto.isLongEnough(passphrase) || passphrase != confirmation)
            }
        }
    }

    private func join(_ destination: DestinationConfig) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Join the History Sync in \(destination.name)")
                .font(.headline)
            Text("Enter the passphrase you set on your other device.")
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Passphrase", text: $passphrase)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Back") { step = .pick }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Join") { turnOn(destination, creating: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || passphrase.isEmpty)
            }
        }
    }

    private func turnOn(_ destination: DestinationConfig, creating: Bool) {
        isWorking = true
        error = nil
        progress = String(localized: "Checking passphrase\u{2026}")
        let entered = passphrase
        let sync = appState.sync
        Task {
            defer { isWorking = false }
            do {
                try await sync.turnOn(destination: destination, passphrase: entered, creating: creating)
                passphrase = ""
                confirmation = ""
                dismiss()
            } catch SyncFailure.groupExists {
                // Another device made it first: join that one.
                step = .join(destination)
                error = SyncService.message(for: SyncFailure.groupExists, destination: destination.name)
            } catch {
                self.error = SyncService.message(for: error, destination: destination.name)
            }
        }
    }
}

/// Change Passphrase: the current one is asked for (not taken from the
/// stored key), then the new one twice.
struct SyncChangePassphraseSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""
    @State private var isWorking = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Change the Sync Passphrase")
                .font(.headline)
            SecureField("Current passphrase", text: $current)
                .textFieldStyle(.roundedBorder)
            HStack {
                SecureField("New passphrase", text: $new)
                    .textFieldStyle(.roundedBorder)
                Button("Suggest") {
                    let suggestion = SyncCrypto.suggestPassphrase()
                    new = suggestion
                    confirmation = suggestion
                }
            }
            if !new.isEmpty, new == confirmation, new.count >= 20, new.contains("-") {
                Text(verbatim: new)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
            SecureField("New passphrase again", text: $confirmation)
                .textFieldStyle(.roundedBorder)
            Text("Your other devices ask for the new passphrase on their next sync.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking passphrase\u{2026}").foregroundStyle(.secondary)
                }
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Change Passphrase") { change() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || current.isEmpty || !SyncCrypto.isLongEnough(new) || new != confirmation)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func change() {
        isWorking = true
        error = nil
        let sync = appState.sync
        let (current, new) = (current, new)
        Task {
            defer { isWorking = false }
            do {
                try await sync.changePassphrase(current: current, new: new)
                dismiss()
            } catch {
                self.error = SyncService.message(for: error, destination: sync.syncDestinationName)
            }
        }
    }
}

/// The Library toolbar's sync status: an icon with the status as its
/// tooltip, and a popover with the status and Sync Now.
struct SyncStatusButton: View {
    @Environment(AppState.self) private var appState
    @State private var showing = false

    var body: some View {
        let sync = appState.sync
        if sync.isEnabled {
            Button {
                showing.toggle()
            } label: {
                Image(systemName: sync.hasWarning ? "exclamationmark.arrow.triangle.2.circlepath" : "arrow.triangle.2.circlepath")
                    .symbolEffect(.pulse, isActive: sync.isRunning)
            }
            .help(sync.statusText)
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("History Sync").font(.headline)
                    Text(sync.statusText)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(sync.notices, id: \.self) { notice in
                        Text(notice).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Settings\u{2026}") {
                            showing = false
                            appState.openSettings(tab: SettingsTab.sync.rawValue)
                        }
                        Spacer()
                        Button("Sync Now") { sync.syncNow() }
                            .disabled(sync.isRunning)
                    }
                }
                .padding(14)
                .frame(width: 280)
            }
        }
    }
}
