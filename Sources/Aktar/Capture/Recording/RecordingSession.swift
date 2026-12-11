import AppKit
import AVFoundation
import Observation

/// One screen recording from start to the captures folder
/// (docs/screen-recording.md, part 1 "While recording"). Only one runs at
/// a time; `current` is it.
@MainActor
@Observable
final class RecordingSession {
    enum State: Equatable {
        case preparing, recording, paused, stopping, finished, failed
    }

    private(set) static var current: RecordingSession? {
        didSet { RecordingStatus.shared.isRecording = current != nil }
    }

    /// Observable (the panel's Record / Stop reads it).
    static var isRecording: Bool { RecordingStatus.shared.isRecording }

    private(set) var state: State = .preparing
    /// Seconds recorded, refreshed twice a second for the controls.
    private(set) var elapsed: Double = 0
    let target: RecordingTarget
    let options: RecordingOptions
    let captureID = UUID()
    let startedAt = Date.now

    @ObservationIgnored private let paste: PasteRequest?
    @ObservationIgnored private var recorder: ScreenRecorder?
    /// Part 2: the parts going up while recording, when it applies.
    @ObservationIgnored private var live: LiveRecordingUpload?
    @ObservationIgnored private var controls: RecordingControls?
    /// Webcam, clicks, cursor highlight, keys (docs/recording-tools.md).
    @ObservationIgnored private var effects: RecordingEffects?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private weak var appState: AppState?
    /// The client that started it through the local API, for the
    /// notification ("<name> is recording the screen"); nil from the UI.
    @ObservationIgnored let requestedBy: String?
    /// Called when the recording is in the captures folder (or failed),
    /// for the local API's stop.
    @ObservationIgnored var onFinish: ((Result<CapturesFolder.Capture, Error>) -> Void)?
    /// Ends it by itself after this many seconds (local API).
    @ObservationIgnored var maxSeconds: Double?

    private var fileURL: URL {
        CaptureCenter.shared.folder.folder(for: captureID).appendingPathComponent(CapturesFolder.recordingName)
    }

    private init(target: RecordingTarget, options: RecordingOptions, paste: PasteRequest?, appState: AppState, requestedBy: String?) {
        self.target = target
        self.options = options
        self.paste = paste
        self.appState = appState
        self.requestedBy = requestedBy
    }

    // MARK: - Starting

    /// Starts recording `target`; nil when one is already running or it
    /// couldn't start (the error is shown, or returned to `onError`).
    @discardableResult
    /// `audio` (the local API): false records no sound, true the system's
    /// and the microphone set in Settings; nil follows Settings.
    /// `webcam`, `clicks`, `keys` (the local API): override Settings;
    /// keys only when Input Monitoring is already given.
    /// `format` (the local API): GIF or video, overriding Settings.
    static func start(target: RecordingTarget, paste: PasteRequest?, appState: AppState, requestedBy: String? = nil, maxSeconds: Double? = nil, audio: Bool? = nil, format: RecordingSettings.Format? = nil, webcam: Bool? = nil, clicks: Bool? = nil, keys: Bool? = nil, onError: ((Error) -> Void)? = nil) async -> RecordingSession? {
        guard current == nil else {
            NSSound.beep()
            return nil
        }
        var options = RecordingSettings.current()
        if audio == false {
            options.systemAudio = false
            options.microphoneID = nil
        } else if audio == true {
            options.systemAudio = true
        }
        if let format { options.format = format }
        if options.format == .gif {
            // A GIF has no sound.
            options.systemAudio = false
            options.microphoneID = nil
        }
        if let webcam {
            options.webcamID = webcam ? (options.webcamID ?? CameraPermission.devices().first?.uniqueID) : nil
        }
        if let clicks { options.showsClicks = clicks }
        if let keys { options.showsKeys = keys }
        if options.microphoneID != nil, !(await MicrophonePermission.ensure()) {
            options.microphoneID = nil
        }
        let session = RecordingSession(target: target, options: options, paste: paste, appState: appState, requestedBy: requestedBy)
        session.maxSeconds = maxSeconds
        current = session
        do {
            try await session.begin()
            return session
        } catch {
            current = nil
            session.controls?.close()
            session.effects?.close()
            try? FileManager.default.removeItem(at: CaptureCenter.shared.folder.folder(for: session.captureID))
            if let onError { onError(error) } else { showError(error) }
            return nil
        }
    }

    private func begin() async throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var onSegment: FragmentedMP4Writer.SegmentHandler?
        // A GIF recording's bytes aren't the final file: no upload while
        // recording (docs/recording-tools.md, part 1).
        if requestedBy == nil, options.format == .video, let appState, let plan = LiveRecordingUpload.plan(filename: RecordingMath.filename(for: startedAt), appState: appState) {
            let live = LiveRecordingUpload(plan: plan, fileURL: fileURL)
            self.live = live
            onSegment = { data, _ in
                let count = data.count
                Task { await live.written(count) }
            }
            Task { await live.start() }
        }
        let effects = await RecordingEffects.make(target: target, options: options)
        self.effects = effects
        let recorder = try await ScreenRecorder.make(target: target, options: options, fileURL: fileURL, includedWindowIDs: effects?.windowIDs ?? [], onSegment: onSegment)
        recorder.onStreamStopped = { [weak self] _ in
            Task { @MainActor in self?.stop(reason: String(localized: "The window being recorded closed.")) }
        }
        self.recorder = recorder
        let controls = RecordingControls(session: self, area: recorder.screenFrame)
        if effects?.webcamOutside == true {
            controls.note = String(localized: "The camera has no room in the area, so it\u{2019}s not in the recording.")
        }
        self.controls = controls
        controls.show()
        try await recorder.start()
        state = .recording
        if let requestedBy {
            NotificationService.notify(title: String(localized: "\(requestedBy) is recording the screen"), body: String(localized: "Stop it from Aktar\u{2019}s menu bar item."))
        }
        startTicker()
    }

    private func startTicker() {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        guard state == .recording || state == .paused, let recorder else { return }
        elapsed = recorder.writer.elapsed()
        controls?.update()
        if let maxSeconds, elapsed >= maxSeconds {
            stop()
            return
        }
        if Self.freeDiskBytes(at: fileURL) < RecordingMath.minimumFreeBytes {
            stop(reason: String(localized: "The disk is almost full."))
        }
    }

    // MARK: - Controls

    func togglePause() {
        switch state {
        case .recording:
            recorder?.writer.pause()
            state = .paused
        case .paused:
            recorder?.writer.resume()
            state = .recording
        default:
            return
        }
        controls?.update()
    }

    /// Stop: the file is closed and goes on to "After a capture".
    /// `reason`: it ended by itself (shown in the notification).
    func stop(reason: String? = nil) {
        guard state == .recording || state == .paused else { return }
        state = .stopping
        ticker?.cancel()
        controls?.close()
        effects?.close()
        Task { await finish(reason: reason) }
    }

    func setMicrophoneMuted(_ muted: Bool) {
        recorder?.writer.setMicrophoneMuted(muted)
    }

    /// Throws it away; asks first past 10 seconds unless `confirmed`.
    func cancel(confirmed: Bool = false) {
        guard state == .recording || state == .paused || state == .preparing else { return }
        if !confirmed, elapsed > 10 {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = String(localized: "Discard this recording?")
            alert.informativeText = String(localized: "\(RecordingMath.elapsedLabel(elapsed)) of recording will be thrown away.")
            alert.addButton(withTitle: String(localized: "Discard"))
            alert.addButton(withTitle: String(localized: "Keep Recording"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        state = .failed
        ticker?.cancel()
        controls?.close()
        effects?.close()
        Task {
            await recorder?.stop()
            await live?.abort()
            recorder?.writer.discard()
            try? FileManager.default.removeItem(at: CaptureCenter.shared.folder.folder(for: captureID))
            end(.failure(CancellationError()))
        }
    }

    /// Throws away what was recorded and starts again on the same target.
    func restart() {
        guard state == .recording || state == .paused, let appState else { return }
        let target = target, paste = paste
        cancel(confirmed: true)
        Task {
            // Let the old stream let go of the display first.
            try? await Task.sleep(for: .milliseconds(300))
            await Self.start(target: target, paste: paste, appState: appState)
        }
    }

    // MARK: - Finishing

    private func finish(reason: String?) async {
        guard let recorder else { return }
        await recorder.stop()
        do {
            _ = try await recorder.writer.finish()
            // Names the upload: the same second as the key made at the start.
            try? FileManager.default.setAttributes([.creationDate: startedAt], ofItemAtPath: fileURL.path)
            let poster = await Self.poster(of: fileURL)
            let capture = try CaptureCenter.shared.folder.add(recording: fileURL, poster: poster ?? Data(), id: captureID)
            CaptureCenter.shared.refresh()
            let handedOver = await live?.finish(finalURL: capture.recordingURL)
            state = .finished
            if let reason {
                NotificationService.notify(title: String(localized: "Recording stopped"), body: reason)
            }
            // A recording someone is waiting for (the local API) is uploaded
            // by them; read before end() clears onFinish.
            let awaited = onFinish != nil
            end(.success(capture))
            guard !awaited else { return }
            if options.format == .gif {
                // Record as GIF: the GIF is made from the recording, then
                // "After a capture" handles it.
                let id = captureID, paste = paste
                Task {
                    do {
                        try await CaptureCenter.shared.makeCaptureGIF(id)
                        CaptureCenter.shared.runDefaultAction(id, paste: paste, frame: nil)
                    } catch {
                        GIFTasks.showError(error)
                        // The recording is kept: Recent Captures has it.
                        if !(error is CancellationError) { QuickAccessController.shared.show(captureID: id) }
                    }
                }
            } else if let handedOver {
                // Its link is copied as soon as the job starts; only the
                // last part is left to send.
                CaptureCenter.shared.upload(captureID, paste: paste, multipartSession: handedOver)
            } else {
                CaptureCenter.shared.runDefaultAction(captureID, paste: paste, frame: nil)
            }
        } catch {
            state = .failed
            await live?.abort()
            try? FileManager.default.removeItem(at: CaptureCenter.shared.folder.folder(for: captureID))
            let awaited = onFinish != nil
            end(.failure(error))
            if !awaited { Self.showError(error) }
        }
    }

    private func end(_ result: Result<CapturesFolder.Capture, Error>) {
        if Self.current === self { Self.current = nil }
        onFinish?(result)
        onFinish = nil
    }

    /// The first frame as a PNG, for thumbnails.
    private static func poster(of url: URL) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        guard let image = try? await generator.image(at: .zero).image else { return nil }
        return CaptureImageIO.data(image)
    }

    private static func freeDiskBytes(at url: URL) -> Int64 {
        let values = try? url.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }

    private static func showError(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Recording couldn\u{2019}t start")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}

/// Whether a recording runs, for SwiftUI views.
@MainActor
@Observable
final class RecordingStatus {
    static let shared = RecordingStatus()
    var isRecording = false
}

/// Microphone access, asked the first time the microphone is used.
enum MicrophonePermission {
    static func ensure() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// The microphones to pick from.
    static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }
}
