import AVFoundation
import CoreMedia
import UniformTypeIdentifiers

/// Writes a recording as a fragmented MP4 (docs/screen-recording.md, "The
/// file"): an init segment, then fragments of about 2 seconds. Each piece
/// is appended to the file as soon as the encoder hands it over, and
/// passed to `onSegment` too (upload while recording, part 2), so the
/// bytes on disk and the bytes uploaded are the same.
///
/// Every call is serialized on its own queue; capture callbacks may come
/// from any thread.
final class FragmentedMP4Writer: NSObject, AVAssetWriterDelegate, @unchecked Sendable {
    enum WriterError: LocalizedError {
        case cannotStart(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .cannotStart(let reason): String(localized: "The recording couldn\u{2019}t start: \(reason)")
            case .failed(let reason): String(localized: "The recording failed: \(reason)")
            }
        }
    }

    /// A piece of the file: the init segment first (`isFirst`), then the
    /// fragments in order.
    typealias SegmentHandler = @Sendable (_ data: Data, _ isFirst: Bool) -> Void

    static let segmentSeconds = 2.0
    static let sampleRate = 48_000.0
    private static let timescale: CMTimeScale = 90_000
    /// Audio is handed to the encoder this far behind the newest video
    /// frame, so a late buffer from the other source still gets mixed in.
    private static let audioLatency = 0.25

    let fileURL: URL
    let width: Int
    let height: Int
    private let options: RecordingOptions
    private let onSegment: SegmentHandler?
    private let queue = DispatchQueue(label: "com.getaktar.recording.writer")
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let handle: FileHandle
    private var clock = RecordingClock()
    private var mixer = AudioMixTimeline(sampleRate: FragmentedMP4Writer.sampleRate)
    private var lastVideoPosition: Double = 0
    /// The latest frame that came in, also one the encoder had no room
    /// for: the recording lasts until then (the last written frame stays
    /// on screen), so dropped frames at the end don't shorten it.
    private var lastSeenPosition: Double = 0
    private var sessionStarted = false
    private var finished = false
    private var segmentsWritten = 0
    private var microphoneMuted = false
    private(set) var bytesWritten: Int64 = 0
    private var writeError: Error?
    private lazy var audioFormat: CMAudioFormatDescription? = Self.makeAudioFormat()
    private var converters: [AudioSource: (AVAudioFormat, AVAudioConverter)] = [:]

    enum AudioSource: Hashable, Sendable {
        case system, microphone
    }

    init(fileURL: URL, width: Int, height: Int, options: RecordingOptions, onSegment: SegmentHandler?) throws {
        self.fileURL = fileURL
        self.width = width
        self.height = height
        self.options = options
        self.onSegment = onSegment
        writer = AVAssetWriter(contentType: UTType.mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(seconds: Self.segmentSeconds, preferredTimescale: 1)
        writer.initialSegmentStartTime = .zero

        let bitrate = RecordingMath.bitrate(width: width, height: height, frameRate: options.frameRate, quality: options.quality, codec: options.codec)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: options.frameRate,
            // A key frame at least every segment, so every fragment starts
            // with one.
            AVVideoMaxKeyFrameIntervalDurationKey: Self.segmentSeconds,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if options.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: options.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: compression,
        ]
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        guard writer.canAdd(videoInput) else { throw WriterError.cannotStart("video") }
        writer.add(videoInput)

        if options.hasAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: Self.sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw WriterError.cannotStart("audio") }
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }

        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        handle = try FileHandle(forWritingTo: fileURL)
        super.init()
        writer.delegate = self
        guard writer.startWriting() else {
            try? handle.close()
            throw WriterError.cannotStart(writer.error?.localizedDescription ?? "")
        }
    }

    // MARK: - Samples

    /// A screen frame; its time is the host clock's, like every capture
    /// buffer's.
    func appendVideo(_ sample: CMSampleBuffer) {
        // Capture buffers aren't written to after they're delivered.
        nonisolated(unsafe) let sample = sample
        queue.async { [self] in
            guard !finished, writeError == nil else { return }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite else { return }
            clock.start(at: time)
            guard let position = clock.position(of: time) else { return }
            if !sessionStarted {
                writer.startSession(atSourceTime: .zero)
                sessionStarted = true
            }
            guard position > lastVideoPosition || lastVideoPosition == 0 && position == 0 else { return }
            lastSeenPosition = max(lastSeenPosition, position)
            guard videoInput.isReadyForMoreMediaData, let retimed = Self.retimed(sample, at: position) else { return }
            if videoInput.append(retimed) {
                lastVideoPosition = position
                drainAudio(upTo: position - Self.audioLatency)
            } else {
                fail()
            }
        }
    }

    /// Audio from the system or the microphone; converted to the mix's
    /// format and placed on the timeline.
    func appendAudio(_ sample: CMSampleBuffer, from source: AudioSource) {
        guard audioInput != nil else { return }
        nonisolated(unsafe) let sample = sample
        queue.async { [self] in
            guard !finished, writeError == nil, sessionStarted else { return }
            if source == .microphone, microphoneMuted { return }
            let time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            guard time.isFinite, let position = clock.position(of: time),
                  let samples = convert(sample, from: source) else { return }
            mixer.add(samples, at: position)
        }
    }

    /// The control bar's microphone button: muted, its samples are left
    /// out (silence in the mix).
    func setMicrophoneMuted(_ muted: Bool) {
        queue.async { [self] in microphoneMuted = muted }
    }

    func pause() {
        let now = Self.hostSeconds()
        queue.async { [self] in clock.pause(at: now) }
    }

    func resume() {
        let now = Self.hostSeconds()
        queue.async { [self] in clock.resume(at: now) }
    }

    /// Seconds recorded so far.
    func elapsed() -> Double {
        let now = Self.hostSeconds()
        return queue.sync { clock.elapsed(now: now) }
    }

    var hasFrames: Bool { queue.sync { sessionStarted } }

    /// Closes the file; the last fragment goes to `onSegment` before this
    /// returns. Returns the recording's length in seconds.
    func finish() async throws -> Double {
        let duration: Double = try queue.sync {
            let end = max(lastVideoPosition, lastSeenPosition)
            guard !finished else { return end }
            finished = true
            if let writeError { throw writeError }
            guard sessionStarted else { throw WriterError.failed(String(localized: "no frames were recorded")) }
            drainAudio(upTo: end)
            videoInput.markAsFinished()
            audioInput?.markAsFinished()
            writer.endSession(atSourceTime: CMTime(seconds: end, preferredTimescale: Self.timescale))
            return end
        }
        await writer.finishWriting()
        try? handle.close()
        if writer.status == .failed {
            throw WriterError.failed(writer.error?.localizedDescription ?? "")
        }
        if let writeError { throw writeError }
        return duration
    }

    /// Throws away what was written (Cancel, Restart).
    func discard() {
        queue.sync {
            finished = true
            if writer.status == .writing { writer.cancelWriting() }
        }
        try? handle.close()
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: - AVAssetWriterDelegate

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData segmentData: Data, segmentType: AVAssetSegmentType) {
        do {
            try handle.write(contentsOf: segmentData)
            bytesWritten += Int64(segmentData.count)
        } catch {
            writeError = error
            return
        }
        let isFirst = segmentsWritten == 0
        segmentsWritten += 1
        onSegment?(segmentData, isFirst)
    }

    // MARK: - Helpers

    private func fail() {
        writeError = writer.error ?? WriterError.failed("")
    }

    private func drainAudio(upTo position: Double) {
        guard let audioInput, position > 0 else { return }
        let (startFrame, samples) = mixer.take(upTo: position)
        guard !samples.isEmpty, audioInput.isReadyForMoreMediaData,
              let buffer = makeAudioBuffer(samples, startFrame: startFrame) else { return }
        if !audioInput.append(buffer) { fail() }
    }

    static func hostSeconds() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    private static func retimed(_ sample: CMSampleBuffer, at position: Double) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(seconds: position, preferredTimescale: timescale),
            decodeTimeStamp: .invalid
        )
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy)
        return status == noErr ? copy : nil
    }

    /// Float32 interleaved stereo at 48 kHz, the mix's format.
    private static let mixFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: true)!

    private static func makeAudioFormat() -> CMAudioFormatDescription? {
        var description: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: mixFormat.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        return status == noErr ? description : nil
    }

    /// A capture buffer's audio as the mix's samples.
    private func convert(_ sample: CMSampleBuffer, from source: AudioSource) -> [Float]? {
        guard let description = CMSampleBufferGetFormatDescription(sample),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { return nil }
        var asbd = streamDescription.pointee
        guard let sourceFormat = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frames) else { return nil }
        input.frameLength = frames
        let copied = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList)
        guard copied == noErr else { return nil }

        let converter: AVAudioConverter
        if let cached = converters[source], cached.0 == sourceFormat {
            converter = cached.1
        } else {
            guard let made = AVAudioConverter(from: sourceFormat, to: Self.mixFormat) else { return nil }
            converters[source] = (sourceFormat, made)
            converter = made
        }
        let ratio = Self.sampleRate / sourceFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(frames) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.mixFormat, frameCapacity: capacity) else { return nil }
        var given = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if given {
                outStatus.pointee = .noDataNow
                return nil
            }
            given = true
            outStatus.pointee = .haveData
            return input
        }
        guard status != .error, let data = output.floatChannelData else { return nil }
        let count = Int(output.frameLength) * 2
        return Array(UnsafeBufferPointer(start: data[0], count: count))
    }

    private func makeAudioBuffer(_ samples: [Float], startFrame: Int64) -> CMSampleBuffer? {
        guard let audioFormat else { return nil }
        let frames = samples.count / 2
        let byteCount = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount, blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return nil }
        let copied = samples.withUnsafeBytes { bytes in
            CMBlockBufferReplaceDataBytes(with: bytes.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard copied == noErr else { return nil }
        var buffer: CMSampleBuffer?
        let time = CMTime(value: startFrame, timescale: CMTimeScale(Self.sampleRate))
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: audioFormat, sampleCount: frames, presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer)
        return status == noErr ? buffer : nil
    }
}
