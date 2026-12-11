import CoreGraphics
import Foundation

/// Settings > Recording (docs/screen-recording.md, part 1 "Options").
/// App-level, in UserDefaults; the overlay's toolbar changes the same
/// values.
enum RecordingSettings {
    enum Codec: String, CaseIterable, Identifiable, Sendable {
        case h264
        case hevc

        var id: String { rawValue }

        var title: String {
            switch self {
            case .h264: "MP4 (H.264)"
            case .hevc: "MP4 (HEVC)"
            }
        }
    }

    enum Quality: String, CaseIterable, Identifiable, Sendable {
        case standard
        case high

        var id: String { rawValue }

        var title: String {
            switch self {
            case .standard: String(localized: "Standard")
            case .high: String(localized: "High")
            }
        }
    }

    /// Video (MP4) or GIF (docs/recording-tools.md, part 1).
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case video
        case gif

        var id: String { rawValue }

        var title: String {
            switch self {
            case .video: String(localized: "Video (MP4)")
            case .gif: "GIF"
            }
        }
    }

    static let formatKey = "recordingFormat"
    static let gifFrameRateKey = "gifFrameRate"
    static let gifWidthKey = "gifWidth"
    static let gifHighQualityKey = "gifHighQuality"
    static let gifLoopsKey = "gifLoops"
    static let codecKey = "recordingCodec"
    static let frameRateKey = "recordingFrameRate"
    static let qualityKey = "recordingQuality"
    static let systemAudioKey = "recordingSystemAudio"
    static let microphoneKey = "recordingMicrophone"
    static let showsCursorKey = "recordingShowsCursor"
    static let uploadWhileRecordingKey = "recordingUploadWhileRecording"
    // Part 2 of docs/recording-tools.md: drawn by Aktar windows that are
    // in the recording. All off by default.
    static let webcamKey = "recordingWebcam"
    static let webcamSizeKey = "recordingWebcamSize"
    static let webcamShapeKey = "recordingWebcamShape"
    static let webcamCornerKey = "recordingWebcamCorner"
    static let showsClicksKey = "recordingShowsClicks"
    static let highlightsCursorKey = "recordingHighlightsCursor"
    static let showsKeysKey = "recordingShowsKeys"
    static let keysModeKey = "recordingKeysMode"

    static let frameRates = [30, 60, 120]

    static var codec: Codec {
        get { UserDefaults.standard.string(forKey: codecKey).flatMap(Codec.init(rawValue:)) ?? .h264 }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: codecKey) }
    }

    static var frameRate: Int {
        get { normalizedFrameRate(UserDefaults.standard.object(forKey: frameRateKey) as? Int) }
        set { UserDefaults.standard.set(normalizedFrameRate(newValue), forKey: frameRateKey) }
    }

    static func normalizedFrameRate(_ value: Int?) -> Int {
        guard let value, frameRates.contains(value) else { return 60 }
        return value
    }

    static var quality: Quality {
        get { UserDefaults.standard.string(forKey: qualityKey).flatMap(Quality.init(rawValue:)) ?? .standard }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: qualityKey) }
    }

    /// On by default.
    static var systemAudio: Bool {
        get { UserDefaults.standard.object(forKey: systemAudioKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: systemAudioKey) }
    }

    /// The microphone's unique ID (`AVCaptureDevice.uniqueID`); nil is off
    /// (the default).
    static var microphoneID: String? {
        get { UserDefaults.standard.string(forKey: microphoneKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue ?? "", forKey: microphoneKey) }
    }

    static var showsCursor: Bool {
        get { UserDefaults.standard.object(forKey: showsCursorKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showsCursorKey) }
    }

    /// Part 2: the bytes go up while recording. On by default.
    static var uploadWhileRecording: Bool {
        get { UserDefaults.standard.object(forKey: uploadWhileRecordingKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: uploadWhileRecordingKey) }
    }

    static var format: Format {
        get { UserDefaults.standard.string(forKey: formatKey).flatMap(Format.init(rawValue:)) ?? .video }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: formatKey) }
    }

    /// The GIF options of Settings > Recording.
    static var gif: GIFOptions {
        let defaults = UserDefaults.standard
        return GIFOptions(
            frameRate: defaults.object(forKey: gifFrameRateKey) as? Int,
            width: defaults.object(forKey: gifWidthKey) as? Int,
            highQuality: defaults.bool(forKey: gifHighQualityKey),
            loops: defaults.object(forKey: gifLoopsKey) as? Bool ?? true
        )
    }

    /// The camera's unique ID for the webcam bubble; nil is off.
    static var webcamID: String? {
        get { UserDefaults.standard.string(forKey: webcamKey).flatMap { $0.isEmpty ? nil : $0 } }
        set { UserDefaults.standard.set(newValue ?? "", forKey: webcamKey) }
    }

    static var webcamSize: WebcamBubble.Size {
        get { UserDefaults.standard.string(forKey: webcamSizeKey).flatMap(WebcamBubble.Size.init(rawValue:)) ?? .medium }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: webcamSizeKey) }
    }

    static var webcamShape: WebcamBubble.Shape {
        get { UserDefaults.standard.string(forKey: webcamShapeKey).flatMap(WebcamBubble.Shape.init(rawValue:)) ?? .round }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: webcamShapeKey) }
    }

    /// Where the bubble was last dragged to.
    static var webcamCorner: WebcamBubble.Corner {
        get { UserDefaults.standard.string(forKey: webcamCornerKey).flatMap(WebcamBubble.Corner.init(rawValue:)) ?? .bottomLeft }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: webcamCornerKey) }
    }

    static var showsClicks: Bool {
        get { UserDefaults.standard.bool(forKey: showsClicksKey) }
        set { UserDefaults.standard.set(newValue, forKey: showsClicksKey) }
    }

    static var highlightsCursor: Bool {
        get { UserDefaults.standard.bool(forKey: highlightsCursorKey) }
        set { UserDefaults.standard.set(newValue, forKey: highlightsCursorKey) }
    }

    /// Needs Input Monitoring, asked for when it's turned on.
    static var showsKeys: Bool {
        get { UserDefaults.standard.bool(forKey: showsKeysKey) }
        set { UserDefaults.standard.set(newValue, forKey: showsKeysKey) }
    }

    static var keysMode: KeystrokeFormatter.Mode {
        get { UserDefaults.standard.string(forKey: keysModeKey).flatMap(KeystrokeFormatter.Mode.init(rawValue:)) ?? .shortcuts }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: keysModeKey) }
    }

    /// What one recording is made with, read once when it starts.
    static func current(codecOverride: Codec? = nil) -> RecordingOptions {
        let format = format
        // A GIF has no sound.
        return RecordingOptions(
            format: format,
            codec: codecOverride ?? codec,
            frameRate: frameRate,
            quality: quality,
            systemAudio: format == .gif ? false : systemAudio,
            microphoneID: format == .gif ? nil : microphoneID,
            showsCursor: showsCursor,
            webcamID: webcamID,
            webcamSize: webcamSize,
            webcamShape: webcamShape,
            showsClicks: showsClicks,
            highlightsCursor: highlightsCursor,
            showsKeys: showsKeys,
            keysMode: keysMode
        )
    }
}

struct RecordingOptions: Equatable, Sendable {
    var format: RecordingSettings.Format = .video
    var codec: RecordingSettings.Codec
    var frameRate: Int
    var quality: RecordingSettings.Quality
    var systemAudio: Bool
    var microphoneID: String?
    var showsCursor: Bool
    // Part 2 (docs/recording-tools.md).
    var webcamID: String?
    var webcamSize: WebcamBubble.Size = .medium
    var webcamShape: WebcamBubble.Shape = .round
    var showsClicks = false
    var highlightsCursor = false
    var showsKeys = false
    var keysMode: KeystrokeFormatter.Mode = .shortcuts

    var hasAudio: Bool { systemAudio || microphoneID != nil }

    /// Something is drawn over the screen by Aktar for the recording.
    var hasEffects: Bool { showsClicks || highlightsCursor || showsKeys }
}

/// The GIF settings (docs/recording-tools.md, part 1 "Options"), read
/// leniently: odd values are the defaults.
struct GIFOptions: Equatable, Sendable {
    static let frameRates = [10, 15, 20, 25]
    /// 0 is the source's own width.
    static let widths = [0, 1280, 960, 640, 480]
    /// Longer GIFs ask first.
    static let longSeconds = 60.0
    /// The encoder stops past this.
    static let maximumBytes: UInt64 = 100_000_000

    var frameRate: Int
    var width: Int
    var highQuality: Bool
    var loops: Bool

    init(frameRate: Int? = nil, width: Int? = nil, highQuality: Bool = false, loops: Bool = true) {
        self.frameRate = frameRate.flatMap { Self.frameRates.contains($0) ? $0 : nil } ?? 15
        self.width = width.flatMap { Self.widths.contains($0) ? $0 : nil } ?? 960
        self.highQuality = highQuality
        self.loops = loops
    }

    /// `Screen Recording ... .mp4` becomes `Screen Recording ... .gif`.
    static func filename(forVideo name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        return (base.isEmpty ? "Recording" : base) + ".gif"
    }

    /// Whether a video this long asks before it's made into a GIF.
    static func asksFirst(seconds: Double) -> Bool {
        seconds > longSeconds
    }

    static func widthTitle(_ width: Int) -> String {
        width == 0 ? String(localized: "Original") : String(localized: "\(width) px")
    }
}

/// The numbers behind a recording; no AVFoundation, so they're tested.
enum RecordingMath {
    /// Longest side of a recording; bigger areas are scaled down.
    static let maxLongEdge = 3840

    /// The video's size for an area of `pixels`: scaled down to 4K on the
    /// longest side, both sides even (H.264 and HEVC need it), at least 2.
    static func outputSize(pixels: CGSize) -> (width: Int, height: Int) {
        var width = max(pixels.width, 2), height = max(pixels.height, 2)
        let long = max(width, height)
        if long > CGFloat(maxLongEdge) {
            let factor = CGFloat(maxLongEdge) / long
            width *= factor
            height *= factor
        }
        func even(_ value: CGFloat) -> Int { max(2, Int(value.rounded(.down)) & ~1) }
        return (even(width), even(height))
    }

    /// Average bitrate: bits per pixel per frame (Standard 0.07, High
    /// 0.15), HEVC 60% of H.264. At least 1 Mbit/s.
    static func bitrate(width: Int, height: Int, frameRate: Int, quality: RecordingSettings.Quality, codec: RecordingSettings.Codec) -> Int {
        let bitsPerPixel = quality == .high ? 0.15 : 0.07
        var value = Double(width * height * frameRate) * bitsPerPixel
        if codec == .hevc { value *= 0.6 }
        return max(1_000_000, Int(value.rounded()))
    }

    /// The frame rates a display can show: 120 only when it refreshes at
    /// 120 Hz or more (ProMotion). `refreshRate` 0 (unknown) is 60.
    static func frameRates(refreshRate: Double) -> [Int] {
        let rate = refreshRate > 0 ? refreshRate : 60
        return RecordingSettings.frameRates.filter { Double($0) <= rate + 1 || $0 <= 60 }
    }

    /// The frame rate to use: the setting, or the highest the display
    /// allows below it.
    static func frameRate(_ wanted: Int, refreshRate: Double) -> Int {
        frameRates(refreshRate: refreshRate).last { $0 <= wanted } ?? 30
    }

    /// `Screen Recording 2026-12-09 at 14.03.12.mp4`, like macOS names its
    /// own (English, local time).
    static func filename(for date: Date, fileExtension: String = "mp4") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Screen Recording \(formatter.string(from: date)).\(fileExtension)"
    }

    /// `1:05`, `12:30`, `1:02:03` for the control bar and the menu bar.
    static func elapsedLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, rest) }
        return String(format: "%d:%02d", minutes, rest)
    }

    /// A recording ends by itself below this much free disk space.
    static let minimumFreeBytes: Int64 = 1_000_000_000
}

/// Timestamps of a recording with pauses taken out, so the file has no
/// gap: every sample after a pause is moved back by the time paused.
/// Times are seconds of the host clock (what the capture buffers carry).
struct RecordingClock: Equatable, Sendable {
    private(set) var startedAt: Double?
    private(set) var pausedAt: Double?
    /// Time spent paused so far.
    private(set) var pausedTotal: Double = 0

    var isPaused: Bool { pausedAt != nil }

    /// The first video frame starts the recording.
    mutating func start(at time: Double) {
        if startedAt == nil { startedAt = time }
    }

    mutating func pause(at time: Double) {
        guard startedAt != nil, pausedAt == nil else { return }
        pausedAt = time
    }

    mutating func resume(at time: Double) {
        guard let pausedAt else { return }
        pausedTotal += max(0, time - pausedAt)
        self.pausedAt = nil
    }

    /// Where a sample taken at `time` goes in the file (seconds from the
    /// start), or nil when it's dropped: before the start, or while paused.
    func position(of time: Double) -> Double? {
        guard let startedAt, time >= startedAt else { return nil }
        if let pausedAt, time >= pausedAt { return nil }
        return time - startedAt - pausedTotal
    }

    /// Seconds recorded, as of `now` (stops counting while paused).
    func elapsed(now: Double) -> Double {
        guard let startedAt else { return 0 }
        let end = pausedAt ?? now
        return max(0, end - startedAt - pausedTotal)
    }
}

/// Mixes the system audio and the microphone into one stereo track:
/// browsers play only an MP4's first audio track, so two tracks would
/// lose one of them. Samples are Float32 interleaved stereo at
/// `sampleRate`, placed by their position on the recording's timeline;
/// what one source hasn't delivered is silence.
struct AudioMixTimeline: Sendable {
    let sampleRate: Double
    let channels = 2
    /// The first frame not handed out yet.
    private(set) var readFrame: Int64 = 0
    /// Summed samples from `readFrame` on.
    private var buffer: [Float] = []

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    /// Adds `samples` (interleaved stereo) that start at `position`
    /// seconds of the recording. Anything before what was already handed
    /// out is dropped.
    mutating func add(_ samples: [Float], at position: Double) {
        guard !samples.isEmpty else { return }
        var startFrame = Int64((position * sampleRate).rounded())
        var source = samples[...]
        if startFrame < readFrame {
            let skip = Int(readFrame - startFrame) * channels
            guard skip < source.count else { return }
            source = source.dropFirst(skip)
            startFrame = readFrame
        }
        let offset = Int(startFrame - readFrame) * channels
        let needed = offset + source.count
        if buffer.count < needed { buffer.append(contentsOf: repeatElement(0, count: needed - buffer.count)) }
        for (index, value) in source.enumerated() {
            buffer[offset + index] += value
        }
    }

    /// The mixed frames up to `position` seconds (silence where nothing
    /// arrived), clipped to -1...1; returns the first frame's index too.
    mutating func take(upTo position: Double) -> (startFrame: Int64, samples: [Float]) {
        let endFrame = Int64((position * sampleRate).rounded(.down))
        let start = readFrame
        guard endFrame > readFrame else { return (start, []) }
        let count = Int(endFrame - readFrame) * channels
        if buffer.count < count { buffer.append(contentsOf: repeatElement(0, count: count - buffer.count)) }
        let out = buffer[0 ..< count].map { min(1, max(-1, $0)) }
        buffer.removeFirst(count)
        readFrame = endFrame
        return (start, out)
    }
}
