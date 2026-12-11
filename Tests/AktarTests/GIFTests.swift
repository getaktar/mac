import AVFoundation
import XCTest

/// docs/recording-tools.md, part 1: the GIF options and one round trip
/// through the shared Rust encoder (rust/gif-core, through UniFFI).
final class GIFTests: XCTestCase {
    func testOptionsReadLeniently() {
        let defaults = GIFOptions()
        XCTAssertEqual(defaults.frameRate, 15)
        XCTAssertEqual(defaults.width, 960)
        XCTAssertFalse(defaults.highQuality)
        XCTAssertTrue(defaults.loops)
        let odd = GIFOptions(frameRate: 7, width: 333)
        XCTAssertEqual(odd.frameRate, 15)
        XCTAssertEqual(odd.width, 960)
        let picked = GIFOptions(frameRate: 25, width: 0, highQuality: true, loops: false)
        XCTAssertEqual(picked.frameRate, 25)
        XCTAssertEqual(picked.width, 0)
    }

    func testNamesAndLongVideos() {
        XCTAssertEqual(GIFOptions.filename(forVideo: "Screen Recording 2026-12-10 at 10.00.00.mp4"), "Screen Recording 2026-12-10 at 10.00.00.gif")
        XCTAssertEqual(GIFOptions.filename(forVideo: "clip.mov"), "clip.gif")
        XCTAssertEqual(GIFOptions.filename(forVideo: ""), "Recording.gif")
        XCTAssertFalse(GIFOptions.asksFirst(seconds: 60))
        XCTAssertTrue(GIFOptions.asksFirst(seconds: 61))
    }

    func testRecordingOptionsForGIFHaveNoSound() {
        let defaults = UserDefaults.standard
        let saved = (defaults.object(forKey: RecordingSettings.formatKey), defaults.object(forKey: RecordingSettings.systemAudioKey))
        defer {
            defaults.set(saved.0, forKey: RecordingSettings.formatKey)
            defaults.set(saved.1, forKey: RecordingSettings.systemAudioKey)
        }
        RecordingSettings.format = .gif
        RecordingSettings.systemAudio = true
        let options = RecordingSettings.current()
        XCTAssertEqual(options.format, .gif)
        XCTAssertFalse(options.hasAudio)
    }

    func testOutputSizeNeverUpscales() {
        XCTAssertEqual(gifOutputSize(width: 1920, height: 1080, maxWidth: 960), [960, 540])
        XCTAssertEqual(gifOutputSize(width: 320, height: 240, maxWidth: 960), [320, 240])
        XCTAssertEqual(gifOutputSize(width: 320, height: 240, maxWidth: 0), [320, 240])
    }

    func testVideoBecomesAGIFOfTheSameLength() async throws {
        let video = FileManager.default.temporaryDirectory.appendingPathComponent("gif-src-\(UUID().uuidString).mp4")
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gif-\(UUID().uuidString).gif")
        defer {
            try? FileManager.default.removeItem(at: video)
            try? FileManager.default.removeItem(at: output)
        }
        let options = RecordingOptions(codec: .h264, frameRate: 30, quality: .standard, systemAudio: false, microphoneID: nil, showsCursor: true)
        let writer = try FragmentedMP4Writer(fileURL: video, width: 320, height: 240, options: options, onSegment: nil)
        for frame in 0 ..< 90 {
            // Three shades, a second each, so the GIF has frames to merge.
            writer.appendVideo(try XCTUnwrap(ScreenRecordingTests.videoSample(at: 100 + Double(frame) / 30, shade: UInt8(40 + (frame / 30) * 80))))
            if frame % 30 == 29 { try await Task.sleep(for: .milliseconds(20)) }
        }
        _ = try await writer.finish()
        let seconds = try await AVURLAsset(url: video).load(.duration).seconds

        let result = try await GIFMaker.make(from: video, to: output, options: GIFOptions(frameRate: 10, width: 0))
        XCTAssertEqual(result.width, 320)
        XCTAssertEqual(result.height, 240)
        XCTAssertGreaterThanOrEqual(result.frames, 1)
        XCTAssertEqual(Double(result.durationMs) / 1000, seconds, accuracy: 0.05)
        let data = try Data(contentsOf: output)
        XCTAssertEqual(UInt64(data.count), result.bytes)
        XCTAssertEqual(String(data: data.prefix(6), encoding: .ascii), "GIF89a")
        // ImageIO reads it back as an animation.
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), Int(result.frames))
    }

    func testCancelLeavesNoFile() async throws {
        let video = FileManager.default.temporaryDirectory.appendingPathComponent("gif-src-\(UUID().uuidString).mp4")
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("gif-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: video) }
        let options = RecordingOptions(codec: .h264, frameRate: 30, quality: .standard, systemAudio: false, microphoneID: nil, showsCursor: true)
        let writer = try FragmentedMP4Writer(fileURL: video, width: 320, height: 240, options: options, onSegment: nil)
        for frame in 0 ..< 60 {
            writer.appendVideo(try XCTUnwrap(ScreenRecordingTests.videoSample(at: 100 + Double(frame) / 30, shade: UInt8(frame * 4))))
            if frame % 30 == 29 { try await Task.sleep(for: .milliseconds(20)) }
        }
        _ = try await writer.finish()
        let task = Task {
            try await GIFMaker.make(from: video, to: output, options: GIFOptions())
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected a cancel")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }
}
