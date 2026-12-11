import AppKit
import SwiftUI

/// Share Text Once (docs/share-pages.md, part 7): a text that can be read
/// once, from the panel's More menu.
struct ShareOnceView: View {
    var onDone: () -> Void

    @Environment(AppState.self) private var appState
    @State private var text = NSPasteboard.general.string(forType: .string) ?? ""
    @State private var duration = ShareOnce.defaultDuration
    @State private var destinationID: UUID?
    @State private var isCreating = false
    @State private var error: String?
    /// The CORS rule to add by hand, when the bucket refused it.
    @State private var corsRule: (origin: String, json: String)?
    @State private var created: UploadManager.ShareOnceResult?
    @State private var justCopied = false

    private var destinations: [DestinationConfig] { appState.uploadManager.shareOnceDestinations() }

    private var destination: DestinationConfig? {
        destinations.first { $0.id == destinationID }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Share Text Once")
                    .font(.title2.weight(.bold))
                Text("For passwords and tokens. The page shows it once, then it\u{2019}s gone.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 4)
            if let created {
                createdView(created)
            } else {
                form
            }
            Divider()
            HStack {
                if isCreating { ProgressView().controlSize(.small) }
                if let created {
                    Button("Undo") { undo(created) }
                        .help("Delete the message and its page now.")
                }
                Spacer()
                if created != nil {
                    Button("Done") { onDone() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { onDone() }
                    Button("Create Link") { create(corsDoneByHand: false) }
                        .buttonStyle(.borderedProminent)
                        .tint(AktarColor.signal)
                        .keyboardShortcut(.defaultAction)
                        .disabled(isCreating || destination == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .controlSize(.large)
            .padding()
        }
        .frame(width: 500, height: 560)
        .background(SettingsColor.page)
        .onAppear {
            if destinationID == nil {
                let fallback = appState.destinationStore.defaultDestination
                destinationID = destinations.first { $0.id == fallback?.id }?.id ?? destinations.first?.id
            }
        }
    }

    private var form: some View {
        Form {
            Section {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .frame(minHeight: 160)
            } header: {
                Text("Text")
            } footer: {
                Label("Encrypted on this Mac. The key lives only in the link after #, so your bucket stores unreadable data. Link previews (Slack, iMessage) don\u{2019}t open it.", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker("Expires", selection: $duration) {
                    ForEach(ShareOnce.durations, id: \.self) { seconds in
                        Text(ShareOnce.durationLabel(seconds)).tag(seconds)
                    }
                }
                Picker("Destination", selection: $destinationID) {
                    ForEach(destinations) { destination in
                        Text(verbatim: destination.name).tag(UUID?.some(destination.id))
                    }
                }
            }
            if let error {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if let corsRule {
                        Text(verbatim: corsRule.json)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        HStack {
                            Button("Copy Rule") { ClipboardService.copy(corsRule.json) }
                            Button("I Added the Rule") { create(corsDoneByHand: true) }
                                .help("Create the link anyway, for a rule added in the provider\u{2019}s dashboard.")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func createdView(_ result: UploadManager.ShareOnceResult) -> some View {
        Form {
            Section {
                Label("Link copied", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                HStack {
                    Text(verbatim: result.link.absoluteString)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button {
                        ClipboardService.copy(result.link.absoluteString)
                        justCopied = true
                    } label: {
                        Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                    }
                    .help("Copy Link")
                    Button {
                        QRCodeWindowController.shared.show(link: result.link, filename: ShareOnce.filename)
                    } label: {
                        Image(systemName: "qrcode")
                    }
                    .help("Show QR Code")
                }
                .buttonStyle(.plain)
                Text("It can be read once until \(result.expiresAt.formatted(date: .abbreviated, time: .shortened)). Anyone who opens the link first reads it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func create(corsDoneByHand: Bool) {
        guard let destination else { return }
        isCreating = true
        error = nil
        corsRule = nil
        let text = text
        let duration = duration
        Task {
            defer { isCreating = false }
            do {
                let result = try await appState.uploadManager.shareTextOnce(text, duration: duration, destination: destination, corsDoneByHand: corsDoneByHand)
                ClipboardService.copy(result.link.absoluteString)
                created = result
            } catch let failure as UploadManager.ShareOnceError {
                error = failure.errorDescription
                if case .cors(let origin, _) = failure { corsRule = (origin, CORSXML.ruleJSON(origin: origin)) }
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func undo(_ result: UploadManager.ShareOnceResult) {
        isCreating = true
        Task {
            defer { isCreating = false }
            do {
                try await appState.uploadManager.undoShareOnce(recordID: result.recordID)
                onDone()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// The "Share Text Once" window, from the menu bar panel. One at a time.
@MainActor
final class ShareOnceWindowController: NSObject, NSWindowDelegate {
    static let shared = ShareOnceWindowController()
    private var window: NSWindow?

    func show(appState: AppState) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        if let window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let view = ShareOnceView { [weak self] in self?.window?.close() }.environment(appState)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = String(localized: "Share Text Once")
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}
