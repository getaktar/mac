import AVFoundation
import CoreVideo
import Foundation

/// Makes a GIF from a video (docs/recording-tools.md, part 1): frames are
/// decoded by AVAssetReader as BGRA, only those the GIF's frame rate
/// wants are handed to the shared Rust encoder (rust/gif-core through
/// `GifWriter`), which scales, quantizes and writes the file.
enum GIFMaker {
    enum MakeError: LocalizedError {
        case noVideo
        case tooLarge
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .noVideo: String(localized: "This file has no video to make a GIF from.")
            case .tooLarge: String(localized: "The GIF would be larger than 100 MB. Try a lower frame rate or width, or a shorter video.")
            case .failed(let reason): String(localized: "The GIF couldn\u{2019}t be made: \(reason)")
            }
        }
    }

    /// Writes the GIF of `video` to `output`. `progress` gets 0...1.
    /// Cancelling the task stops it and removes the partial file.
    @concurrent
    static func make(from video: URL, to output: URL, options: GIFOptions, progress: (@Sendable (Double) -> Void)? = nil) async throws -> GifResult {
        let asset = AVURLAsset(url: video)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MakeError.noVideo }
        let range = try await track.load(.timeRange)
        let reader = try AVAssetReader(asset: asset)
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { throw MakeError.noVideo }
        reader.add(trackOutput)
        guard reader.startReading() else { throw MakeError.failed(reader.error?.localizedDescription ?? "reader") }

        let settings = GifSettings(
            fps: UInt32(options.frameRate),
            maxWidth: UInt32(options.width),
            highQuality: options.highQuality,
            loopForever: options.loops,
            maxBytes: GIFOptions.maximumBytes
        )
        let box = WriterBox()
        let total = max(range.duration.seconds, 0.001)
        let start = range.start.seconds
        do {
            try await withTaskCancellationHandler {
                while let sample = trackOutput.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                    let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    let ms = UInt64(max(0, (seconds - start) * 1000).rounded())
                    if box.writer == nil {
                        box.writer = try GifWriter(
                            path: output.path,
                            width: UInt32(CVPixelBufferGetWidth(pixels)),
                            height: UInt32(CVPixelBufferGetHeight(pixels)),
                            bgra: true,
                            settings: settings
                        )
                    }
                    guard let writer = box.writer, writer.wantsFrame(timestampMs: ms) else { continue }
                    _ = try writer.addFrame(pixels: Self.bytes(of: pixels), bytesPerRow: UInt32(CVPixelBufferGetBytesPerRow(pixels)), timestampMs: ms)
                    progress?(min(0.99, (seconds - start) / total))
                }
            } onCancel: {
                box.writer?.cancel()
            }
            try Task.checkCancellation()
            if reader.status == .failed { throw MakeError.failed(reader.error?.localizedDescription ?? "reader") }
            guard let writer = box.writer else { throw MakeError.noVideo }
            let result = try writer.finish(endMs: UInt64((total * 1000).rounded()))
            progress?(1)
            return result
        } catch {
            reader.cancelReading()
            box.writer?.cancel()
            try? FileManager.default.removeItem(at: output)
            if Task.isCancelled { throw CancellationError() }
            guard let gifError = error as? GifFfiError else { throw error }
            switch gifError {
            case .Cancelled: throw CancellationError()
            case .TooLarge: throw MakeError.tooLarge
            case .NoFrames: throw MakeError.noVideo
            default: throw MakeError.failed(String(describing: gifError))
            }
        }
    }

    /// The frame's bytes, rows as they are (the stride is passed along).
    private static func bytes(of buffer: CVPixelBuffer) -> Data {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return Data() }
        return Data(bytes: base, count: CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
    }

    /// The writer, reachable from the cancel handler.
    private final class WriterBox: @unchecked Sendable {
        var writer: GifWriter?
    }
}
