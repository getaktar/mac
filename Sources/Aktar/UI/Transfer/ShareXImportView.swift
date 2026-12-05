import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Import from ShareX" (docs/sharex-import.md): what ShareX's settings
/// hold, for review. Secret keys ShareX encrypted for Windows are typed in
/// here; nothing runs that the user didn't set (ShareX has no hooks or "Use
/// for"). Saved destinations are tested right away, as the QR import does.
struct ShareXImportView: View {
    let result: ShareXConfigImport.Result
    /// "Import Uploader File" uses the same review.
    var title: LocalizedStringKey = "Import from ShareX"
    var onDone: () -> Void

    @Environment(AppState.self) private var appState
    @State private var rows: [Row] = []
    @State private var step = Step.review
    @State private var isWorking = false
    /// Shorteners waiting for their consent screen, and where they go.
    @State private var pendingShortener: PendingShortener?
    @State private var attached: [UUID: String] = [:]
    /// Custom uploaders the user ticked; none is ticked at first, the
    /// checkbox is the consent (docs/custom-uploaders.md, "Imports").
    @State private var chosenUploaders: Set<UUID> = []
    @State private var savedUploaders: [UUID] = []
    /// What "Import ShareX History" did, or why it couldn't.
    @State private var historyStatus: String?

    private enum Step { case review, imported }

    struct Row: Identifiable {
        var found: ShareXConfigImport.Destination
        var include: Bool
        var secret = ""
        /// SFTP: a passphrase typed for the chosen key.
        var passphrase = ""
        var duplicate: Bool
        var error: String?
        var savedID: UUID?
        var test: ConnectionResult?
        var testError: String?
        var isTesting = false
        var id: UUID { found.id }
    }

    private struct PendingShortener: Identifiable {
        let shortener: ShareXConfigImport.Shortener
        let destination: DestinationConfig
        var id: UUID { shortener.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            Divider()
            Form {
                switch step {
                case .review: reviewSections
                case .imported: importedSections
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                switch step {
                case .review:
                    Button("Cancel") { onDone() }
                    Button("Import") { Task { await importSelected() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isWorking || (!rows.contains { $0.include } && chosenUploaders.isEmpty))
                case .imported:
                    Button("Done") { onDone() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding()
        }
        .frame(width: 520, height: 600)
        .onAppear(perform: makeRows)
        .sheet(item: $pendingShortener) { pending in
            ShareXConsentView(imported: pending.shortener.imported) {
                attach(pending)
                pendingShortener = nil
            } cancel: {
                pendingShortener = nil
            }
        }
    }

    // MARK: - Review

    @ViewBuilder
    private var reviewSections: some View {
        if rows.isEmpty, result.uploaders.isEmpty {
            Section {
                Text("ShareX has no S3, Backblaze B2, SFTP or ownCloud uploaders set up.")
                    .foregroundStyle(.secondary)
            }
        }
        ForEach($rows) { $row in
            Section {
                Toggle(isOn: $row.include) {
                    Text(verbatim: row.found.name).fontWeight(.semibold)
                }
                .disabled(row.duplicate)
                if row.duplicate {
                    Text("Already in Aktar").font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Provider", value: row.found.preset.displayName)
                switch row.found.kind {
                case .s3, .b2:
                    LabeledContent("Bucket", value: row.found.bucket)
                case .sftp:
                    LabeledContent("Folder", value: row.found.bucket.isEmpty ? String(localized: "Login folder") : row.found.bucket)
                case .webdav:
                    EmptyView()
                }
                if row.found.kind == .sftp || row.found.kind == .webdav {
                    LabeledContent(row.found.kind == .sftp ? "Server" : "Server URL", value: row.found.endpoint)
                    LabeledContent("User Name", value: row.found.accessKeyID)
                } else if row.found.kind == .b2, row.found.endpoint.isEmpty {
                    TextField("Endpoint", text: $row.found.endpoint, prompt: Text(verbatim: "https://s3.us-west-004.backblazeb2.com"))
                    Text("Left empty, Aktar asks Backblaze for it with the key below.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    LabeledContent("Endpoint", value: row.found.endpoint)
                }
                TextField("Public Base URL", text: $row.found.publicBaseURL, prompt: Text(row.found.kind == .b2 ? "Found with the key" : "img.example.com"))
                LabeledContent("Object Path", value: row.found.objectPathTemplate)
                if row.found.keyFile != nil {
                    LabeledContent("Private Key") {
                        HStack(spacing: 8) {
                            Text(row.secret.isEmpty ? String(localized: "None") : DestinationFormView.keyDescription(row.secret))
                                .foregroundStyle(.secondary)
                            Button("Choose Key File\u{2026}") {
                                if let text = SSHKeyFilePanel.choose() { row.secret = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                            }
                        }
                    }
                    if row.found.keyPassphrase == nil {
                        SecureField("Key Passphrase", text: $row.passphrase, prompt: Text("Only for an encrypted key."))
                    }
                } else if row.found.secretKey == nil {
                    switch row.found.kind {
                    case .b2: SecureField("Application Key", text: $row.secret)
                    case .s3: SecureField("Secret Access Key", text: $row.secret)
                    case .sftp, .webdav: SecureField("Password", text: $row.secret)
                    }
                    if row.found.secretIsEncrypted {
                        Text(row.found.kind == .s3 || row.found.kind == .b2
                            ? String(localized: "ShareX encrypted this key for Windows. Paste it from your provider, or import on the Windows PC and use Share to Another Device.")
                            : String(localized: "ShareX encrypted this password for Windows. Type it here, or import on the Windows PC and use Share to Another Device."))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(row.found.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = row.error {
                    Label(error, systemImage: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        ForEach(result.uploaders) { uploader in
            Section {
                Toggle(isOn: Binding(
                    get: { chosenUploaders.contains(uploader.id) },
                    set: { if $0 { chosenUploaders.insert(uploader.id) } else { chosenUploaders.remove(uploader.id) } }
                )) {
                    Text(verbatim: uploader.name).fontWeight(.semibold)
                }
                LabeledContent("Provider", value: ProviderPreset.customHTTP.displayName)
                CustomUploaderConsentDetails(uploader: uploader)
                    .font(.callout)
            }
        }
        if !result.shorteners.isEmpty {
            Section {
                ForEach(result.shorteners) { shortener in
                    LabeledContent(shortener.name, value: shortener.imported.host)
                }
            } header: {
                Text("URL Shorteners")
            } footer: {
                Text("After importing, add each one to a destination. You\u{2019}ll see where it sends your links first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !result.skipped.isEmpty {
            Section("Not Imported") {
                ForEach(result.skipped) { item in
                    LabeledContent(item.name) {
                        Text(item.reason).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
            }
        }
    }

    // MARK: - Imported

    @ViewBuilder
    private var importedSections: some View {
        ForEach(rows.filter { $0.savedID != nil }) { row in
            Section {
                Label(String(localized: "\u{201C}\(row.found.name)\u{201D} was added."), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if row.isTesting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Testing\u{2026}").foregroundStyle(.secondary)
                    }
                } else if let error = row.testError {
                    Label(error, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                } else if let test = row.test {
                    Label(
                        test.writable ? String(localized: "Uploads work")
                            : row.found.kind == .sftp || row.found.kind == .webdav ? String(localized: "This account can\u{2019}t upload files")
                            : String(localized: "This key can\u{2019}t upload files"),
                        systemImage: test.writable ? "checkmark.circle" : "xmark.circle.fill"
                    )
                    .foregroundStyle(test.writable ? Color.secondary : Color.red)
                }
            }
        }
        ForEach(result.uploaders.filter { savedUploaders.contains($0.id) }) { uploader in
            Section {
                Label(String(localized: "\u{201C}\(uploader.name)\u{201D} was added."), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Test Connection in its settings uploads a small test file to check it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if savedDestinationIDs.isEmpty == false {
            Section {
                Button("Import ShareX History\u{2026}", action: importHistory)
                if let historyStatus {
                    Text(historyStatus).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("History")
            } footer: {
                Text("Pick ShareX\u{2019}s History.db or History.json (in Documents\\ShareX on the Windows PC) or a backup (.sxb). Uploads to the destinations added here are added to Aktar\u{2019}s history.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if !result.shorteners.isEmpty {
            Section("URL Shorteners") {
                ForEach(result.shorteners) { shortener in
                    HStack {
                        Text(verbatim: shortener.name)
                        Spacer()
                        if let name = attached[shortener.id] {
                            Text(verbatim: name).foregroundStyle(.secondary)
                        } else {
                            Menu("Add to\u{2026}") {
                                ForEach(appState.destinationStore.destinations) { destination in
                                    Button(destination.name) { pendingShortener = PendingShortener(shortener: shortener, destination: destination) }
                                }
                            }
                            .fixedSize()
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func makeRows() {
        guard rows.isEmpty else { return }
        rows = result.destinations.map { found in
            let duplicate = appState.destinationStore.destinations.contains { existing in
                guard existing.bucket == found.bucket,
                      found.endpoint.isEmpty || DestinationTransfer.uploadsToSamePlace(found.config(), as: existing) else { return false }
                return (try? KeychainService.load(for: existing.id).accessKeyId) == found.accessKeyID
            }
            return Row(found: found, include: !duplicate, duplicate: duplicate)
        }
    }

    private func importSelected() async {
        isWorking = true
        defer { isWorking = false }
        // Everything is checked first, so nothing is saved halfway.
        for index in rows.indices where rows[index].include {
            rows[index].error = nil
            let found = rows[index].found
            let secret = found.secretKey ?? rows[index].secret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !secret.isEmpty else {
                switch found.kind {
                case .s3, .b2: rows[index].error = String(localized: "Enter the secret key.")
                case .sftp: rows[index].error = found.keyFile != nil ? String(localized: "Choose the private key.") : String(localized: "Enter the password.")
                case .webdav: rows[index].error = String(localized: "Enter the password.")
                }
                continue
            }
            rows[index].found.secretKey = secret
            if found.kind == .sftp {
                if let problem = SFTPAddress.problem(with: found.endpoint) {
                    rows[index].error = problem
                    continue
                }
                // A key file to pick, or the key itself (ishare's privateKey).
                if found.keyFile != nil || SSHPrivateKey.looksLikeKey(secret) {
                    let passphrase = found.keyPassphrase ?? rows[index].passphrase
                    rows[index].found.keyPassphrase = passphrase.isEmpty ? nil : passphrase
                    do {
                        guard SSHPrivateKey.looksLikeKey(secret) else {
                            throw StorageError.unknown(String(localized: "This file isn\u{2019}t a private key. Pick the key itself (such as id_ed25519), not the .pub file."))
                        }
                        _ = try SSHPrivateKey.parse(secret, passphrase: rows[index].found.keyPassphrase)
                    } catch {
                        rows[index].error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        continue
                    }
                }
            }
            if found.kind == .webdav, let problem = WebDAVBackend.problem(withServerURL: found.endpoint) {
                rows[index].error = problem
                continue
            }
            if rows[index].found.kind == .b2, rows[index].found.endpoint.isEmpty {
                do {
                    rows[index].found = try await ShareXConfigImport.authorizeB2(rows[index].found)
                } catch {
                    rows[index].error = String(localized: "Backblaze didn\u{2019}t accept this key, so the endpoint couldn\u{2019}t be found. Check the key, or enter the endpoint.")
                    continue
                }
            }
            if rows[index].found.endpoint.isEmpty {
                rows[index].error = String(localized: "Enter the endpoint.")
            } else if !PublicURLResolver.isValidBaseURL(rows[index].found.publicBaseURL) {
                rows[index].error = String(localized: "Enter a web address, such as img.example.com or https://img.example.com.")
            }
        }
        guard !rows.contains(where: { $0.include && $0.error != nil }) else { return }

        let store = appState.destinationStore
        for uploader in result.uploaders where chosenUploaders.contains(uploader.id) {
            let config = uploader.config()
            try? KeychainService.save(StorageCredentials(accessKeyId: "", secretAccessKey: uploader.token, sessionToken: nil), for: config.id)
            ExpiryRuleStore.shared.set(config.id, active: false)
            store.add(config)
            savedUploaders.append(uploader.id)
            savedUploaderConfigIDs.append(config.id)
        }
        for index in rows.indices where rows[index].include {
            let config = rows[index].found.config()
            var credentials = StorageCredentials(accessKeyId: rows[index].found.accessKeyID, secretAccessKey: rows[index].found.secretKey ?? "", sessionToken: nil)
            if rows[index].found.kind == .sftp, rows[index].found.keyFile != nil || SSHPrivateKey.looksLikeKey(rows[index].found.secretKey ?? "") {
                credentials.keyPassphrase = rows[index].found.keyPassphrase
            }
            try? KeychainService.save(credentials, for: config.id)
            ExpiryRuleStore.shared.set(config.id, active: false)
            // The first one becomes the default only when there was none.
            store.add(config)
            rows[index].savedID = config.id
            rows[index].isTesting = true
        }
        step = .imported
        for index in rows.indices where rows[index].savedID != nil {
            guard let id = rows[index].savedID, let saved = store.destinations.first(where: { $0.id == id }),
                  let credentials = try? KeychainService.load(for: id) else { continue }
            do {
                rows[index].test = try await StorageBackends.make(config: saved, credentials: credentials).testConnection()
            } catch {
                rows[index].testError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            rows[index].isTesting = false
        }
    }

    /// The destinations this import saved, rows and uploaders.
    private var savedDestinationIDs: [UUID] {
        rows.compactMap(\.savedID) + savedUploaderConfigIDs
    }

    @State private var savedUploaderConfigIDs: [UUID] = []

    private func importHistory() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "db"), UTType(filenameExtension: "sxb")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose ShareX\u{2019}s History.db or History.json, or a ShareX backup (.sxb).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let entries = try ShareXHistory.read(fileAt: url)
            let destinations = appState.destinationStore.destinations.filter { savedDestinationIDs.contains($0.id) }
            let (matches, skipped) = ShareXHistory.match(entries, destinations: destinations)
            let added = appState.repository.importShareXHistory(matches, destinations: destinations)
            historyStatus = String(localized: "\(added) uploads added to the history, \(skipped) from other uploaders left out.")
        } catch {
            historyStatus = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// The shortener the user agreed to, as that destination's Short Links.
    private func attach(_ pending: PendingShortener) {
        var state = ShortLinkFormState(nil)
        state.apply(pending.shortener.imported)
        guard let settings = state.settings(), var credentials = try? KeychainService.load(for: pending.destination.id) else { return }
        var destination = pending.destination
        destination.shortLinks = settings
        credentials.shortLinkToken = state.token.isEmpty ? nil : state.token
        try? KeychainService.save(credentials, for: destination.id)
        appState.destinationStore.update(destination)
        attached[pending.shortener.id] = destination.name
    }

    /// "Import Uploader File": a ShareX .sxcu, an ishare .iscu, PicGo or
    /// PicList data.json, or uPic's uPic_hosts.json.
    static func chooseUploaderFile() -> Result<ShareXConfigImport.Result, Error>? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json] + ["sxcu", "iscu"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a ShareX (.sxcu) or ishare (.iscu) uploader, PicGo or PicList\u{2019}s data.json (in ~/Library/Application Support/PicGo or PicList), or uPic\u{2019}s exported uPic_hosts.json.")
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            for name in ["PicList", "PicGo"] where FileManager.default.fileExists(atPath: support.appendingPathComponent("\(name)/data.json").path) {
                panel.directoryURL = support.appendingPathComponent(name)
                break
            }
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Result { try CustomUploaderImport.read(fileAt: url) }
    }

    /// The file picker: UploadersConfig.json or a .sxb backup.
    static func chooseFile() -> Result<ShareXConfigImport.Result, Error>? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "sxb")].compactMap { $0 }
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose ShareX\u{2019}s UploadersConfig.json (in Documents\\ShareX on the Windows PC) or a ShareX backup (.sxb).")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Result { try ShareXConfigImport.read(fileAt: url) }
    }
}
