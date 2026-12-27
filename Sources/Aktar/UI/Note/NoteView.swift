import AppKit
import SwiftUI

/// New Note (docs/share-pages.md, part 9): Markdown or plain text written
/// here and shared as a text page, with a live preview. Sharing it again
/// updates the page at the same link.
struct NoteView: View {
    @Environment(AppState.self) private var appState
    @State private var draft = NoteDraft.load()
    @State private var destinationID: UUID?
    @State private var isSharing = false
    @State private var link: URL?
    @State private var error: String?
    @State private var asksToDiscard = false
    @FocusState private var writes: Bool
    @AppStorage("noteShowsPreview") private var showsPreview = true

    private var destinations: [DestinationConfig] { appState.destinationStore.destinations }
    private var destination: DestinationConfig? { destinations.first { $0.id == destinationID } }
    /// The upload the draft belongs to; nil before it's shared.
    private var record: UploadRecord? { appState.uploadManager.noteRecord(of: draft) }

    var body: some View {
        let record = record
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Name", text: $draft.name, prompt: Text(verbatim: draft.filename))
                    .textFieldStyle(.roundedBorder)
                    .disabled(record != nil)
                    .help(record == nil ? "" : String(localized: "A shared note keeps its name, so its link stays the same."))
                Picker("Format", selection: $draft.format) {
                    Text(verbatim: "Markdown").tag(NoteDraft.Format.markdown)
                    Text("Plain Text").tag(NoteDraft.Format.plain)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(record != nil)
                Toggle(isOn: $showsPreview) { Label("Preview", systemImage: "rectangle.split.2x1") }
                    .toggleStyle(.button)
                    .disabled(draft.format != .markdown)
            }
            .padding(12)
            Divider()
            HSplitView {
                TextEditor(text: $draft.text)
                    .font(.system(size: 13, design: draft.format == .markdown ? .default : .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                    .focused($writes)
                    .accessibilityLabel(Text("Text"))
                if showsPreview, draft.format == .markdown {
                    ScrollView {
                        MarkdownText(text: draft.text)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
                    .background(SettingsColor.page)
                    .accessibilityLabel(Text("Preview"))
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer(record)
        }
        .frame(minWidth: 560, minHeight: 380)
        .onAppear {
            let selected = record?.destinationID ?? appState.destinationStore.defaultDestination?.id
            destinationID = destinations.first { $0.id == selected }?.id ?? destinations.first?.id
            link = record.flatMap { $0.shareURL ?? $0.publicURL }
            writes = true
        }
        .task(id: draft) {
            // Saved once typing pauses, and when the window closes.
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { draft.save() }
        }
        .onDisappear { draft.save() }
        .confirmationDialog("Start a new note?", isPresented: $asksToDiscard) {
            Button("Discard Changes", role: .destructive) { startNew() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What you wrote since the note was last shared will be lost.")
        }
    }

    private func footer(_ record: UploadRecord?) -> some View {
        HStack(spacing: 10) {
            if let error {
                Text(error).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
            } else if let link, record != nil {
                Button {
                    ClipboardService.copy(link.absoluteString)
                } label: {
                    Label {
                        Text(verbatim: link.absoluteString).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "doc.on.doc")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Copy Link")
            }
            Spacer(minLength: 8)
            if isSharing { ProgressView().controlSize(.small) }
            if record == nil {
                if destinations.count > 1 {
                    Picker("Destination", selection: $destinationID) {
                        ForEach(destinations) { Text(verbatim: $0.name).tag(UUID?.some($0.id)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if record != nil || draft.hasContent {
                Button("New Note") { if draft.hasUnsharedChanges { asksToDiscard = true } else { startNew() } }
                    .disabled(isSharing)
            }
            Button(record == nil ? "Create Link" : "Update") { share() }
                .buttonStyle(.borderedProminent)
                .tint(AktarColor.signal)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(isSharing || destination == nil || !draft.hasUnsharedChanges)
        }
        .controlSize(.large)
        .padding(12)
    }

    private func startNew() {
        draft = NoteDraft(format: draft.format)
        link = nil
        error = nil
        writes = true
    }

    private func share() {
        guard let destination else { return }
        let sent = draft
        isSharing = true
        error = nil
        Task {
            defer { isSharing = false }
            do {
                guard let shared = try await appState.uploadManager.shareNote(sent, to: destination) else { return }
                draft.recordID = shared.record.id
                draft.sharedText = sent.text
                draft.name = shared.record.localFilename
                draft.save()
                link = shared.link
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// The New Note window, from the menu bar panel and the File menu. One at a
/// time: there's one draft.
@MainActor
final class NoteWindowController: NSObject, NSWindowDelegate {
    static let shared = NoteWindowController()
    private var window: NSWindow?

    func show(appState: AppState) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let hosting = NSHostingController(rootView: NoteView().environment(appState))
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = String(localized: "New Note")
        window.setContentSize(NSSize(width: 820, height: 540))
        window.center()
        window.setFrameAutosaveName("AktarNote")
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}
