import AVFoundation
import XCTest

/// docs/recording-tools.md, part 3: the edit list (kept ranges from cuts,
/// time mapping with speed, passthrough detection, JSON), undo, the
/// waveform's peaks and the export on a generated recording.
final class TrimEditorTests: XCTestCase {
    // MARK: - Kept ranges

    func testKeptRangesAreTheTrimMinusTheCuts() {
        var edits = VideoEdits(duration: 10)
        XCTAssertEqual(edits.keptRanges, [TimeSpan(0, 10)])
        edits.setTrim(start: 1, end: 9)
        edits.cut(TimeSpan(3, 4))
        edits.cut(TimeSpan(6, 7))
        XCTAssertEqual(edits.keptRanges, [TimeSpan(1, 3), TimeSpan(4, 6), TimeSpan(7, 9)])
        XCTAssertEqual(edits.outputDuration, 6, accuracy: 1e-9)
    }

    func testCutsMergeAndClampAndTinyPiecesGo() {
        var edits = VideoEdits(duration: 10)
        edits.cut(TimeSpan(2, 4))
        edits.cut(TimeSpan(3, 5))
        edits.cut(TimeSpan(9, 12))
        XCTAssertEqual(edits.cuts, [TimeSpan(2, 5), TimeSpan(9, 10)])
        // A sliver between two cuts is dropped.
        edits.cut(TimeSpan(5.01, 6))
        XCTAssertEqual(edits.keptRanges, [TimeSpan(0, 2), TimeSpan(6, 9)])
        // Cuts outside the trim don't matter.
        edits.setTrim(start: 6, end: 8)
        XCTAssertEqual(edits.keptRanges, [TimeSpan(6, 8)])
    }

    func testRestoreACut() {
        var edits = VideoEdits(duration: 10)
        edits.cut(TimeSpan(2, 4))
        XCTAssertFalse(edits.restoreCut(at: 5))
        XCTAssertTrue(edits.restoreCut(at: 3))
        XCTAssertEqual(edits.keptRanges, [TimeSpan(0, 10)])
        XCTAssertTrue(edits.isUnchanged)
    }

    func testTrimHandlesStayInsideAndApart() {
        var edits = VideoEdits(duration: 10)
        edits.setTrim(start: -3, end: 20)
        XCTAssertEqual(edits.start, 0)
        XCTAssertEqual(edits.end, 10)
        edits.setTrim(start: 5, end: 4)
        XCTAssertEqual(edits.start, 5)
        XCTAssertEqual(edits.end, 5 + VideoEdits.minimumPiece, accuracy: 1e-9)
        edits.setTrim(start: 10, end: 10)
        XCTAssertLessThan(edits.start, edits.end)
        XCTAssertEqual(edits.end, 10)
    }

    // MARK: - Time mapping

    func testTimeMappingWithCutsAndSpeed() {
        var edits = VideoEdits(duration: 10)
        edits.setTrim(start: 1, end: 9)
        edits.cut(TimeSpan(3, 5))
        edits.speed = 2
        // Kept: 1-3 and 5-9 (6 s), at 2x: 3 s.
        XCTAssertEqual(edits.outputDuration, 3, accuracy: 1e-9)
        XCTAssertEqual(edits.outputTime(forSource: 1)!, 0, accuracy: 1e-9)
        XCTAssertEqual(edits.outputTime(forSource: 2)!, 0.5, accuracy: 1e-9)
        XCTAssertNil(edits.outputTime(forSource: 4))
        XCTAssertNil(edits.outputTime(forSource: 0.5))
        XCTAssertEqual(edits.outputTime(forSource: 5)!, 1, accuracy: 1e-9)
        XCTAssertEqual(edits.outputTime(forSource: 9)!, 3, accuracy: 1e-9)
        XCTAssertEqual(edits.sourceTime(forOutput: 0), 1, accuracy: 1e-9)
        XCTAssertEqual(edits.sourceTime(forOutput: 0.5), 2, accuracy: 1e-9)
        XCTAssertEqual(edits.sourceTime(forOutput: 1.5), 6, accuracy: 1e-9)
        XCTAssertEqual(edits.sourceTime(forOutput: 99), 9, accuracy: 1e-9)
        // Round trip.
        for source in [1.2, 2.9, 5.0, 7.7] {
            XCTAssertEqual(edits.sourceTime(forOutput: edits.outputTime(forSource: source)!), source, accuracy: 1e-9)
        }
        edits.speed = 0.5
        XCTAssertEqual(edits.outputDuration, 12, accuracy: 1e-9)
        XCTAssertEqual(edits.outputTime(forSource: 6)!, 6, accuracy: 1e-9)
    }

    func testPlaybackSkipsCuts() {
        var edits = VideoEdits(duration: 10)
        edits.setTrim(start: 1, end: 9)
        edits.cut(TimeSpan(3, 5))
        XCTAssertEqual(edits.playableTime(from: 0), 1)
        XCTAssertEqual(edits.playableTime(from: 2), 2)
        XCTAssertEqual(edits.playableTime(from: 3.5), 5)
        XCTAssertNil(edits.playableTime(from: 9.5))
    }

    func testMutedRangesInOutputTime() {
        var edits = VideoEdits(duration: 10)
        edits.cut(TimeSpan(2, 4))
        edits.mute(TimeSpan(1, 3))
        edits.mute(TimeSpan(6, 8))
        edits.speed = 2
        // Source 1-2 (3-4 is cut away) and 6-8; output 0.5-1 and 2-3.
        XCTAssertEqual(edits.outputMutedRanges, [TimeSpan(0.5, 1), TimeSpan(2, 3)])
        XCTAssertTrue(edits.isMuted(at: 7))
        XCTAssertFalse(edits.isMuted(at: 5))
        edits.unmute(TimeSpan(6.5, 7))
        XCTAssertEqual(edits.mutedRanges, [TimeSpan(1, 3), TimeSpan(6, 6.5), TimeSpan(7, 8)])
        edits.muted = true
        XCTAssertFalse(edits.hasAudio)
        XCTAssertEqual(edits.outputMutedRanges, [])
    }

    // MARK: - Passthrough

    func testPassthroughOnlyForEndsOnKeyFrames() {
        let keyFrames = [0.0, 2.0, 4.0, 6.0, 8.0]
        var edits = VideoEdits(duration: 9.5)
        XCTAssertTrue(edits.isUnchanged)
        XCTAssertEqual(VideoEditExport.method(for: edits, keyFrames: keyFrames), .copy)

        edits.setTrim(start: 2, end: 9.5)
        XCTAssertEqual(edits.passthroughRange(keyFrames: keyFrames), TimeSpan(2, 9.5))
        edits.setTrim(start: 2, end: 6)
        XCTAssertEqual(VideoEditExport.method(for: edits, keyFrames: keyFrames), .passthrough(TimeSpan(2, 6)))
        // Off a key frame: re-encoded.
        edits.setTrim(start: 2.5, end: 6)
        XCTAssertNil(edits.passthroughRange(keyFrames: keyFrames))
        edits.setTrim(start: 2, end: 6.3)
        XCTAssertNil(edits.passthroughRange(keyFrames: keyFrames))

        // Anything else needs a re-encode.
        edits.setTrim(start: 2, end: 6)
        var cut = edits
        cut.cut(TimeSpan(3, 4))
        XCTAssertEqual(VideoEditExport.method(for: cut, keyFrames: keyFrames), .reencode)
        var fast = edits
        fast.speed = 1.5
        XCTAssertNil(fast.passthroughRange(keyFrames: keyFrames))
        var quiet = edits
        quiet.mute(TimeSpan(3, 4))
        XCTAssertNil(quiet.passthroughRange(keyFrames: keyFrames))
        // Muted outside what's kept doesn't count.
        var quietOutside = edits
        quietOutside.mute(TimeSpan(7, 8))
        XCTAssertNotNil(quietOutside.passthroughRange(keyFrames: keyFrames))
    }

    func testHandlesSnapToKeyFrames() {
        XCTAssertEqual(VideoEdits.snapped(2.07, to: [0, 2, 4], tolerance: 0.1), 2)
        XCTAssertEqual(VideoEdits.snapped(2.3, to: [0, 2, 4], tolerance: 0.1), 2.3)
        XCTAssertEqual(VideoEdits.snapped(2.3, to: [], tolerance: 0.1), 2.3)
    }

    // MARK: - JSON and undo

    func testJSONRoundTripAndLenientReading() throws {
        var edits = VideoEdits(duration: 12)
        edits.setTrim(start: 1, end: 11)
        edits.cut(TimeSpan(4, 5))
        edits.mute(TimeSpan(7, 8))
        edits.speed = 1.5
        let data = edits.data()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 1)
        XCTAssertEqual((object["ranges"] as? [[String: Double]])?.count, 2)
        XCTAssertEqual(VideoEdits.parse(data), edits)

        let odd = #"{"duration": 5, "start": -2, "end": 99, "cuts": [{"start": 4, "end": 9}], "speed": 7, "muted": "yes", "future": true}"#
        let parsed = try XCTUnwrap(VideoEdits.parse(Data(odd.utf8)))
        XCTAssertEqual(parsed.start, 0)
        XCTAssertEqual(parsed.end, 5)
        XCTAssertEqual(parsed.cuts, [TimeSpan(4, 5)])
        XCTAssertEqual(parsed.speed, 1)
        XCTAssertFalse(parsed.muted)
    }

    func testUndoRedo() {
        var history = EditHistory<Int>()
        history.record(0, after: 0)
        XCTAssertFalse(history.canUndo)
        history.record(0, after: 1)
        history.record(1, after: 2)
        XCTAssertEqual(history.undo(2), 1)
        XCTAssertEqual(history.undo(1), 0)
        XCTAssertNil(history.undo(0))
        XCTAssertEqual(history.redo(0), 1)
        // A new edit drops what could be redone.
        history.record(1, after: 5)
        XCTAssertFalse(history.canRedo)
        var limited = EditHistory<Int>(limit: 2)
        for value in 0 ..< 5 { limited.record(value, after: value + 1) }
        XCTAssertEqual(limited.undoStack, [3, 4])
    }

    func testWaveformPeaks() {
        var waveform = WaveformPeaks(buckets: 4, totalFrames: 8)
        waveform.add([0.1, -0.2, 0.5, 0.0, -0.9, 0.3, 0.2, 2.0], channels: 1)
        XCTAssertEqual(waveform.peaks, [0.2, 0.5, 0.9, 1.0])
        var stereo = WaveformPeaks(buckets: 2, totalFrames: 2)
        stereo.add([0.1, -0.4, 0.3, 0.2], channels: 2)
        XCTAssertEqual(stereo.peaks, [0.4, 0.3])
    }

    // MARK: - Export

    /// 6 s at 30 fps with a tone, key frames every 2 s.
    private func makeRecording() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("trim-\(UUID().uuidString).mp4")
        let options = RecordingOptions(codec: .h264, frameRate: 30, quality: .standard, systemAudio: true, microphoneID: nil, showsCursor: true)
        let writer = try FragmentedMP4Writer(fileURL: url, width: 320, height: 240, options: options, onSegment: nil)
        let start = 500.0
        for frame in 0 ..< 180 {
            let time = start + Double(frame) / 30
            writer.appendVideo(try XCTUnwrap(ScreenRecordingTests.videoSample(at: time, shade: UInt8(frame % 255))))
            if frame % 3 == 0 {
                writer.appendAudio(try XCTUnwrap(ScreenRecordingTests.audioSample(at: time, seconds: 0.1)), from: .system)
            }
            // The writer takes frames in real time; give the encoder room.
            if frame % 30 == 29 { try await Task.sleep(for: .milliseconds(20)) }
        }
        _ = try await writer.finish()
        return url
    }

    func testReencodeWithCutsAndSpeed() async throws {
        let source = try await makeRecording()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("trim-out-\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: output)
        }
        let duration = try await AVURLAsset(url: source).load(.duration).seconds
        var edits = VideoEdits(duration: duration)
        edits.setTrim(start: 0.5, end: 5.5)
        edits.cut(TimeSpan(2, 3))
        edits.mute(TimeSpan(4, 5))
        edits.speed = 2
        try await VideoEditExport.export(source: source, edits: edits, to: output)
        let asset = AVURLAsset(url: output)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, edits.outputDuration, accuracy: 0.2)
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(video.count, 1)
        let codec = try await video[0].load(.formatDescriptions).first.map(CMFormatDescriptionGetMediaSubType)
        XCTAssertEqual(codec, kCMVideoCodecType_H264)
        let size = try await video[0].load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 320, height: 240))
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
    }

    func testMutedExportHasNoAudio() async throws {
        let source = try await makeRecording()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("trim-out-\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: output)
        }
        let duration = try await AVURLAsset(url: source).load(.duration).seconds
        var edits = VideoEdits(duration: duration)
        edits.muted = true
        try await VideoEditExport.export(source: source, edits: edits, to: output)
        let asset = AVURLAsset(url: output)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 0)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, duration, accuracy: 0.2)
    }

    func testTrimAtKeyFramesIsAPassthrough() async throws {
        let source = try await makeRecording()
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("trim-out-\(UUID().uuidString).mp4")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: output)
        }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        let keyFrames = await VideoEditExport.keyFrames(of: asset)
        XCTAssertGreaterThanOrEqual(keyFrames.count, 2, "key frames at most 2 s apart")
        let second = keyFrames[1]
        var edits = VideoEdits(duration: duration)
        edits.setTrim(start: second, end: duration)
        XCTAssertEqual(VideoEditExport.method(for: edits, keyFrames: keyFrames), .passthrough(TimeSpan(second, duration)))
        try await VideoEditExport.export(source: source, edits: edits, to: output)
        let seconds = try await AVURLAsset(url: output).load(.duration).seconds
        XCTAssertEqual(seconds, duration - second, accuracy: 0.2)
    }
}
