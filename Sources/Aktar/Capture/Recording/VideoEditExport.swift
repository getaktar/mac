import AVFoundation
import CoreMedia
import Foundation

/// Makes the trim editor's result (docs/recording-tools.md, part 3): the
/// source as it is when nothing changed, a passthrough cut when only the
/// ends moved to key frames, else a re-encode to H.264 + AAC at the
/// source's size with the recording's "High" bitrate.
enum VideoEditExport {
    enum Method: Equatable, Sendable {
        case copy
        case passthrough(TimeSpan)
        case reencode
    }

    enum ExportError: LocalizedError {
        case noVideo
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noVideo: String(localized: "This file has no video to edit.")
            case .failed(let reason): String(localized: "The video couldn\u{2019}t be exported: \(reason)")
            }
        }
    }

    static func method(for edits: VideoEdits, keyFrames: [Double]) -> Method {
        if edits.isUnchanged { return .copy }
        if let range = edits.passthroughRange(keyFrames: keyFrames) { return .passthrough(range) }
        return .reencode
    }

    /// The times of the video's sync samples (key frames), in seconds.
    static func keyFrames(of asset: AVAsset) async -> [Double] {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
            let notSync = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            if !notSync { times.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds) }
        }
        reader.cancelReading()
        return times
    }

    /// The edited video as a composition, with the audio mix for muted
    /// ranges (nil when nothing is muted).
    static func composition(of asset: AVAsset, edits: VideoEdits) async throws -> (AVMutableComposition, AVMutableAudioMix?) {
        let composition = AVMutableComposition()
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ExportError.noVideo
        }
        video.preferredTransform = try await sourceVideo.load(.preferredTransform)
        let sourceAudio = edits.hasAudio ? try await asset.loadTracks(withMediaType: .audio) : []
        var audioTracks: [(AVAssetTrack, AVMutableCompositionTrack)] = []
        for track in sourceAudio {
            if let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                audioTracks.append((track, target))
            }
        }
        let videoRange = try await sourceVideo.load(.timeRange)
        var cursor = CMTime.zero
        for range in edits.keptRanges {
            let start = CMTime(seconds: range.start, preferredTimescale: 600)
            var duration = CMTime(seconds: range.duration, preferredTimescale: 600)
            // The last range may reach a little past the track's end.
            duration = CMTimeMinimum(duration, CMTimeSubtract(videoRange.end, start))
            guard duration > .zero else { continue }
            let timeRange = CMTimeRange(start: start, duration: duration)
            try video.insertTimeRange(timeRange, of: sourceVideo, at: cursor)
            for (source, target) in audioTracks {
                let audioRange = try await source.load(.timeRange)
                let clipped = timeRange.intersection(audioRange)
                guard clipped.duration > .zero else { continue }
                try target.insertTimeRange(clipped, of: source, at: CMTimeAdd(cursor, CMTimeSubtract(clipped.start, start)))
            }
            cursor = CMTimeAdd(cursor, duration)
        }
        if edits.speed != 1, cursor > .zero {
            let scaled = CMTimeMultiplyByFloat64(cursor, multiplier: 1 / edits.speed)
            composition.scaleTimeRange(CMTimeRange(start: .zero, duration: cursor), toDuration: scaled)
        }
        let muted = edits.outputMutedRanges
        guard !muted.isEmpty, !audioTracks.isEmpty else { return (composition, nil) }
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioTracks.map { _, target in
            let parameters = AVMutableAudioMixInputParameters(track: target)
            parameters.setVolume(1, at: .zero)
            for span in muted {
                parameters.setVolume(0, at: CMTime(seconds: span.start, preferredTimescale: 600))
                parameters.setVolume(1, at: CMTime(seconds: span.end, preferredTimescale: 600))
            }
            return parameters
        }
        return (composition, mix)
    }

    /// Writes the result to `output` (an .mp4 that mustn't exist).
    /// `progress` gets 0...1 on the main actor.
    @concurrent
    static func export(source: URL, edits: VideoEdits, to output: URL, progress: (@MainActor @Sendable (Double) -> Void)? = nil) async throws {
        let asset = AVURLAsset(url: source)
        let keyFrames = edits.isUnchanged ? [] : await keyFrames(of: asset)
        switch method(for: edits, keyFrames: keyFrames) {
        case .copy:
            try FileManager.default.copyItem(at: source, to: output)
        case .passthrough(let range):
            try await passthrough(asset, range: range, to: output)
        case .reencode:
            try await reencode(asset, edits: edits, to: output, progress: progress)
        }
        await progress?(1)
    }

    private static func passthrough(_ asset: AVAsset, range: TimeSpan, to output: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            throw ExportError.failed("passthrough")
        }
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: range.start, preferredTimescale: 600),
            end: CMTime(seconds: range.end, preferredTimescale: 600)
        )
        nonisolated(unsafe) let exporter = session
        await withTaskCancellationHandler {
            await exporter.export()
        } onCancel: {
            exporter.cancelExport()
        }
        try Task.checkCancellation()
        guard session.status == .completed else {
            throw ExportError.failed(session.error?.localizedDescription ?? "passthrough")
        }
    }

    // MARK: - Re-encode

    private static func reencode(_ asset: AVAsset, edits: VideoEdits, to output: URL, progress: (@MainActor @Sendable (Double) -> Void)?) async throws {
        let (composition, mix) = try await composition(of: asset, edits: edits)
        guard let sourceVideo = try await asset.loadTracks(withMediaType: .video).first,
              let videoTrack = try await composition.loadTracks(withMediaType: .video).first else { throw ExportError.noVideo }
        let natural = try await sourceVideo.load(.naturalSize)
        let transform = try await sourceVideo.load(.preferredTransform)
        let nominal = try await sourceVideo.load(.nominalFrameRate)
        let size = RecordingMath.outputSize(pixels: CGSize(width: abs(natural.width), height: abs(natural.height)))
        let frameRate = min(max(Int(nominal.rounded()), 24), 60)
        let bitrate = RecordingMath.bitrate(width: size.width, height: size.height, frameRate: frameRate, quality: .high, codec: .h264)
        let audioTracks = try await composition.loadTracks(withMediaType: .audio)
        let total = max(edits.outputDuration, 0.001)

        let reader = try AVAssetReader(asset: composition)
        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)
        var audioOutput: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            output.audioMix = mix
            // Speed keeps the pitch.
            output.audioTimePitchAlgorithm = .spectral
            reader.add(output)
            audioOutput = output
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = false
        videoInput.transform = transform
        writer.add(videoInput)
        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }

        guard reader.startReading() else { throw ExportError.failed(reader.error?.localizedDescription ?? "reader") }
        guard writer.startWriting() else { throw ExportError.failed(writer.error?.localizedDescription ?? "writer") }
        writer.startSession(atSourceTime: .zero)

        let pump = ReaderPump(reader: reader, writer: writer)
        let video = SendableBox((videoOutput as AVAssetReaderOutput, videoInput))
        let audio = audioOutput.flatMap { output in audioInput.map { SendableBox((output as AVAssetReaderOutput, $0)) } }
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await pump.copy(from: video.value.0, to: video.value.1, label: "video") { seconds in
                        if let progress { Task { @MainActor in progress(min(0.99, seconds / total)) } }
                    }
                }
                if let audio {
                    group.addTask { await pump.copy(from: audio.value.0, to: audio.value.1, label: "audio", onTime: nil) }
                }
            }
        } onCancel: {
            pump.cancel()
        }
        if Task.isCancelled || pump.isCancelled {
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw ExportError.failed(reader.error?.localizedDescription ?? "reader")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: output)
            throw ExportError.failed(writer.error?.localizedDescription ?? "writer")
        }
    }
}

/// Carries AVFoundation objects that are only touched from one task.
struct SendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Copies samples from reader outputs to writer inputs as each input asks
/// for them.
final class ReaderPump: @unchecked Sendable {
    private let reader: AVAssetReader
    private let writer: AVAssetWriter
    private let lock = NSLock()
    private var cancelled = false

    init(reader: AVAssetReader, writer: AVAssetWriter) {
        self.reader = reader
        self.writer = writer
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }

    func copy(from output: AVAssetReaderOutput, to input: AVAssetWriterInput, label: String, onTime: (@Sendable (Double) -> Void)?) async {
        nonisolated(unsafe) let output = output
        nonisolated(unsafe) let input = input
        let queue = DispatchQueue(label: "com.getaktar.export.\(label)")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: queue) { [self] in
                guard !finished else { return }
                while input.isReadyForMoreMediaData {
                    if isCancelled || writer.status == .failed {
                        finished = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    guard let sample = output.copyNextSampleBuffer() else {
                        finished = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    if !input.append(sample) {
                        finished = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    onTime?(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                }
            }
        }
    }
}
