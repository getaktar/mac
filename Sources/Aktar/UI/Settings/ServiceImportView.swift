import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Import from Another Service (docs/aktar-edge.md, N4), in the Edge
/// sheets' layout: the service with its address and API token (or
/// XBackBone's export folder) and the destination, then the import with
/// its progress and Cancel, then the summary with Export Redirect Map and,
/// with Edge in route mode on the target, Add <old host> to Edge. The
/// import runs in `ServiceImportService`, so closing the sheet doesn't stop it.
struct ServiceImportView: View {
    let onClose: () -> Void

    @Environment(AppState.self) private var appState

    @State private var service: ImportService = .zipline
    @State private var address = ""
    @State private var token = ""
    @State private var folder: URL?
    @State private var folderError: String?
    @State private var targetID: UUID?
    @State private var showsResult = false
    @State private var addingHost: AddHost?
    @State private var exportError: String?

    private struct AddHost: Identifiable {
        let host: String
        let destination: DestinationConfig
        var id: String { host }
    }

    private var importer: ServiceImportService { ServiceImportService.shared }
    private var store: DestinationStore { appState.destinationStore }
    private var targets: [DestinationConfig] { ServiceImportService.targets(store.destinations) }
    private var base: String? { EdgeImport.normalizeBase(address) }
    private var target: DestinationConfig? {
        let id = outcome?.targetID ?? targetID
        return id.flatMap { id in store.destinations.first { $0.id == id } }
    }

    private var outcome: ServiceImportService.Outcome? {
        if case .finished(let outcome) = importer.run { return outcome }
        return nil
    }

    private enum Step {
        case setup, importing, done
    }

    private var step: Step {
        switch importer.run {
        case .idle: .setup
        case .finished(let outcome): outcome.isComplete || showsResult ? .done : .importing
        default: .importing
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form { content }
                .formStyle(.grouped)
            Divider()
            buttons
                .padding()
        }
        .frame(width: 520, height: 580)
        .onAppear {
            if targetID == nil {
                targetID = (targets.first { $0.isDefault } ?? targets.first)?.id
            }
        }
        .onDisappear { importer.dismissResult() }
        .sheet(item: $addingHost) { item in
            EdgeSetupView(mode: .addHost(item.host), destination: item.destination)
        }
        .alert("Couldn\u{2019}t Save the Redirect Map", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .setup: setupForm
        case .importing: importingForm
        case .done: doneForm
        }
    }

    // MARK: - Setup

    @ViewBuilder
    private var setupForm: some View {
        Section {
            Text("Aktar downloads every file from the service and uploads it to the destination you pick, with its name and date. Old links can be sent to Aktar Edge or saved as a redirect map.")
                .fixedSize(horizontal: false, vertical: true)
        }

        Section {
            Picker("Service", selection: $service) {
                ForEach(ImportService.allCases) { service in
                    Text(verbatim: service.name).tag(service)
                }
            }
            TextField("Address", text: $address, prompt: Text(verbatim: "https://files.example.com"))
            if service == .xbackbone {
                LabeledContent("Folder") {
                    HStack {
                        if let folder {
                            Text(verbatim: folder.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Button("Choose Folder\u{2026}", action: chooseFolder)
                    }
                }
                if let folderError {
                    Label(folderError, systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                SecureField("API Token", text: $token, prompt: Text("Paste the token here"))
            }
            if !address.trimmingCharacters(in: .whitespaces).isEmpty, base == nil {
                Label("Enter the service\u{2019}s address, like https://files.example.com.", systemImage: "xmark.circle.fill")
                    .foregroundStyle(.red)
            } else if let base, service != .xbackbone, EdgeImport.isCleartext(base) {
                Label("Files and the token go over the network unencrypted.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
        } footer: {
            Text(service == .xbackbone
                ? LocalizedStringKey("Pick XBackBone\u{2019}s folder: the one with storage and resources/database/xbackbone.db in it. The address is the one its links used.")
                : LocalizedStringKey("The token is used for this import only and isn\u{2019}t stored."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        Section {
            if targets.isEmpty {
                Text("Add the destination the files should go to first.")
                    .foregroundStyle(.secondary)
            }
            ForEach(targets) { destination in
                targetRow(destination)
            }
        } header: {
            Text("Destination")
        }

        if let base, let targetID, importer.hasUnfinished(service: service, base: base, targetID: targetID) {
            Section {
                Label("An earlier import from this address stopped before it was done. Files already imported are skipped.", systemImage: "arrow.clockwise.circle")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func targetRow(_ destination: DestinationConfig) -> some View {
        Button {
            targetID = destination.id
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: targetID == destination.id ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(targetID == destination.id ? AktarColor.signal : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: destination.name)
                    Text(verbatim: destination.edge != nil ? "Aktar Edge \u{00B7} " + destination.storageLocation : destination.storageLocation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(targetID == destination.id ? .isSelected : [])
    }

    private var canImport: Bool {
        guard base != nil, targetID != nil, !importer.isRunning else { return false }
        return service == .xbackbone ? folder != nil : !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let database = url.appendingPathComponent(EdgeImport.xbackboneDatabase)
        if FileManager.default.fileExists(atPath: database.path) {
            folder = url
            folderError = nil
        } else {
            folder = nil
            folderError = EdgeImport.XBackBoneError.notExport.message
        }
    }

    private func startImport() {
        guard canImport, let base, let targetID else { return }
        showsResult = false
        importer.start(service: service, base: base, token: token.trimmingCharacters(in: .whitespacesAndNewlines),
                       folder: service == .xbackbone ? folder : nil, targetID: targetID, appState: appState)
    }

    // MARK: - Importing

    @ViewBuilder
    private var importingForm: some View {
        Section {
            switch importer.run {
            case .idle:
                progressRow(EdgeMove.listingText(0), fraction: nil)
            case .listing(let count):
                progressRow(EdgeMove.listingText(count), fraction: nil)
            case .importing(let progress):
                progressRow(EdgeImport.progressText(progress), fraction: fraction(progress))
            case .edge:
                progressRow(String(localized: "Sending the old links to Aktar Edge\u{2026}"), fraction: nil)
            case .finished(let outcome):
                if outcome.result.cancelled {
                    Label("The import was stopped. Import again with the same address: files already imported are skipped.", systemImage: "pause.circle.fill")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                progressRow(EdgeImport.progressText(outcome.result.progress), fraction: fraction(outcome.result.progress))
                ForEach(outcome.result.failures.prefix(5), id: \.sourceId) { failure in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: failure.fileName)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: failure.message)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                if case .failed(let message, _) = outcome.edge {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            if let target {
                Text(verbatim: EdgeImport.progressHeading(target: target.name, running: importer.isRunning, stopped: stopped))
            }
        } footer: {
            // Only while it runs: an import that failed (before any file,
            // or stopped) isn't one to keep Aktar open for.
            if importer.isRunning {
                Text("Keep Aktar open while the files are imported. If it stops, import again with the same address: files already imported are skipped.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Cancelled, or ended by an error.
    private var stopped: Bool {
        switch importer.run {
        case .failed: true
        case .finished(let outcome): outcome.result.cancelled
        default: false
        }
    }

    private func fraction(_ progress: EdgeImport.Progress) -> Double {
        progress.total == 0 ? 1 : Double(progress.imported + progress.failed) / Double(progress.total)
    }

    private func progressRow(_ text: String, fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(verbatim: text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    // MARK: - Done

    @ViewBuilder
    private var doneForm: some View {
        if let outcome {
            Section {
                Label(EdgeImport.summaryText(outcome.result.progress, shortLinks: EdgeImport.hasShortLinks(outcome.service) ? outcome.shortLinks : nil),
                      systemImage: outcome.result.progress.failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(outcome.result.progress.failed == 0 ? .green : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                if outcome.skippedShortLinks > 0 {
                    Text("\(outcome.skippedShortLinks) short links aren\u{2019}t https addresses and were skipped.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .sent = outcome.edge, let target {
                    LabeledContent("Aktar Edge") { Text(verbatim: target.name) }
                }
            }

            // The old hosts with the note to point them at Cloudflare only
            // when the old links went to the target's Edge; the map below
            // is the way without it.
            if case .sent = outcome.edge, target?.edge != nil, !outcome.hosts.isEmpty {
                Section {
                    ForEach(outcome.hosts, id: \.self) { host in
                        LabeledContent("Old links") {
                            HStack {
                                Text(verbatim: host)
                                    .font(AktarFont.Sheet.mono)
                                    .textSelection(.enabled)
                                if case .sent(route: true) = outcome.edge, let target, target.edge?.mode == .route {
                                    Button("Add \(host) to Edge\u{2026}") { addingHost = AddHost(host: host, destination: target) }
                                }
                            }
                        }
                    }
                } footer: {
                    Text(verbatim: outcome.hosts.map(EdgeImport.pointHostNote).joined(separator: "\n"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !outcome.entries.isEmpty {
                Section {
                    Menu("Export Redirect Map\u{2026}") {
                        ForEach(EdgeImport.MapFormat.allCases) { format in
                            Button(format.title) { export(outcome.entries, format: format) }
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private func export(_ entries: [EdgeImport.RedirectEntry], format: EdgeImport.MapFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = format.fileName
        panel.allowedContentTypes = format.savePanelTypes
        panel.allowsOtherFileTypes = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(EdgeImport.redirectMap(entries, format: format).utf8).write(to: url, options: .atomic)
        } catch {
            exportError = error.localizedDescription
        }
    }

    // MARK: - Buttons

    @ViewBuilder
    private var buttons: some View {
        HStack {
            if importer.isRunning {
                ProgressView().controlSize(.small)
            }
            Spacer()
            switch step {
            case .setup:
                Button("Cancel", action: onClose)
                Button("Import", action: startImport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canImport)
            case .importing:
                if importer.isRunning {
                    Button("Cancel") { importer.cancel() }
                    Button("Close", action: onClose)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Back") { importer.dismissResult() }
                    if let outcome, !outcome.result.cancelled {
                        Button("Continue") { showsResult = true }
                    }
                    Button("Try Again", action: startImport)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canImport)
                }
            case .done:
                Button("Done") {
                    token = ""
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Layout

    private var stepIndex: Int {
        switch step {
        case .setup: 0
        case .importing: 1
        case .done: 2
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down.on.square")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(red: 0.66, green: 0.29, blue: 0.0))
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.50, blue: 0.13).opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Import from Another Service").font(AktarFont.Sheet.title)
                    Text(verbatim: [service.name, target?.name].compactMap { $0 }.joined(separator: " \u{00B7} "))
                        .font(AktarFont.Sheet.small)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            SetupStepper(titles: [String(localized: "Service"), String(localized: "Import"), String(localized: "Done")], current: stepIndex)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
    }
}
