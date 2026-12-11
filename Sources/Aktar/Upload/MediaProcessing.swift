import AVFoundation
import Foundation

/// Video conversion per destination (docs/screen-recording.md, part 3).
/// The same JSON shape on every platform: `{"format": "original"|"mp4"}`.
struct VideoProcessing: Codable, Hashable, Sendable {
    enum Format: String, Codable, CaseIterable, Identifiable, Sendable {
        case original
        /// H.264 video and AAC audio in an MP4: plays everywhere.
        case mp4

        var id: String { rawValue }
    }

    var format: Format = .original

    var isOff: Bool { format == .original }

    init(format: Format = .original) {
        self.format = format
    }

    /// An unknown value reads as `original`, so a newer app's setting
    /// doesn't make the destination list unreadable.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = ((try? container.decodeIfPresent(String.self, forKey: .format)) ?? nil).flatMap(Format.init(rawValue:)) ?? .original
    }
}

/// Audio conversion per destination: `{"format": "original"|"wav"}`.
struct AudioProcessing: Codable, Hashable, Sendable {
    enum Format: String, Codable, CaseIterable, Identifiable, Sendable {
        case original
        /// AIFF, AIFC and CAF become WAV.
        case wav

        var id: String { rawValue }
    }

    var format: Format = .original

    var isOff: Bool { format == .original }

    init(format: Format = .original) {
        self.format = format
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = ((try? container.decodeIfPresent(String.self, forKey: .format)) ?? nil).flatMap(Format.init(rawValue:)) ?? .original
    }
}

/// What converting a file to the destination's format takes.
enum MediaConversionPlan: Equatable, Sendable {
    /// Already right (or not something this converts).
    case untouched
    /// Same streams in a new container (MOV to MP4), no re-encoding.
    case remux
    /// Decoded and encoded again (HEVC, ProRes and the like to H.264).
    case reencode
    /// AIFF / AIFC / CAF to WAV.
    case wav
}

/// The conversions of part 3, on a copy. Decisions are in `plan`, which
/// is tested; the work is AVFoundation's.
enum MediaConverter {
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "qt"]
    static let wavSourceExtensions: Set<String> = ["aif", "aiff", "aifc", "caf"]

    /// `h264` / `aac`: the FourCCs that need no re-encoding (`avc1`,
    /// `avc3`; `aac ` and AAC's MPEG-4 audio).
    static let compatibleVideoCodecs: Set<FourCharCode> = [kCMVideoCodecType_H264, FourCharCode(0x6176_6333)]
    static let compatibleAudioCodecs: Set<FourCharCode> = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_LD]

    /// The plan for a video in `fileExtension` whose tracks use these
    /// codecs. No video track: untouched (an audio-only MOV isn't this
    /// setting's business).
    static func videoPlan(fileExtension: String, videoCodecs: [FourCharCode], audioCodecs: [FourCharCode]) -> MediaConversionPlan {
        let ext = fileExtension.lowercased()
        guard videoExtensions.contains(ext), !videoCodecs.isEmpty else { return .untouched }
        let videoOK = videoCodecs.allSatisfy(compatibleVideoCodecs.contains)
        let audioOK = audioCodecs.allSatisfy(compatibleAudioCodecs.contains)
        guard videoOK, audioOK else { return .reencode }
        return ext == "mp4" ? .untouched : .remux
    }

    static func audioPlan(fileExtension: String) -> MediaConversionPlan {
        wavSourceExtensions.contains(fileExtension.lowercased()) ? .wav : .untouched
    }

    /// `name.mov` becomes `name.mp4`.
    static func renamed(_ filename: String, to newExtension: String) -> String {
        let base = (filename as NSString).deletingPathExtension
        return base + "." + newExtension
    }

    /// A converted copy of the file, or nil when it goes up as it is.
    /// Throws `ConversionError.unsupported` when the platform can't decode
    /// it (the caller keeps the original and says so).
    @concurrent
    static func convert(_ url: URL, filename: String, video: VideoProcessing?, audio: AudioProcessing?) async throws -> ImageProcessor.Output? {
        let ext = url.pathExtension
        if let audio, !audio.isOff, audioPlan(fileExtension: ext) == .wav {
            return try convertToWAV(url, filename: filename)
        }
        guard let video, !video.isOff, videoExtensions.contains(ext.lowercased()) else { return nil }
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let plan = videoPlan(
            fileExtension: ext,
            videoCodecs: try await codecs(of: videoTracks),
            audioCodecs: try await codecs(of: audioTracks)
        )
        switch plan {
        case .untouched, .wav:
            return nil
        case .remux, .reencode:
            return try await export(asset, filename: filename, preset: plan == .remux ? AVAssetExportPresetPassthrough : AVAssetExportPreset3840x2160)
        }
    }

    enum ConversionError: LocalizedError {
        case unsupported(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let name): String(localized: "Couldn\u{2019}t convert \(name): kept the original.")
            }
        }
    }

    private static func codecs(of tracks: [AVAssetTrack]) async throws -> [FourCharCode] {
        var result: [FourCharCode] = []
        for track in tracks {
            for description in try await track.load(.formatDescriptions) {
                result.append(CMFormatDescriptionGetMediaSubType(description))
            }
        }
        return result
    }

    private static func newFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("AktarConvert", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The 4K H.264 preset scales down only what's bigger than 4K.
    private static func export(_ asset: AVURLAsset, filename: String, preset: String) async throws -> ImageProcessor.Output {
        let name = renamed(filename, to: "mp4")
        guard let session = AVAssetExportSession(asset: asset, presetName: preset),
              session.supportedFileTypes.contains(.mp4) else {
            throw ConversionError.unsupported(filename)
        }
        let folder = try newFolder()
        let output = folder.appendingPathComponent(name)
        session.outputURL = output
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        // The metadata setting is applied to the result afterwards
        // (VideoMetadataStripper), as for a video uploaded as it is.
        nonisolated(unsafe) let exporter = session
        await withTaskCancellationHandler {
            await exporter.export()
        } onCancel: {
            exporter.cancelExport()
        }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: folder)
            throw CancellationError()
        }
        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: folder)
            throw ConversionError.unsupported(filename)
        }
        return ImageProcessor.Output(url: output, filename: name)
    }

    /// PCM in a WAV file: the same rate and channels; 16-bit when the
    /// source is compressed (AIFC), else its own bit depth.
    static func convertToWAV(_ url: URL, filename: String) throws -> ImageProcessor.Output {
        let source = try AVAudioFile(forReading: url)
        let format = source.fileFormat
        let description = format.streamDescription.pointee
        let compressed = description.mFormatID != kAudioFormatLinearPCM
        let bits = compressed ? 16 : Int(description.mBitsPerChannel)
        let isFloat = !compressed && description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: [8, 16, 24, 32].contains(bits) ? bits : 16,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let name = renamed(filename, to: "wav")
        let folder = try newFolder()
        let output = folder.appendingPathComponent(name)
        do {
            let target = try AVAudioFile(forWriting: output, settings: settings, commonFormat: source.processingFormat.commonFormat, interleaved: source.processingFormat.isInterleaved)
            let chunk: AVAudioFrameCount = 65_536
            guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: chunk) else {
                throw ConversionError.unsupported(filename)
            }
            while source.framePosition < source.length {
                try source.read(into: buffer, frameCount: chunk)
                if buffer.frameLength == 0 { break }
                try target.write(from: buffer)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw ConversionError.unsupported(filename)
        }
        return ImageProcessor.Output(url: output, filename: name)
    }
}
