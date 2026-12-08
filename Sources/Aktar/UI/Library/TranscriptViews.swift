import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Library's transcript items (docs/local-transcripts.md, step 5):
/// Show Transcript, Transcribe (older uploads, or again after a failure),
/// Remove Captions.
struct TranscriptMenuItems: View {
    let record: UploadRecord
    @Environment(AppState.self) private var appState

    var body: some View {
        let queue = appState.transcripts
        if record.transcriptKey != nil {
            Button("Show Transcript") { TranscriptWindowController.shared.show(record, appState: appState) }
            Button("Remove Captions\u{2026}") { TranscriptActions.removeCaptions(record, queue: queue) }
        } else {
            switch queue.state(record.id) {
            case .waiting, .transcribing:
                Button("Transcribing\u{2026}") {}.disabled(true)
            default:
                if queue.canTranscribe(record) {
                    Button("Transcribe") { queue.transcribe([record]) }
                }
            }
        }
    }
}

/// The row's line while a transcript is being made, or why there isn't one.
struct TranscriptRowStatus: View {
    let recordID: UUID
    @Environment(AppState.self) private var appState

    var body: some View {
        switch appState.transcripts.state(recordID) {
        case .transcribing(let progress):
            HStack(spacing: 4) {
                Text("Transcribing\u{2026}")
                if let progress {
                    ProgressView(value: progress).frame(width: 50).controlSize(.mini)
                }
            }
            .foregroundStyle(.secondary)
            .fixedSize()
        case .waiting:
            Label("Waiting to transcribe", systemImage: "captions.bubble").foregroundStyle(.secondary).lineLimit(1).fixedSize()
        case .failed:
            Label("Transcript failed", systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).lineLimit(1).fixedSize()
        case .tooLong:
            Label("Too long to transcribe", systemImage: "captions.bubble").foregroundStyle(.secondary).lineLimit(1).fixedSize()
        case .noSpeech, .none:
            EmptyView()
        }
    }
}

@MainActor
enum TranscriptActions {
    static func removeCaptions(_ record: UploadRecord, queue: TranscriptQueue) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Remove the captions?")
        alert.informativeText = String(localized: "The captions file is deleted from the bucket and the page no longer shows them. You can transcribe the file again later.")
        alert.addButton(withTitle: String(localized: "Remove Captions"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do {
                try await queue.removeCaptions(record)
            } catch {
                let problem = NSAlert()
                problem.messageText = String(localized: "Couldn\u{2019}t remove the captions")
                problem.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                problem.runModal()
            }
        }
    }
}

/// Show Transcript: the cues with their times, Copy, Save As .vtt / .txt.
@MainActor
final class TranscriptWindowController: NSObject, NSWindowDelegate {
    static let shared = TranscriptWindowController()
    private var window: NSWindow?

    func show(_ record: UploadRecord, appState: AppState) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        let view = TranscriptView(record: record, queue: appState.transcripts)
        let hosting = NSHostingController(rootView: view)
        let window = self.window ?? {
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .resizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            return window
        }()
        window.contentViewController = hosting
        window.title = String(localized: "Transcript of \u{201C}\(record.localFilename)\u{201D}")
        window.setContentSize(NSSize(width: 520, height: 480))
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

struct TranscriptView: View {
    let record: UploadRecord
    let queue: TranscriptQueue
    @State private var vtt: String?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let vtt {
                let cues = WebVTT.parse(vtt)
                List(Array(cues.enumerated()), id: \.offset) { _, cue in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: String(WebVTT.timestamp(cue.start).prefix(8)))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(verbatim: cue.text).textSelection(.enabled)
                    }
                }
                Divider()
                HStack {
                    if let lang = record.transcriptLang {
                        Text(verbatim: SpeechEngine.displayName(lang)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Copy") { ClipboardService.copy(WebVTT.timestampedText(cues)) }
                    Menu("Save As") {
                        Button("WebVTT (.vtt)\u{2026}") { save(vtt, ext: "vtt") }
                        Button("Text (.txt)\u{2026}") { save(WebVTT.timestampedText(cues), ext: "txt") }
                    }
                    .fixedSize()
                }
                .padding(12)
            } else if failed {
                ContentUnavailableView("Couldn\u{2019}t load the transcript", systemImage: "captions.bubble")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 400, minHeight: 300)
        .task {
            vtt = await queue.transcriptText(record)
            failed = vtt == nil
        }
    }

    private func save(_ text: String, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ((record.localFilename as NSString).deletingPathExtension) + "." + ext
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
