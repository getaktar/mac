import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings > Integrations > API Tokens (docs/api-tokens.md, "Settings UI"):
/// the Default token and one named token per client, each with its access
/// level and last use, plus the access log.
struct APITokensSection: View {
    @Bindable var service: LocalAPIService
    @State private var isDefaultVisible = false
    @State private var didCopyDefault = false
    @State private var showingNewToken = false
    @State private var showingLog = false
    @State private var revoking: APITokenInfo?

    var body: some View {
        SettingsSection(title: "API Tokens") {
            SettingsCard {
                ForEach(Array(service.tokenList.enumerated()), id: \.element.id) { index, info in
                    if index > 0 { SettingsCardDivider() }
                    row(info)
                }
                SettingsCardDivider()
                HStack {
                    Button("New Token\u{2026}") { showingNewToken = true }
                    Spacer()
                    Button("Access Log\u{2026}") { showingLog = true }
                }
                .padding(12)
                SettingsCardDivider()
                SettingsToggleRow(
                    title: "Keep an Access Log",
                    subtitle: "Note which token made each request, without file names or searches. Turning it off deletes the log.",
                    isOn: $service.keepsAccessLog
                )
            }
            Text("Older plugins and the Raycast extension may only work with the Default token. Update them to use a token of their own.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $showingNewToken) {
            NewAPITokenSheet(service: service)
        }
        .sheet(isPresented: $showingLog) {
            AccessLogView(service: service)
        }
        .confirmationDialog(
            Text("Revoke \u{201C}\(revoking?.name ?? "")\u{201D}?"),
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            presenting: revoking
        ) { info in
            Button("Revoke", role: .destructive) { service.revokeToken(id: info.id) }
        } message: { _ in
            Text("Apps that use this token can\u{2019}t reach Aktar any more.")
        }
    }

    private func row(_ info: APITokenInfo) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: info.name)
                    Text(verbatim: String(info.id.prefix(8)))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(Self.details(info))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if info.isDefault {
                defaultControls
            } else {
                Button("Revoke") { revoking = info }
            }
        }
        .padding(12)
    }

    static func accessLabel(_ access: APIToken.Access) -> String {
        switch access {
        case .full: return String(localized: "Full access")
        case .read: return String(localized: "Read only")
        }
    }

    private static func details(_ info: APITokenInfo) -> String {
        let lastUsed = info.lastUsedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? String(localized: "Never")
        var parts = [accessLabel(info.access)]
        if let created = info.createdAt {
            parts.append(String(localized: "Created \(created.formatted(date: .abbreviated, time: .omitted))"))
        }
        parts.append(String(localized: "Last used \(lastUsed)"))
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The Default token can still be shown and copied, for pasting into a
    /// client's preferences by hand as before.
    private var defaultControls: some View {
        HStack {
            Group {
                if isDefaultVisible {
                    Text(verbatim: service.token.isEmpty ? "-" : service.token)
                        .textSelection(.enabled)
                } else {
                    Text(verbatim: String(repeating: "\u{2022}", count: 12))
                }
            }
            .font(.system(.caption, design: .monospaced))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 140, alignment: .trailing)
            Button {
                isDefaultVisible.toggle()
            } label: {
                Image(systemName: isDefaultVisible ? "eye.slash" : "eye")
            }
            .buttonStyle(.borderless)
            .help(isDefaultVisible ? "Hide token" : "Show token")
            Button(didCopyDefault ? "Copied" : "Copy") {
                ClipboardService.copySecret(service.token)
                didCopyDefault = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    didCopyDefault = false
                }
            }
            .disabled(service.token.isEmpty)
            Button("Regenerate") { service.regenerateToken() }
                .help("Create a new token. Anything already connected will have to connect again.")
        }
    }
}

/// Asks for a name and an access level, then shows the new token once.
struct NewAPITokenSheet: View {
    let service: LocalAPIService
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var access = APIToken.Access.full
    @State private var created: String?
    @State private var error: String?
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Token")
                .font(.headline)
            if let created {
                Text("Copy the token now. Aktar won\u{2019}t show it again.")
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: created)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                HStack {
                    Spacer()
                    Button(didCopy ? "Copied" : "Copy") {
                        ClipboardService.copySecret(created)
                        didCopy = true
                    }
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                TextField("Name", text: $name, prompt: Text("Raycast, VS Code\u{2026}"))
                    .textFieldStyle(.roundedBorder)
                Picker("Access", selection: $access) {
                    Text(APITokensSection.accessLabel(.full)).tag(APIToken.Access.full)
                    Text(APITokensSection.accessLabel(.read)).tag(APIToken.Access.read)
                }
                .pickerStyle(.radioGroup)
                Text(access == .full
                     ? "Can upload, delete and change files, like the Default token."
                     : "Can only list and look: uploads, destinations, buckets and thumbnails.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Create") { create() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func create() {
        do {
            created = try service.createToken(name: name, access: access)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The latest 200 requests, newest first, with a filter by client.
struct AccessLogView: View {
    let service: LocalAPIService
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [AccessLogEntry] = []
    /// A token id, or nil for every client.
    @State private var filter: String?
    @State private var confirmingClear = false

    private static let unknownClient = "-"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Access Log")
                    .font(.headline)
                Spacer()
                Picker("Client", selection: $filter) {
                    Text("All Clients").tag(String?.none)
                    ForEach(clients, id: \.id) { client in
                        Text(verbatim: client.name).tag(Optional(client.id))
                    }
                }
                .frame(width: 220)
            }
            if !service.keepsAccessLog {
                Text("The access log is off.")
                    .foregroundStyle(.secondary)
            }
            Table(shown) {
                TableColumn("Time") { entry in
                    Text(entry.at.formatted(date: .abbreviated, time: .standard))
                }
                .width(min: 130, ideal: 150)
                TableColumn("Client") { entry in
                    Text(verbatim: entry.client ?? Self.unknownClient)
                        .foregroundStyle(entry.client == nil ? .secondary : .primary)
                }
                .width(min: 80, ideal: 110)
                TableColumn("Request") { entry in
                    Text(verbatim: "\(entry.method) \(entry.path)")
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                TableColumn("Status") { entry in
                    Text(verbatim: String(entry.status))
                        .foregroundStyle(entry.status >= 400 ? .red : .primary)
                }
                .width(min: 50, ideal: 60)
            }
            .frame(minHeight: 300)
            HStack {
                Button("Export\u{2026}") { export() }
                    .disabled(entries.isEmpty)
                Button("Clear") { confirmingClear = true }
                    .disabled(entries.isEmpty)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
        .onAppear(perform: reload)
        .confirmationDialog("Clear the access log?", isPresented: $confirmingClear) {
            Button("Clear", role: .destructive) {
                service.accessLog.clear()
                reload()
            }
        }
    }

    private var shown: [AccessLogEntry] {
        guard let filter else { return entries }
        return entries.filter { $0.tokenId == filter }
    }

    /// The clients in the log, by token id, named as they were when they
    /// made the request.
    private var clients: [(id: String, name: String)] {
        var seen: [String: String] = [:]
        for entry in entries {
            guard let id = entry.tokenId, seen[id] == nil else { continue }
            seen[id] = entry.client ?? id
        }
        return seen.map { (id: $0.key, name: $0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func reload() {
        entries = service.accessLog.latest(200)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "access-log.jsonl"
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? service.accessLog.contents().write(to: url, options: .atomic)
    }
}
