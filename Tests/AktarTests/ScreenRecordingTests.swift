import AVFoundation
import CoreMedia
import XCTest

/// docs/screen-recording.md, part 1: the numbers (size, bitrate, frame
/// rates, names), pauses taken out of the timeline, the audio mix, and
/// the fragmented MP4 writer fed with generated frames and audio.
final class ScreenRecordingTests: XCTestCase {
    // MARK: - Math

    func testSizeIsEvenAndCappedAt4K() {
        XCTAssertTrue(RecordingMath.outputSize(pixels: CGSize(width: 1001, height: 601)) == (1000, 600))
        let big = RecordingMath.outputSize(pixels: CGSize(width: 6016, height: 3384))
        XCTAssertEqual(big.width, 3840)
        XCTAssertEqual(big.height % 2, 0)
        XCTAssertLessThanOrEqual(big.height, 2160)
        XCTAssertTrue(RecordingMath.outputSize(pixels: CGSize(width: 1, height: 0)) == (2, 2))
    }

    func testBitrateFollowsQualityAndCodec() {
        let standard = RecordingMath.bitrate(width: 1920, height: 1080, frameRate: 60, quality: .standard, codec: .h264)
        XCTAssertEqual(standard, Int((1920.0 * 1080 * 60 * 0.07).rounded()))
        let high = RecordingMath.bitrate(width: 1920, height: 1080, frameRate: 60, quality: .high, codec: .h264)
        XCTAssertGreaterThan(high, standard * 2)
        let hevc = RecordingMath.bitrate(width: 1920, height: 1080, frameRate: 60, quality: .standard, codec: .hevc)
        XCTAssertEqual(hevc, Int((1920.0 * 1080 * 60 * 0.07 * 0.6).rounded()))
        XCTAssertEqual(RecordingMath.bitrate(width: 100, height: 100, frameRate: 30, quality: .standard, codec: .h264), 1_000_000)
    }

    func testFrameRatesNeedAFastDisplayFor120() {
        XCTAssertEqual(RecordingMath.frameRates(refreshRate: 60), [30, 60])
        XCTAssertEqual(RecordingMath.frameRates(refreshRate: 0), [30, 60])
        XCTAssertEqual(RecordingMath.frameRates(refreshRate: 120), [30, 60, 120])
        XCTAssertEqual(RecordingMath.frameRate(120, refreshRate: 60), 60)
        XCTAssertEqual(RecordingMath.frameRate(120, refreshRate: 120), 120)
        XCTAssertEqual(RecordingMath.frameRate(30, refreshRate: 120), 30)
    }

    func testFilenameAndElapsedLabel() {
        var components = DateComponents()
        components.year = 2026; components.month = 12; components.day = 9
        components.hour = 14; components.minute = 3; components.second = 12
        let date = Calendar.current.date(from: components)!
        XCTAssertEqual(RecordingMath.filename(for: date), "Screen Recording 2026-12-09 at 14.03.12.mp4")
        XCTAssertEqual(RecordingMath.elapsedLabel(65), "1:05")
        XCTAssertEqual(RecordingMath.elapsedLabel(750.9), "12:30")
        XCTAssertEqual(RecordingMath.elapsedLabel(3723), "1:02:03")
        XCTAssertEqual(RecordingMath.elapsedLabel(-3), "0:00")
    }

    func testSettingsReadOddValuesAsDefaults() {
        XCTAssertEqual(RecordingSettings.normalizedFrameRate(nil), 60)
        XCTAssertEqual(RecordingSettings.normalizedFrameRate(45), 60)
        XCTAssertEqual(RecordingSettings.normalizedFrameRate(120), 120)
    }

    // MARK: - Clock

    func testPausesAreTakenOut() {
        var clock = RecordingClock()
        XCTAssertNil(clock.position(of: 100))
        clock.start(at: 100)
        clock.start(at: 105) // only the first frame starts it
        XCTAssertEqual(clock.position(of: 100), 0)
        XCTAssertEqual(clock.position(of: 103), 3)
        XCTAssertNil(clock.position(of: 99))
        clock.pause(at: 104)
        XCTAssertTrue(clock.isPaused)
        XCTAssertNil(clock.position(of: 104.5))
        XCTAssertEqual(clock.elapsed(now: 200), 4)
        clock.resume(at: 110)
        XCTAssertEqual(clock.position(of: 111), 5)
        XCTAssertEqual(clock.elapsed(now: 112), 6)
        clock.pause(at: 120)
        clock.resume(at: 121)
        XCTAssertEqual(clock.position(of: 122), 15)
    }

    func testResumeWithoutPauseChangesNothing() {
        var clock = RecordingClock()
        clock.start(at: 10)
        clock.resume(at: 20)
        XCTAssertEqual(clock.position(of: 30), 20)
    }

    // MARK: - Audio mix

    func testTwoSourcesAreSummedAndClipped() {
        var mix = AudioMixTimeline(sampleRate: 10)
        // 1 s = 10 frames of stereo.
        mix.add(Array(repeating: 0.5, count: 20), at: 0)
        mix.add(Array(repeating: 0.75, count: 10), at: 0.5)
        let out = mix.take(upTo: 1)
        XCTAssertEqual(out.startFrame, 0)
        XCTAssertEqual(out.samples.count, 20)
        XCTAssertEqual(Array(out.samples[0 ..< 10]), Array(repeating: 0.5, count: 10))
        XCTAssertEqual(Array(out.samples[10 ..< 20]), Array(repeating: 1, count: 10))
    }

    func testMissingAudioIsSilenceAndLateAudioIsDropped() {
        var mix = AudioMixTimeline(sampleRate: 10)
        let first = mix.take(upTo: 0.5)
        XCTAssertEqual(first.samples, Array(repeating: 0, count: 10))
        // Starts 0.2 s before what was handed out: only the rest is kept.
        mix.add(Array(repeating: 0.25, count: 8), at: 0.3)
        let second = mix.take(upTo: 1)
        XCTAssertEqual(second.startFrame, 5)
        XCTAssertEqual(Array(second.samples[0 ..< 4]), Array(repeating: 0.25, count: 4))
        XCTAssertEqual(Array(second.samples[4...]), Array(repeating: 0, count: 6))
        XCTAssertEqual(mix.take(upTo: 1).samples, [])
    }

    // MARK: - Writer

    private func options(audio: Bool) -> RecordingOptions {
        RecordingOptions(codec: .h264, frameRate: 30, quality: .standard, systemAudio: audio, microphoneID: nil, showsCursor: true)
    }

    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString).mp4")
    }

    func testWriterMakesAPlayableFragmentedMP4WithTheSameBytesAsItsSegments() async throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let collected = SegmentCollector()
        let writer = try FragmentedMP4Writer(fileURL: url, width: 320, height: 240, options: options(audio: true), onSegment: { data, isFirst in
            collected.add(data, isFirst: isFirst)
        })
        let start = 1000.0
        // 5 seconds at 30 fps, with audio in 100 ms buffers.
        for frame in 0 ..< 150 {
            let time = start + Double(frame) / 30
            writer.appendVideo(try XCTUnwrap(Self.videoSample(at: time, shade: UInt8(frame % 255))))
            if frame % 3 == 0 {
                writer.appendAudio(try XCTUnwrap(Self.audioSample(at: time, seconds: 0.1)), from: .system)
            }
        }
        let duration = try await writer.finish()
        // A real-time input may drop a frame when the encoder is busy.
        XCTAssertEqual(duration, 149.0 / 30, accuracy: 0.2)

        let file = try Data(contentsOf: url)
        XCTAssertEqual(collected.data, file)
        XCTAssertTrue(collected.firstWasFlagged)
        XCTAssertGreaterThanOrEqual(collected.count, 3, "an init segment and fragments")
        XCTAssertEqual(String(data: file[4 ..< 8], encoding: .ascii), "ftyp")

        let asset = AVURLAsset(url: url)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, 5, accuracy: 0.3)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertEqual(audio.count, 1, "one mixed track")
        let size = try await video[0].load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 320, height: 240))
    }

    func testPausedFramesLeaveNoGap() async throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try FragmentedMP4Writer(fileURL: url, width: 160, height: 120, options: options(audio: false), onSegment: nil)
        // The first second happened just before now, as in a recording.
        let start = FragmentedMP4Writer.hostSeconds() - 1
        for frame in 0 ..< 30 {
            writer.appendVideo(try XCTUnwrap(Self.videoSample(at: start + Double(frame) / 30, shade: 10)))
        }
        // Frames from the paused stretch are dropped; the rest move back.
        writer.pause()
        try await Task.sleep(for: .milliseconds(300))
        writer.resume()
        let resumed = FragmentedMP4Writer.hostSeconds()
        for frame in 0 ..< 30 {
            writer.appendVideo(try XCTUnwrap(Self.videoSample(at: resumed + Double(frame) / 30, shade: 200)))
        }
        let duration = try await writer.finish()
        XCTAssertEqual(duration, 2 - 1.0 / 30, accuracy: 0.15)
    }

    func testFinishWithoutFramesFails() async throws {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try FragmentedMP4Writer(fileURL: url, width: 160, height: 120, options: options(audio: false), onSegment: nil)
        do {
            _ = try await writer.finish()
            XCTFail("expected an error")
        } catch {}
    }

    func testDiscardRemovesTheFile() throws {
        let url = temporaryFile()
        let writer = try FragmentedMP4Writer(fileURL: url, width: 160, height: 120, options: options(audio: false), onSegment: nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        writer.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: - Samples

    /// A grey 4:2:0 frame (the format ScreenCaptureKit is asked for).
    static func videoSample(at seconds: Double, shade: UInt8, width: Int = 320, height: Int = 240) -> CMSampleBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &pixelBuffer) == kCVReturnSuccess,
              let pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        for plane in 0 ..< CVPixelBufferGetPlaneCount(pixelBuffer) {
            let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, plane)
            let bytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, plane) * CVPixelBufferGetHeightOfPlane(pixelBuffer, plane)
            memset(base, plane == 0 ? Int32(shade) : 128, bytes)
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    /// A 440 Hz tone, Float32 non-interleaved stereo at 48 kHz (what
    /// ScreenCaptureKit hands over for system audio).
    static func audioSample(at seconds: Double, seconds length: Double) -> CMSampleBuffer? {
        let rate = 48_000.0
        let frames = Int(rate * length)
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0 ..< 2 {
            let data = buffer.floatChannelData![channel]
            for index in 0 ..< frames {
                data[index] = Float(sin(2 * .pi * 440 * Double(index) / rate) * 0.3)
            }
        }
        var description: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: format.streamDescription, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        guard let description else { return nil }
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)), presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: description, sampleCount: frames, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample) == noErr,
              let sample,
              CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0, bufferList: buffer.audioBufferList) == noErr else { return nil }
        return sample
    }
}

/// Collects what `onSegment` gets, from any thread.
private final class SegmentCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var pieces = 0
    private var flagged = false

    func add(_ data: Data, isFirst: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if isFirst, pieces == 0 { flagged = true }
        bytes.append(data)
        pieces += 1
    }

    var data: Data { lock.lock(); defer { lock.unlock() }; return bytes }
    var count: Int { lock.lock(); defer { lock.unlock() }; return pieces }
    var firstWasFlagged: Bool { lock.lock(); defer { lock.unlock() }; return flagged }
}

// MARK: - Part 3: video and audio conversion

final class MediaConversionTests: XCTestCase {
    let h264 = kCMVideoCodecType_H264
    let hevc = kCMVideoCodecType_HEVC
    let aac = kAudioFormatMPEG4AAC

    func testH264MP4StaysAsItIs() {
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "mp4", videoCodecs: [h264], audioCodecs: [aac]) == .untouched)
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "MP4", videoCodecs: [h264], audioCodecs: []) == .untouched)
    }

    func testH264MOVIsRemuxed() {
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "mov", videoCodecs: [h264], audioCodecs: [aac]) == .remux)
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "m4v", videoCodecs: [h264], audioCodecs: []) == .remux)
    }

    func testOtherCodecsAreReencoded() {
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "mov", videoCodecs: [hevc], audioCodecs: [aac]) == .reencode)
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "mp4", videoCodecs: [hevc], audioCodecs: []) == .reencode)
        // Linear PCM audio in a MOV can't go into an MP4 as it is.
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "mov", videoCodecs: [h264], audioCodecs: [kAudioFormatLinearPCM]) == .reencode)
    }

    func testAudioOnlyAndOtherFilesAreLeftAlone() {
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "mov", videoCodecs: [], audioCodecs: [aac]) == .untouched)
        XCTAssertTrue(MediaConverter.videoPlan(fileExtension: "mkv", videoCodecs: [hevc], audioCodecs: []) == .untouched)
    }

    func testAudioPlan() {
        for ext in ["aif", "AIFF", "aifc", "caf"] { XCTAssertTrue(MediaConverter.audioPlan(fileExtension: ext) == .wav) }
        for ext in ["wav", "mp3", "m4a", "flac"] { XCTAssertTrue(MediaConverter.audioPlan(fileExtension: ext) == .untouched) }
    }

    func testRenamed() {
        XCTAssertTrue(MediaConverter.renamed("clip.final.mov", to: "mp4") == "clip.final.mp4")
        XCTAssertTrue(MediaConverter.renamed("sound", to: "wav") == "sound.wav")
    }

    func testSettingsReadLeniently() throws {
        let video = try JSONDecoder().decode(VideoProcessing.self, from: Data(#"{"format":"mp4"}"#.utf8))
        XCTAssertTrue(video.format == .mp4)
        let unknown = try JSONDecoder().decode(VideoProcessing.self, from: Data(#"{"format":"webm"}"#.utf8))
        XCTAssertTrue(unknown.isOff)
        let audio = try JSONDecoder().decode(AudioProcessing.self, from: Data(#"{"format":"wav"}"#.utf8))
        XCTAssertTrue(audio.format == .wav)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(audio), as: UTF8.self) == #"{"format":"wav"}"#)
    }

    func testAiffBecomesWAV() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("tone.aiff")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: true,
        ]
        do {
            let file = try AVAudioFile(forWriting: source, settings: settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
            buffer.frameLength = 44_100
            for channel in 0..<2 {
                for i in 0..<44_100 { buffer.floatChannelData![channel][i] = Float(sin(Double(i) * 2 * .pi * 440 / 44_100)) * 0.5 }
            }
            try file.write(from: buffer)
        }
        let output = try MediaConverter.convertToWAV(source, filename: "tone.aiff")
        defer { ImageProcessor.removeCopy(output.url) }
        XCTAssertTrue(output.filename == "tone.wav")
        let header = try Data(contentsOf: output.url).prefix(12)
        XCTAssertTrue(String(decoding: header.prefix(4), as: UTF8.self) == "RIFF")
        XCTAssertTrue(String(decoding: header.suffix(4), as: UTF8.self) == "WAVE")
        let result = try AVAudioFile(forReading: output.url)
        XCTAssertTrue(result.length == 44_100)
        XCTAssertTrue(result.fileFormat.channelCount == 2)
        XCTAssertTrue(result.fileFormat.sampleRate == 44_100)
    }
}

// MARK: - Part 4: token rules

final class ScreenAPITokenTests: XCTestCase {
    func testReadOnlyTokensMayOnlyRecognizeText() {
        XCTAssertNil(LocalHTTPServer.accessRefusal(method: "POST", path: "/v1/text-recognition", access: .read))
        XCTAssertNil(LocalHTTPServer.accessRefusal(method: "GET", path: "/v1/recordings/current", access: .read))
        XCTAssertNil(LocalHTTPServer.accessRefusal(method: "GET", path: "/v1/stats", access: .read))
        for path in ["/v1/captures", "/v1/recordings", "/v1/recordings/current/stop", "/v1/galleries", "/v1/file-requests", "/v1/text-recognition/x"] {
            XCTAssertEqual(LocalHTTPServer.accessRefusal(method: "POST", path: path, access: .read)?.status, 403, path)
        }
        XCTAssertNil(LocalHTTPServer.accessRefusal(method: "POST", path: "/v1/captures", access: .full))
    }
}
