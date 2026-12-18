import AppKit
import SwiftUI

// Download limits (E2) and long private links (E3) of docs/aktar-edge.md:
// the Downloads and date prompts, the menu items and the Edge links in an
// upload's details.

/// The Downloads choice: 1 to 100, 1 shown as "One-time link".
@MainActor
enum EdgeLimitPrompt {
    enum Purpose {
        /// Upload with a Download Limit, to this destination.
        case upload(destination: String)
        /// Limited Link… for an upload in the Library.
        case limitedLink
    }

    static func ask(_ purpose: Purpose) -> Int? {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        switch purpose {
        case .upload(let destination):
            alert.messageText = String(localized: "Upload with a Download Limit")
            alert.informativeText = String(localized: "Each file gets its own link, which stops working after this many downloads. The file is then deleted. Uploads to \(destination).")
            alert.addButton(withTitle: String(localized: "Choose\u{2026}"))
        case .limitedLink:
            alert.messageText = String(localized: "Limited Link")
            alert.informativeText = String(localized: "The file\u{2019}s own link keeps working. For a file only the recipient should get, use Upload with a Download Limit.")
            alert.addButton(withTitle: String(localized: "Copy Link"))
        }
        alert.addButton(withTitle: String(localized: "Cancel"))

        let model = Model()
        alert.accessoryView = model.view
        alert.window.initialFirstResponder = model.field
        alert.layout()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        model.commit()
        return model.value
    }

    /// "One-time link" for 1, else "N downloads".
    static func label(_ downloads: Int) -> String {
        downloads == 1 ? String(localized: "One-time link") : String(localized: "\(downloads) downloads")
    }

    @MainActor
    private final class Model: NSObject, NSTextFieldDelegate {
        var value = 1
        let field = NSTextField(string: "1")
        let stepper = NSStepper()
        let caption = NSTextField(labelWithString: EdgeLimitPrompt.label(1))
        lazy var view: NSView = makeView()

        private func makeView() -> NSView {
            let title = NSTextField(labelWithString: String(localized: "Downloads"))
            field.alignment = .right
            field.delegate = self
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 56).isActive = true
            let formatter = NumberFormatter()
            formatter.minimum = NSNumber(value: EdgeLimits.downloads.lowerBound)
            formatter.maximum = NSNumber(value: EdgeLimits.downloads.upperBound)
            formatter.allowsFloats = false
            field.formatter = formatter
            stepper.minValue = Double(EdgeLimits.downloads.lowerBound)
            stepper.maxValue = Double(EdgeLimits.downloads.upperBound)
            stepper.increment = 1
            stepper.valueWraps = false
            stepper.integerValue = 1
            stepper.target = self
            stepper.action = #selector(stepped)
            caption.textColor = .secondaryLabelColor
            let row = NSStackView(views: [title, field, stepper, caption])
            row.orientation = .horizontal
            row.spacing = 6
            row.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
            return row
        }

        @objc private func stepped() {
            set(stepper.integerValue)
        }

        func controlTextDidChange(_ notification: Notification) {
            if let typed = EdgeLimits.downloads(from: field.stringValue) { set(typed, updateField: false) }
        }

        func commit() {
            set(EdgeLimits.downloads(from: field.stringValue) ?? value)
        }

        private func set(_ newValue: Int, updateField: Bool = true) {
            value = min(max(newValue, EdgeLimits.downloads.lowerBound), EdgeLimits.downloads.upperBound)
            stepper.integerValue = value
            if updateField { field.stringValue = String(value) }
            caption.stringValue = EdgeLimitPrompt.label(value)
        }
    }
}

/// The actions behind the menus, with their errors shown.
@MainActor
enum EdgeLinkActions {
    /// Upload with a Download Limit…: files, then Downloads, then up.
    static func uploadWithLimit(appState: AppState) {
        guard let destination = appState.uploadManager.edgeLimitDestination else {
            show(EdgeLinkMaker.MakerError.noEdge)
            return
        }
        guard let downloads = EdgeLimitPrompt.ask(.upload(destination: destination.name)) else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let inputs = panel.urls.map { UploadInput(fileURL: $0, originalFilename: $0.lastPathComponent, source: .filePicker) }
        do {
            try appState.uploadManager.uploadWithDownloadLimit(inputs, max: downloads, to: destination)
        } catch {
            show(error)
        }
    }

    /// Limited Link… for an upload: Downloads, then the copy, then the link.
    static func limitedLink(for record: UploadRecord, appState: AppState) {
        guard let downloads = EdgeLimitPrompt.ask(.limitedLink) else { return }
        Task {
            do {
                let entry = try await appState.uploadManager.limitedLink(for: record, max: downloads)
                ClipboardService.copy(entry.url)
            } catch {
                show(error)
            }
        }
    }

    static func show(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Whether an upload can get Edge links: its destination has Edge here
    /// and the file can be opened on its own.
    static func canMakeLinks(for record: UploadRecord, appState: AppState) -> Bool {
        guard !record.isEncrypted, let destination = appState.destinationStore.destination(for: record) else { return false }
        return destination.edge != nil
    }

    /// Whether "Limited Link…" is offered for `record`: not for a limited
    /// upload itself (an `aktar-limited/` key), since a limited copy of a
    /// limited file makes no sense.
    static func canMakeLimitedLink(for record: UploadRecord, appState: AppState) -> Bool {
        !record.isEdgeLimited && canMakeLinks(for: record, appState: appState)
    }
}

/// "Limited Link…" in an upload's menus, on a destination with Edge.
struct RecordLimitedLinkMenuItem: View {
    let record: UploadRecord
    @Environment(AppState.self) private var appState

    var body: some View {
        if EdgeLinkActions.canMakeLimitedLink(for: record, appState: appState) {
            Button("Limited Link\u{2026}") { EdgeLinkActions.limitedLink(for: record, appState: appState) }
        }
    }
}

/// "Edge links" in an upload's details: the limited links and long
/// private links made on this Mac for it, with what's left, Copy and
/// Close, and Limited Link….
struct EdgeLinksSection: View {
    let record: UploadRecord

    @Environment(AppState.self) private var appState
    @State private var limits: [String: LimitState] = [:]
    @State private var closing: Set<String> = []
    @State private var error: String?
    @State private var justCopied: String?

    private enum LimitState: Equatable {
        case loading
        case open(EdgeLimit)
        case usedUp
        case failed
    }

    private var entries: [EdgeLinkEntry] { EdgeLinkStore.shared.links(for: record.id) }

    var body: some View {
        // A limited upload (used up or not) gets no limited copy.
        let canMake = EdgeLinkActions.canMakeLimitedLink(for: record, appState: appState)
        if canMake || !entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Edge links").font(.subheadline.bold()).foregroundStyle(.secondary)
                ForEach(entries) { entry in row(entry) }
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if canMake {
                    Button("Limited Link\u{2026}") { EdgeLinkActions.limitedLink(for: record, appState: appState) }
                        .controlSize(.small)
                }
            }
            .task(id: entries.filter { $0.kind == .limit }.map(\.url)) { await loadLimits() }
        }
    }

    private func row(_ entry: EdgeLinkEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind(entry)).font(.callout)
                Text(status(entry))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(entry.url)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(entry.url)
            }
            Spacer(minLength: 8)
            // A used-up or closed link isn't offered to copy.
            if entry.offersCopy(limitOpen: limitOpen(entry)) {
                Button(justCopied == entry.url ? LocalizedStringKey("Copied") : LocalizedStringKey("Copy")) {
                    ClipboardService.copy(entry.url)
                    justCopied = entry.url
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        if justCopied == entry.url { justCopied = nil }
                    }
                }
                .controlSize(.small)
            }
            Button("Close", role: .destructive) { close(entry) }
                .controlSize(.small)
                .disabled(closing.contains(entry.url))
                .help("The link stops working.")
        }
    }

    /// The record's own limited link known used up (kept across launches).
    private func knownUsedUp(_ entry: EdgeLinkEntry) -> Bool {
        EdgeOwnLimitState.shared.isUsedUp(entry, of: record)
    }

    /// A limited link's state: nil while it isn't known.
    private func limitOpen(_ entry: EdgeLinkEntry) -> Bool? {
        if knownUsedUp(entry) { return false }
        switch limits[entry.url] {
        case .open(let limit)?: return limit.remaining > 0
        case .usedUp?: return false
        case .failed?, .loading?, nil: return nil
        }
    }

    private func kind(_ entry: EdgeLinkEntry) -> String {
        switch entry.kind {
        case .limit: entry.max == 1 ? String(localized: "One-time link") : String(localized: "Download limit")
        case .signed: String(localized: "Private link")
        }
    }

    private func status(_ entry: EdgeLinkEntry) -> String {
        switch entry.kind {
        case .limit:
            if knownUsedUp(entry) { return String(localized: "Used up") }
            switch limits[entry.url] {
            case .open(let limit)?:
                return limit.remaining > 0 ? String(localized: "\(limit.remaining) of \(limit.max) downloads left") : String(localized: "Used up")
            case .usedUp?:
                return String(localized: "Used up")
            case .failed?:
                return EdgeError.unreachable("").errorDescription ?? ""
            case .loading?, nil:
                return String(localized: "Loading\u{2026}")
            }
        case .signed:
            guard let expires = entry.expiresAt else { return "" }
            if entry.isExpired() { return String(localized: "Expired") }
            return String(localized: "Valid until \(expires.formatted(date: .abbreviated, time: .shortened)).")
        }
    }

    private func loadLimits() async {
        for entry in entries where entry.kind == .limit {
            if limits[entry.url] == nil { limits[entry.url] = .loading }
            do {
                let limit = try await appState.uploadManager.edgeLimitStatus(entry)
                if let limit, !EdgeLimit.isUsedUp(limit) {
                    limits[entry.url] = .open(limit)
                } else {
                    limits[entry.url] = .usedUp
                }
            } catch {
                limits[entry.url] = .failed
            }
        }
    }

    private func close(_ entry: EdgeLinkEntry) {
        closing.insert(entry.url)
        error = nil
        Task {
            defer { closing.remove(entry.url) }
            do {
                try await appState.uploadManager.closeEdgeLink(entry)
                limits[entry.url] = nil
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}
