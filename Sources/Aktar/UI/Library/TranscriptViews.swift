import AppKit
import AVKit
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

/// Show Transcript: the video with its captions beside the cues; a time
/// jumps there, a cue's text can be fixed, Save uploads the .vtt again.
@MainActor
final class TranscriptWindowController: NSObject, NSWindowDelegate {
    static let shared = TranscriptWindowController()
    private var window: NSWindow?

    func show(_ record: UploadRecord, appState: AppState) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        let view = TranscriptView(record: record, queue: appState.transcripts, uploads: appState.uploadManager)
        let hosting = NSHostingController(rootView: view)
        let window = self.window ?? {
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            return window
        }()
        window.contentViewController = hosting
        window.title = String(localized: "Transcript of \u{201C}\(record.localFilename)\u{201D}")
        window.setContentSize(NSSize(width: 1000, height: 640))
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

@MainActor
@Observable
final class TranscriptPlayback {
    private(set) var player: AVPlayer?
    var time: Double = 0
    var duration: Double = 0
    var isPlaying = false
    @ObservationIgnored private var observer: Any?

    /// Nothing loads until `load(_:)`: with Aktar Edge the link is a
    /// presigned one made first (`EdgeOwnReads`).
    init() {}

    func load(_ url: URL?) {
        guard player == nil, let url else { return }
        player = AVPlayer(url: url)
        observer = player?.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                self.time = now.seconds.isFinite ? now.seconds : 0
                if let total = player.currentItem?.duration.seconds, total.isFinite { self.duration = total }
                self.isPlaying = player.rate != 0
            }
        }
    }

    func toggle() {
        guard let player else { return }
        if player.rate == 0 { player.play() } else { player.pause() }
        isPlaying = player.rate != 0
    }

    func seek(_ seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = seconds
    }

    func stop() { player?.pause() }
}

struct TranscriptView: View {
    let record: UploadRecord
    let queue: TranscriptQueue
    let uploads: UploadManager
    @State private var original: [TranscriptCue] = []
    @State private var cues: [TranscriptCue] = []
    @State private var texts: [String] = []
    @State private var loaded = false
    @State private var failed = false
    @State private var search = ""
    @State private var saving = false
    @State private var saveError: String?
    @State private var playback: TranscriptPlayback

    init(record: UploadRecord, queue: TranscriptQueue, uploads: UploadManager) {
        self.record = record
        self.queue = queue
        self.uploads = uploads
        _playback = State(initialValue: TranscriptPlayback())
    }

    private var edited: [TranscriptCue] {
        zip(cues, texts).map { cue, text in
            let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            return TranscriptCue(start: cue.start, end: cue.end, lines: words.isEmpty ? [] : WebVTT.wrap(words))
        }
    }

    private var editCount: Int {
        zip(cues, texts).filter { $0.text != $1.trimmingCharacters(in: .whitespacesAndNewlines) }.count
    }

    private var current: Int? {
        cues.lastIndex { $0.start <= playback.time && playback.time < $0.end + 0.05 }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if loaded {
                HSplitView {
                    videoSide
                        .frame(minWidth: 380)
                    cueSide
                        .frame(minWidth: 320, idealWidth: 420)
                }
                Divider()
                footer
            } else if failed {
                ContentUnavailableView("Couldn\u{2019}t load the transcript", systemImage: "captions.bubble")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 760, minHeight: 460)
        .task {
            playback.load(await uploads.ownReadURL(for: record))
        }
        .task {
            guard let vtt = await queue.transcriptText(record) else {
                failed = true
                return
            }
            original = WebVTT.parse(vtt)
            cues = original
            texts = cues.map(\.text)
            loaded = true
        }
        .onDisappear { playback.stop() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Transcript").font(.headline)
                Text(verbatim: [record.localFilename, cues.last.map { RecordingMath.elapsedLabel($0.end) } ?? ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 70)
            Spacer()
            Button { ClipboardService.copy(WebVTT.plainText(edited)) } label: {
                Label("Copy Text", systemImage: "doc.on.doc")
            }
            .disabled(!loaded)
            Menu("Export") {
                Button("WebVTT (.vtt)\u{2026}") { save(Self.vtt(edited), ext: "vtt") }
                Button("SubRip (.srt)\u{2026}") { save(Self.srt(edited), ext: "srt") }
                Button("Text (.txt)\u{2026}") { save(WebVTT.timestampedText(edited), ext: "txt") }
            }
            .fixedSize()
            .disabled(!loaded)
            Button(saving ? LocalizedStringKey("Saving\u{2026}") : LocalizedStringKey("Save")) { saveToBucket() }
                .buttonStyle(.borderedProminent)
                .tint(AktarColor.signal)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(editCount == 0 || saving)
        }
        .controlSize(.large)
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    private var videoSide: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                Color.black
                if let player = playback.player {
                    TranscriptPlayerView(player: player)
                } else {
                    Image(systemName: "video.slash").font(.largeTitle).foregroundStyle(.secondary)
                }
                if let index = current, texts.indices.contains(index), !texts[index].isEmpty {
                    Text(verbatim: texts[index])
                        .font(.title3)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                        .padding(.bottom, 18)
                        .padding(.horizontal, 30)
                }
            }
            HStack(spacing: 12) {
                Button { playback.toggle() } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").frame(width: 18)
                }
                .buttonStyle(.plain)
                .disabled(playback.player == nil)
                Slider(value: Binding(get: { playback.time }, set: { playback.seek($0) }), in: 0...max(playback.duration, cues.last?.end ?? 1, 1))
                    .controlSize(.small)
                Text(verbatim: RecordingMath.elapsedLabel(playback.time) + " / " + RecordingMath.elapsedLabel(max(playback.duration, cues.last?.end ?? 0)))
                    .font(.system(.callout, design: .monospaced))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Color(white: 0.08))
            .environment(\.colorScheme, .dark)
        }
    }

    private var cueSide: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Search transcript", text: $search)
                    .textFieldStyle(.roundedBorder)
                if let lang = record.transcriptLang {
                    Text(verbatim: SpeechEngine.displayName(lang))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(visibleIndices, id: \.self) { index in
                            cueRow(index)
                                .id(index)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: current) { _, index in
                    guard let index, search.isEmpty else { return }
                    withAnimation(Motion.animation()) { proxy.scrollTo(index, anchor: .center) }
                }
            }
            Divider()
            Text("Made on this Mac \u{00B7} nothing was sent anywhere. Click a time to jump, click text to fix it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .background(SettingsColor.page)
    }

    private var visibleIndices: [Int] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return Array(texts.indices) }
        return texts.indices.filter { texts[$0].localizedCaseInsensitiveContains(query) }
    }

    private func cueRow(_ index: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Button {
                playback.seek(cues[index].start)
            } label: {
                Text(verbatim: RecordingMath.elapsedLabel(cues[index].start))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(AktarColor.signal)
                    .frame(width: 44, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help("Jump Here")
            TextField("", text: $texts[index], axis: .vertical)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(index == current ? AktarColor.signalSoft : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private var footer: some View {
        HStack {
            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(AktarColor.warning)
                    .lineLimit(2)
            }
            Spacer()
            Text(footerNote)
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var footerNote: String {
        var parts = [String(localized: "Share page shows them as captions")]
        switch editCount {
        case 0: break
        case 1: parts.append(String(localized: "1 edit unsaved"))
        default: parts.append(String(localized: "\(editCount) edits unsaved"))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func saveToBucket() {
        let vtt = Self.vtt(edited)
        let lang = record.transcriptLang ?? ""
        saving = true
        saveError = nil
        Task {
            do {
                try await uploads.attachTranscript(record, vtt: vtt, lang: lang)
                cues = WebVTT.parse(vtt)
                texts = cues.map(\.text)
            } catch {
                saveError = error.localizedDescription
            }
            saving = false
        }
    }

    /// The cues as they are now, written the way `WebVTT.write` does.
    static func vtt(_ cues: [TranscriptCue]) -> String {
        let kept = cues.filter { !$0.lines.isEmpty }
        guard !kept.isEmpty else { return "WEBVTT\n" }
        let body = kept.map { cue in
            WebVTT.timestamp(cue.start) + " --> " + WebVTT.timestamp(cue.end) + "\n" + cue.lines.map(WebVTT.escape).joined(separator: "\n")
        }
        return "WEBVTT\n\n" + body.joined(separator: "\n\n") + "\n"
    }

    /// SubRip: numbered cues, a comma before the milliseconds.
    static func srt(_ cues: [TranscriptCue]) -> String {
        let kept = cues.filter { !$0.lines.isEmpty }
        func stamp(_ seconds: Double) -> String {
            let millis = Int((max(seconds, 0) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", millis / 3_600_000, (millis / 60_000) % 60, (millis / 1000) % 60, millis % 1000)
        }
        return kept.enumerated().map { number, cue in
            "\(number + 1)\n\(stamp(cue.start)) --> \(stamp(cue.end))\n" + cue.lines.joined(separator: "\n")
        }.joined(separator: "\n\n") + "\n"
    }

    private func save(_ text: String, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ((record.localFilename as NSString).deletingPathExtension) + "." + ext
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// The player without its controls; the bar under it plays and seeks.
private struct TranscriptPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
