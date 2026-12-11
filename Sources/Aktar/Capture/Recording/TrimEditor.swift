import AppKit
import AVFoundation
import AVKit
import Observation
import SwiftUI

/// The trim editor (docs/recording-tools.md, part 3): one window per
/// recording, with the player, a filmstrip and waveform timeline, trim
/// handles, cuts, muted ranges and speed. The edit list is `VideoEdits`;
/// the result is made by `VideoEditExport`.
@MainActor
final class TrimEditorController: NSWindowController, NSWindowDelegate {
    private static var open: [UUID: TrimEditorController] = [:]

    let captureID: UUID
    /// Edit Again: saving replaces this upload at its key.
    let record: UploadRecord?
    let model: TrimEditorModel
    private weak var appState: AppState?
    private var keyMonitor: Any?
    private var closing = false

    static func open(captureID: UUID, replacing record: UploadRecord? = nil, appState: AppState) {
        if let existing = open[captureID] {
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let capture = CaptureCenter.shared.folder.capture(captureID), capture.isRecording else {
            NSSound.beep()
            return
        }
        Task {
            let asset = AVURLAsset(url: capture.recordingURL)
            guard let duration = try? await asset.load(.duration).seconds, duration > 0 else {
                NSSound.beep()
                return
            }
            var edits = CaptureCenter.shared.folder.videoEdits(captureID) ?? VideoEdits(duration: duration)
            if abs(edits.duration - duration) > 0.05 { edits = VideoEdits(duration: duration) }
            let model = TrimEditorModel(source: capture.recordingURL, edits: edits)
            let controller = TrimEditorController(captureID: captureID, record: record, model: model, appState: appState)
            open[captureID] = controller
            controller.window?.center()
            controller.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            model.loadTimeline()
        }
    }

    private init(captureID: UUID, record: UploadRecord?, model: TrimEditorModel, appState: AppState) {
        self.captureID = captureID
        self.record = record
        self.model = model
        self.appState = appState
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = String(localized: "Edit Recording")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CGSize(width: 720, height: 520)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        let actions = TrimEditorActions(controller: self)
        let name = record?.localFilename ?? CaptureCenter.shared.folder.capture(captureID)?.recordingURL.lastPathComponent ?? ""
        window.contentView = NSHostingView(rootView: TrimEditorView(model: model, actions: actions, isReplacing: record != nil, filename: name))
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Space, arrows, I / O, Delete, Undo / Redo and zoom.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.window === window, model.exportProgress == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "z": if flags.contains(.shift) { model.redo() } else { model.undo() }
            case "=", "+": model.zoomIn()
            case "-": model.zoomOut()
            default: return false
            }
            return true
        }
        guard flags.subtracting(.shift).isEmpty else { return false }
        switch event.keyCode {
        case 49: model.togglePlay()
        case 123: model.step(-1)
        case 124: model.step(1)
        case 51, 117: model.deleteSelection()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "i": model.markIn()
            case "o": model.markOut()
            case "m": model.muteSelection()
            default: return false
            }
        }
        return true
    }

    // MARK: - Export

    /// Makes the result and keeps it in the captures folder; the file
    /// that is the result now, or nil (cancelled or failed, said so).
    private func saveResult() async -> URL? {
        let folder = CaptureCenter.shared.folder
        guard let capture = folder.capture(captureID) else { return nil }
        let edits = model.edits
        model.pause()
        if edits.isUnchanged {
            let wasEdited = capture.hasEditedVideo
            try? folder.save(videoEdits: edits, exported: nil, poster: nil, for: captureID)
            model.markSaved()
            CaptureCenter.shared.refresh()
            if wasEdited { try? await remakeGIF() }
            return capture.outputURL
        }
        let output = capture.folder.appendingPathComponent("export-\(UUID().uuidString).mp4")
        model.exportProgress = 0
        let task = Task { @MainActor [model] in
            try await VideoEditExport.export(source: capture.recordingURL, edits: edits, to: output) { value in
                model.exportProgress = value
            }
        }
        model.cancelExport = { task.cancel() }
        defer {
            model.exportProgress = nil
            model.cancelExport = nil
        }
        do {
            try await task.value
            let poster = await RecordingPoster.png(of: output)
            try folder.save(videoEdits: edits, exported: output, poster: poster, for: captureID)
            model.markSaved()
            CaptureCenter.shared.refresh()
            try await remakeGIF()
            return folder.capture(captureID)?.outputURL
        } catch {
            try? FileManager.default.removeItem(at: output)
            if !(error is CancellationError) {
                let alert = NSAlert()
                alert.messageText = String(localized: "Couldn\u{2019}t save the video")
                alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                alert.runModal()
            }
            return nil
        }
    }

    /// A recording made as a GIF: its GIF follows the trim.
    private func remakeGIF() async throws {
        guard CaptureCenter.shared.folder.capture(captureID)?.hasGIF == true else { return }
        model.exportProgress = 0.99
        try await CaptureCenter.shared.makeCaptureGIF(captureID)
    }

    func upload() {
        Task {
            guard await saveResult() != nil else { return }
            if let record {
                replace(record)
            } else {
                CaptureCenter.shared.upload(captureID)
            }
            closeWithoutAsking()
        }
    }

    /// Save and Replace: the result goes to the record's key.
    private func replace(_ record: UploadRecord) {
        guard let manager = appState?.uploadManager, let capture = CaptureCenter.shared.folder.capture(captureID) else { return }
        let base = (record.localFilename as NSString).deletingPathExtension
        // A GIF upload gets the GIF again; anything else the video.
        let gif = capture.hasGIF && (record.objectKey as NSString).pathExtension.lowercased() == "gif"
        let name = (base.isEmpty ? "recording" : base) + (gif ? ".gif" : ".mp4")
        guard let input = CaptureCenter.uploadInput(from: gif ? capture.gifURL : capture.currentVideoURL, captureID: captureID, filename: name) else { return }
        do {
            try manager.replace(record, with: input.fileURL)
        } catch {
            try? FileManager.default.removeItem(at: input.fileURL.deletingLastPathComponent())
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn\u{2019}t replace the file")
            alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            alert.runModal()
        }
    }

    func copy() {
        Task {
            guard await saveResult() != nil else { return }
            CaptureCenter.shared.copy(captureID)
        }
    }

    func saveAs() {
        Task {
            guard await saveResult() != nil, let capture = CaptureCenter.shared.capture(captureID) else { return }
            // The video, even for a recording made as a GIF.
            CaptureCenter.saveRecording(capture, video: true)
        }
    }

    func exportGIF() {
        Task {
            guard await saveResult() != nil else { return }
            CaptureCenter.shared.convertToGIF(captureID)
        }
    }

    func cancel() {
        window?.performClose(nil)
    }

    // MARK: - Closing

    private func closeWithoutAsking() {
        closing = true
        window?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.exportProgress != nil {
            model.cancelExport?()
            return false
        }
        guard !closing, model.hasChanges else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Keep your changes to this recording?")
        alert.informativeText = String(localized: "Save keeps the changes on this Mac, so you can edit the recording again later. Nothing is uploaded.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Discard"))
        alert.addButton(withTitle: String(localized: "Keep Editing"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task {
                if await saveResult() != nil { closeWithoutAsking() }
            }
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        model.close()
        Self.open[captureID] = nil
    }
}

@MainActor
struct TrimEditorActions {
    weak var controller: TrimEditorController?

    func upload() { controller?.upload() }
    func copy() { controller?.copy() }
    func saveAs() { controller?.saveAs() }
    func exportGIF() { controller?.exportGIF() }
    func cancel() { controller?.cancel() }
}

/// A video's first frame as a PNG (1280 px at most), for thumbnails.
enum RecordingPoster {
    static func png(of url: URL, at time: CMTime = .zero) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        guard let image = try? await generator.image(at: time).image else { return nil }
        return CaptureImageIO.data(image)
    }
}

// MARK: - Model

@MainActor
@Observable
final class TrimEditorModel {
    let source: URL
    let player: AVPlayer
    private(set) var edits: VideoEdits
    private var savedEdits: VideoEdits
    private var history = EditHistory<VideoEdits>()
    /// The range picked on the timeline (drag, or I and O), source time.
    var selection: TimeSpan?
    /// The playhead, source time.
    private(set) var playhead: Double = 0
    private(set) var isPlaying = false
    /// 1 shows the whole video; up to 16.
    var zoom: Double = 1
    private(set) var thumbnails: [CGImage] = []
    private(set) var peaks: [Float] = []
    private(set) var keyFrames: [Double] = []
    private(set) var frameDuration: Double = 1.0 / 30
    /// While exporting, 0...1.
    var exportProgress: Double?
    @ObservationIgnored var cancelExport: (() -> Void)?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(source: URL, edits: VideoEdits) {
        self.source = source
        self.edits = edits
        savedEdits = edits
        let item = AVPlayerItem(url: source)
        item.audioTimePitchAlgorithm = .spectral
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.timeChanged(time.seconds) }
        }
        playhead = edits.start
        seek(to: edits.start)
    }

    var duration: Double { edits.duration }
    var hasChanges: Bool { edits != savedEdits }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    func markSaved() { savedEdits = edits }

    func close() {
        loading?.cancel()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    // MARK: Editing

    private func change(_ body: (inout VideoEdits) -> Void) {
        let before = edits
        body(&edits)
        history.record(before, after: edits)
        applyAudio()
    }

    func undo() {
        guard let previous = history.undo(edits) else { return }
        edits = previous
        applyAudio()
    }

    func redo() {
        guard let next = history.redo(edits) else { return }
        edits = next
        applyAudio()
    }

    /// Dragging a handle: no history entry per step; `commitTrim` adds one.
    @ObservationIgnored private var trimStartEdits: VideoEdits?

    func dragTrim(start: Double? = nil, end: Double? = nil) {
        if trimStartEdits == nil { trimStartEdits = edits }
        let tolerance = max(0.1, duration / 200 / zoom)
        let newStart = start.map { VideoEdits.snapped($0, to: keyFrames, tolerance: tolerance) } ?? edits.start
        let newEnd = end.map { VideoEdits.snapped($0, to: keyFrames, tolerance: tolerance) } ?? edits.end
        edits.setTrim(start: newStart, end: newEnd)
        seek(to: start != nil ? edits.start : max(edits.start, edits.end - frameDuration))
    }

    func commitTrim() {
        guard let before = trimStartEdits else { return }
        trimStartEdits = nil
        history.record(before, after: edits)
    }

    func markIn() {
        let end = selection.map { max($0.end, playhead) } ?? edits.end
        selection = TimeSpan(playhead, end)
    }

    func markOut() {
        let start = selection.map { min($0.start, playhead) } ?? edits.start
        selection = TimeSpan(start, playhead)
    }

    /// Delete: cuts the selection out.
    func deleteSelection() {
        guard let selection, selection.duration > 0 else { return }
        change { $0.cut(selection) }
        self.selection = nil
    }

    /// The cut that is selected (the selection is exactly a cut).
    var selectedCut: TimeSpan? {
        guard let selection else { return nil }
        return edits.cuts.first { abs($0.start - selection.start) < 0.001 && abs($0.end - selection.end) < 0.001 }
    }

    func restoreSelectedCut() {
        guard let cut = selectedCut else { return }
        change { $0.restoreCut(at: cut.start) }
        selection = nil
    }

    var selectionIsMuted: Bool {
        guard let selection else { return false }
        return VideoEdits.subtract(edits.mutedRanges, from: [selection]).isEmpty
    }

    func muteSelection() {
        guard let selection, selection.duration > 0 else { return }
        if selectionIsMuted {
            change { $0.unmute(selection) }
        } else {
            change { $0.mute(selection) }
        }
    }

    func setMuted(_ muted: Bool) {
        change { $0.muted = muted }
    }

    func setSpeed(_ speed: Double) {
        change { $0.speed = speed }
        if isPlaying { player.rate = Float(speed) }
    }

    func zoomIn() { zoom = min(16, zoom * 2) }
    func zoomOut() { zoom = max(1, zoom / 2) }

    /// A click on the timeline: selects the cut there, else moves the
    /// playhead.
    func click(at time: Double) {
        if let cut = edits.cut(at: time) {
            selection = cut
            return
        }
        selection = nil
        seek(to: time)
    }

    // MARK: Playback

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        guard let start = edits.playableTime(from: playhead >= edits.end - 0.01 ? edits.start : playhead) else { return }
        if abs(start - playhead) > 0.01 { seek(to: start) }
        isPlaying = true
        applyAudio()
        player.rate = Float(edits.speed)
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    func step(_ frames: Int) {
        pause()
        player.currentItem?.step(byCount: frames)
        let time = min(max(0, playhead + Double(frames) * frameDuration), duration)
        playhead = time
    }

    func seek(to time: Double) {
        let time = min(max(0, time), duration)
        playhead = time
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        applyAudio()
    }

    /// Skips what is cut while playing, stops at the end, mutes muted
    /// ranges.
    private func timeChanged(_ time: Double) {
        guard time.isFinite else { return }
        playhead = time
        guard isPlaying else { return }
        if let next = edits.playableTime(from: time) {
            if next - time > 0.02 { seek(to: next) }
        } else {
            pause()
            seek(to: edits.keptRanges.last?.end ?? edits.end)
            return
        }
        applyAudio()
        if player.rate == 0 { isPlaying = false }
    }

    private func applyAudio() {
        player.isMuted = !edits.hasAudio || edits.isMuted(at: playhead)
    }

    // MARK: Timeline

    func loadTimeline() {
        let source = source
        loading = Task { [weak self] in
            let asset = AVURLAsset(url: source)
            let rate = (try? await asset.loadTracks(withMediaType: .video).first?.load(.nominalFrameRate)) ?? 30
            self?.frameDuration = 1 / Double(rate > 1 ? min(rate, 120) : 30)
            let images = await TimelineLoader.thumbnails(of: asset, count: 40)
            guard !Task.isCancelled else { return }
            self?.thumbnails = images
            let peaks = await TimelineLoader.peaks(of: asset, buckets: 1200)
            guard !Task.isCancelled else { return }
            self?.peaks = peaks
            let keyFrames = await VideoEditExport.keyFrames(of: asset)
            self?.keyFrames = keyFrames
        }
    }
}

/// The filmstrip and the waveform, read off the main thread.
enum TimelineLoader {
    @concurrent
    static func thumbnails(of asset: AVURLAsset, count: Int) async -> [CGImage] {
        guard let duration = try? await asset.load(.duration).seconds, duration > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 200, height: 120)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        var images: [CGImage] = []
        for index in 0 ..< count {
            guard !Task.isCancelled else { break }
            let time = duration * (Double(index) + 0.5) / Double(count)
            if let image = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image {
                images.append(image)
            } else if let last = images.last {
                images.append(last)
            }
        }
        return images
    }

    /// Mono at 8 kHz is plenty for a picture of the sound.
    @concurrent
    static func peaks(of asset: AVURLAsset, buckets: Int) async -> [Float] {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration).seconds,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let rate = 8_000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        var waveform = WaveformPeaks(buckets: buckets, totalFrames: Int(duration * rate))
        while !Task.isCancelled, let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var length = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer) == kCMBlockBufferNoErr,
                  let pointer else { continue }
            let count = length / MemoryLayout<Float>.size
            pointer.withMemoryRebound(to: Float.self, capacity: count) { floats in
                waveform.add(UnsafeBufferPointer(start: floats, count: count), channels: 1)
            }
        }
        reader.cancelReading()
        return waveform.peaks
    }
}

// MARK: - Views

struct TrimEditorView: View {
    @Bindable var model: TrimEditorModel
    let actions: TrimEditorActions
    let isReplacing: Bool
    let filename: String

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            TrimPlayerView(player: model.player)
                .background(Color.black)
                .overlay(alignment: .bottom) { transport }
            Divider()
            legend
            TrimTimeline(model: model)
                .frame(height: 104)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .background(Color(white: 0.15))
        .overlay {
            if let progress = model.exportProgress {
                exportOverlay(progress)
            }
        }
    }

    private var timeLabel: String {
        let now = model.edits.outputTime(forSource: model.playhead) ?? 0
        return RecordingMath.elapsedLabel(now) + " / " + RecordingMath.elapsedLabel(model.edits.outputDuration)
    }

    /// Title and the file, then Undo, Redo, Cut, Mute Range, Speed, and
    /// Cancel, GIF, Save, Copy and Upload on the right.
    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Edit Recording")
                    .font(.headline)
                Text(verbatim: [filename, RecordingMath.elapsedLabel(model.duration)].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 70) // the window buttons
            Spacer(minLength: 12)
            Group {
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help("Undo")
                    .disabled(!model.canUndo)
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help("Redo")
                    .disabled(!model.canRedo)
                Divider().frame(height: 18)
                selectionButtons
                Picker("Speed", selection: Binding(get: { model.edits.speed }, set: { model.setSpeed($0) })) {
                    ForEach(VideoEdits.speeds, id: \.self) { speed in
                        Text(verbatim: Self.speedLabel(speed)).tag(speed)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("Speed")
                Divider().frame(height: 18)
            }
            .buttonStyle(.borderless)
            Button("Cancel") { actions.cancel() }
                .keyboardShortcut(.cancelAction)
            Group {
                Button { actions.exportGIF() } label: { Image(systemName: "photo.stack") }
                    .help("Export as GIF\u{2026}")
                Button { actions.saveAs() } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Save As\u{2026}")
                Button { actions.copy() } label: { Image(systemName: "doc.on.doc") }
                    .help("Copy")
            }
            .buttonStyle(.borderless)
            Button {
                actions.upload()
            } label: {
                Label(isReplacing ? LocalizedStringKey("Save and Replace") : LocalizedStringKey("Upload"), systemImage: "arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .tint(AktarColor.signal)
            .keyboardShortcut(.defaultAction)
            .disabled(model.edits.keptRanges.isEmpty)
        }
        .controlSize(.large)
        .padding(.horizontal, 14)
        .frame(height: 52)
    }

    @ViewBuilder
    private var selectionButtons: some View {
        if model.selectedCut != nil {
            Button { model.restoreSelectedCut() } label: { Label("Restore", systemImage: "arrow.uturn.backward.circle") }
        } else {
            Button { model.deleteSelection() } label: { Label("Cut", systemImage: "scissors") }
                .help("Cut the selected range (Delete)")
                .disabled(model.selection == nil)
            Button { model.muteSelection() } label: {
                Label(model.selectionIsMuted ? LocalizedStringKey("Unmute Range") : LocalizedStringKey("Mute Range"), systemImage: model.selectionIsMuted ? "speaker.wave.2" : "speaker.slash")
            }
            .help("Mute or unmute the selected range (M)")
            .disabled(model.selection == nil || model.peaks.isEmpty)
        }
    }

    /// Over the video: a frame back, play, a frame on.
    private var transport: some View {
        HStack(spacing: 18) {
            Button { model.step(-1) } label: { Image(systemName: "backward.frame") }
                .help("Previous Frame")
            Button { model.togglePlay() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18))
                    .frame(width: 22)
            }
            .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")
            Button { model.step(1) } label: { Image(systemName: "forward.frame") }
                .help("Next Frame")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(height: 40)
        .background(.black.opacity(0.6), in: Capsule())
        .padding(.bottom, 14)
    }

    /// The time, what the marks mean, the smaller tools and the keys.
    private var legend: some View {
        HStack(spacing: 14) {
            Text(verbatim: timeLabel)
                .font(.system(.body, design: .monospaced))
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.secondary.opacity(0.5))
                    .frame(width: 12, height: 12)
                Text("Cut \u{00B7} click to restore")
            }
            HStack(spacing: 5) {
                Capsule().fill(Color.red.opacity(0.8)).frame(width: 16, height: 3)
                Text("Muted")
            }
            Group {
                Button { model.markIn() } label: { Image(systemName: "chevron.left.to.line") }
                    .help("Set In (I)")
                Button { model.markOut() } label: { Image(systemName: "chevron.right.to.line") }
                    .help("Set Out (O)")
                Toggle(isOn: Binding(get: { model.edits.muted }, set: { model.setMuted($0) })) {
                    Image(systemName: model.edits.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .toggleStyle(.button)
                .disabled(model.peaks.isEmpty) // no sound track (or not read yet)
                .help("Mute the Whole Video")
                Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom Out")
                    .disabled(model.zoom <= 1)
                Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom In")
                    .disabled(model.zoom >= 16)
            }
            .buttonStyle(.borderless)
            Spacer(minLength: 8)
            Text("Drag the yellow ends to trim \u{00B7} select a range, then Cut or Mute \u{00B7} Space plays")
                .lineLimit(1)
                .truncationMode(.head)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    static func speedLabel(_ speed: Double) -> String {
        let number = speed == speed.rounded() ? "\(Int(speed))" : "\(speed)"
        return String(localized: "Speed \(number)\u{00D7}")
    }

    private func exportOverlay(_ progress: Double) -> some View {
        ZStack {
            Color.black.opacity(0.35)
            VStack(spacing: 10) {
                Text("Exporting\u{2026}")
                ProgressView(value: progress)
                    .frame(width: 240)
                Button("Cancel") { model.cancelExport?() }
            }
            .padding(20)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// Diagonal stripes over a cut range.
private struct CutHatch: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 16
        }
        return path
    }
}

/// AppKit's player view without its controls (the timeline is the
/// control).
private struct TrimPlayerView: NSViewRepresentable {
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

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}

/// The filmstrip, the waveform, what is trimmed, cut and muted, the
/// selection, the handles and the playhead.
private struct TrimTimeline: View {
    @Bindable var model: TrimEditorModel

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, geometry.size.width * model.zoom)
            ScrollView(.horizontal, showsIndicators: model.zoom > 1) {
                TimelineContent(model: model, width: width, height: geometry.size.height - 8)
                    .frame(width: width, height: geometry.size.height - 8)
            }
        }
        .padding(.vertical, 8)
    }
}

private struct TimelineContent: View {
    @Bindable var model: TrimEditorModel
    let width: CGFloat
    let height: CGFloat
    @State private var dragStart: Double?

    private var duration: Double { max(model.duration, 0.001) }
    private var stripHeight: CGFloat { height * 0.6 }

    private func x(_ time: Double) -> CGFloat { CGFloat(time / duration) * width }
    private func time(_ x: CGFloat) -> Double { min(max(0, Double(x / width) * duration), duration) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 2) {
                filmstrip
                waveform
            }
            shading
            selectionBox
            playheadLine
            handle(isStart: true)
            handle(isStart: false)
        }
        .coordinateSpace(name: "timeline")
        .contentShape(Rectangle())
        .gesture(timelineDrag)
    }

    private var filmstrip: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, image in
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width / CGFloat(max(model.thumbnails.count, 1)), height: stripHeight)
                    .clipped()
            }
        }
        .frame(width: width, height: stripHeight, alignment: .leading)
        .background(Color.secondary.opacity(0.2))
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }

    private var waveform: some View {
        let peaks = model.peaks
        let muted = model.edits.mutedRanges
        let allMuted = model.edits.muted
        let total = duration
        return Canvas { context, size in
            // Muted: a red line under the range.
            for span in muted {
                let rect = CGRect(x: CGFloat(span.start / total) * size.width, y: size.height - 3, width: CGFloat(span.duration / total) * size.width, height: 3)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(.red.opacity(0.85)))
            }
            guard !peaks.isEmpty else { return }
            let step = size.width / CGFloat(peaks.count)
            var path = Path()
            for (index, peak) in peaks.enumerated() {
                let h = max(1, CGFloat(peak) * size.height)
                path.addRect(CGRect(x: CGFloat(index) * step, y: (size.height - h) / 2, width: max(step, 0.5), height: h))
            }
            context.fill(path, with: .color(allMuted ? .secondary.opacity(0.35) : AktarColor.signal.opacity(0.85)))
        }
        .frame(width: width, height: height - stripHeight - 2)
        .background(Color.secondary.opacity(0.1))
    }

    /// Trimmed ends dimmed; cuts dimmed with a red edge.
    private var shading: some View {
        let start = x(model.edits.start), end = x(model.edits.end)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.black.opacity(0.55))
                .frame(width: max(0, start), height: height)
            Rectangle().fill(Color.black.opacity(0.55))
                .frame(width: max(0, width - end), height: height)
                .offset(x: end)
            ForEach(model.edits.cuts, id: \.self) { cut in
                cutView(cut)
            }
        }
        .allowsHitTesting(false)
    }

    private func cutView(_ cut: TimeSpan) -> some View {
        Rectangle()
            .fill(Color.black.opacity(0.6))
            .overlay(CutHatch().stroke(Color.white.opacity(0.12), lineWidth: 6).clipped())
            .overlay(HStack { Color.red.frame(width: 1); Spacer(); Color.red.frame(width: 1) })
            .frame(width: max(2, x(cut.end) - x(cut.start)), height: height)
            .offset(x: x(cut.start))
    }

    @ViewBuilder
    private var selectionBox: some View {
        if let selection = model.selection {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.accentColor.opacity(0.25))
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.accentColor, lineWidth: 1.5))
                .frame(width: max(2, x(selection.end) - x(selection.start)), height: height)
                .offset(x: x(selection.start))
                .allowsHitTesting(false)
        }
    }

    private var playheadLine: some View {
        Rectangle()
            .fill(Color.white)
            .shadow(radius: 1)
            .frame(width: 2, height: height + 4)
            .offset(x: x(model.playhead) - 1, y: -2)
            .allowsHitTesting(false)
    }

    private func handle(isStart: Bool) -> some View {
        let position = x(isStart ? model.edits.start : model.edits.end)
        return RoundedRectangle(cornerRadius: 3)
            .fill(Color.yellow)
            .overlay(Image(systemName: "line.3.horizontal").rotationEffect(.degrees(90)).font(.system(size: 8)).foregroundStyle(.black.opacity(0.6)))
            .frame(width: 10, height: height)
            .offset(x: isStart ? position - 10 : position)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
                    .onChanged { value in
                        let t = time(value.location.x)
                        if isStart { model.dragTrim(start: t) } else { model.dragTrim(end: t) }
                    }
                    .onEnded { _ in model.commitTrim() }
            )
            .help(isStart ? "Drag to trim the start" : "Drag to trim the end")
    }

    private var timelineDrag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
            .onChanged { value in
                let now = time(value.location.x)
                if dragStart == nil { dragStart = time(value.startLocation.x) }
                guard let start = dragStart, abs(value.translation.width) > 3 else { return }
                model.selection = TimeSpan(start, now)
                model.seek(to: now)
            }
            .onEnded { value in
                if abs(value.translation.width) <= 3 { model.click(at: time(value.location.x)) }
                dragStart = nil
            }
    }
}
