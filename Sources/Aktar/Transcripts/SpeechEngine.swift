import AVFoundation
import Foundation
import Speech

/// Apple's on-device speech for local transcripts (docs/local-transcripts.md,
/// "Engines"): `SpeechAnalyzer` / `SpeechTranscriber` on macOS 26 and later,
/// whose model is a system asset installed through `AssetInventory`;
/// `SFSpeechRecognizer` with `requiresOnDeviceRecognition` before that.
/// Nothing is sent anywhere either way.
enum SpeechEngine {
    enum EngineError: LocalizedError {
        case notAllowed
        case languageUnavailable
        case noAudio
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notAllowed:
                String(localized: "Aktar isn\u{2019}t allowed to use speech recognition. Turn it on in System Settings > Privacy & Security > Speech Recognition.")
            case .languageUnavailable:
                String(localized: "On-device speech recognition isn\u{2019}t available for this language on this Mac.")
            case .noAudio:
                String(localized: "This file has no sound to transcribe.")
            case .failed(let reason):
                reason
            }
        }
    }

    /// Which engine this Mac uses, for the index and the docs.
    static var usesSpeechAnalyzer: Bool {
        if #available(macOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }

    // MARK: - Languages

    /// The languages this Mac transcribes on the device, as BCP 47 tags,
    /// sorted by their name in the app's language.
    static func supportedLanguages() async -> [String] {
        var tags: [String]
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            tags = await SpeechTranscriber.supportedLocales.map(TranscriptLanguage.tag)
        } else {
            tags = SFSpeechRecognizer.supportedLocales()
                .filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }
                .map(TranscriptLanguage.tag)
        }
        tags = Array(Set(tags))
        return tags.sorted { displayName($0).localizedStandardCompare(displayName($1)) == .orderedAscending }
    }

    /// "English (United States)" in the app's language.
    static func displayName(_ tag: String) -> String {
        Locale.current.localizedString(forIdentifier: tag) ?? tag
    }

    /// The language to transcribe in: the chosen one, or for Automatic the
    /// first of the Mac's preferred languages the engine has (Apple's
    /// on-device engine doesn't detect the language itself).
    static func resolvedLocale(chosen: String) async -> Locale? {
        let candidates = chosen.isEmpty ? Locale.preferredLanguages.map(Locale.init(identifier:)) + [Locale.current] : [Locale(identifier: chosen)]
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            for candidate in candidates {
                if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: candidate) { return locale }
            }
            return nil
        }
        for candidate in candidates {
            if let recognizer = SFSpeechRecognizer(locale: candidate), recognizer.supportsOnDeviceRecognition {
                return recognizer.locale
            }
        }
        return nil
    }

    // MARK: - Permission and model

    /// Asks for Speech Recognition when it hasn't been asked yet. The older
    /// engine needs it; macOS 26's file transcription is asked too, so the
    /// system knows the app uses speech.
    static func requestPermission() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .authorized { return true }
        if status != .notDetermined { return false }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    /// Turning the setting on: the permission, then the speech model for
    /// `locale` (a system asset on macOS 26, downloaded once; the older
    /// engine's is part of macOS). `progress` gets 0...1. Throws when it
    /// can't be ready, or `CancellationError` on Cancel.
    static func prepare(locale: Locale, progress: @escaping @MainActor (Double) -> Void) async throws {
        let allowed = await requestPermission()
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            let transcriber = makeTranscriber(locale)
            if await AssetInventory.status(forModules: [transcriber]) == .installed {
                await progress(1)
                return
            }
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
                await progress(1)
                return
            }
            let watcher = Task { @MainActor in
                while !Task.isCancelled {
                    progress(request.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            defer { watcher.cancel() }
            try await withTaskCancellationHandler {
                try await request.downloadAndInstall()
            } onCancel: {
                request.progress.cancel()
            }
            try Task.checkCancellation()
            await progress(1)
            return
        }
        guard allowed else { throw EngineError.notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw EngineError.languageUnavailable
        }
        await progress(1)
    }

    /// Whether the model for `locale` is ready without asking anything.
    static func isReady(locale: Locale) async -> Bool {
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            return await AssetInventory.status(forModules: [makeTranscriber(locale)]) == .installed
        }
        return SFSpeechRecognizer.authorizationStatus() == .authorized
            && SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
    }

    @available(macOS 26, *)
    private static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    // MARK: - Transcribing

    /// The length of a media file, nil when it can't be read.
    static func duration(of url: URL) async -> TimeInterval? {
        guard let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric else { return nil }
        return time.seconds
    }

    /// The file's sound as an M4A next to `folder`, for the engines (which
    /// read audio files, not video containers).
    static func extractAudio(from url: URL, into folder: URL) async throws -> URL {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { throw EngineError.noAudio }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw EngineError.failed(String(localized: "The sound couldn\u{2019}t be read from this file."))
        }
        let output = folder.appendingPathComponent("aktar-audio-" + UUID().uuidString + ".m4a")
        if #available(macOS 15, *) {
            try await session.export(to: output, as: .m4a)
        } else {
            session.outputURL = output
            session.outputFileType = .m4a
            let box = ExportBox(session)
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    box.session.exportAsynchronously { continuation.resume() }
                }
            } onCancel: {
                box.session.cancelExport()
            }
            try Task.checkCancellation()
            guard box.session.status == .completed else {
                throw EngineError.failed(box.session.error?.localizedDescription ?? String(localized: "The sound couldn\u{2019}t be read from this file."))
            }
        }
        return output
    }

    private final class ExportBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }

    /// The segments of speech in an audio file. `progress` gets 0...1 as
    /// the engine gets through it.
    static func transcribe(audio url: URL, locale: Locale, duration: TimeInterval, progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            return try await transcribeWithAnalyzer(audio: url, locale: locale, duration: duration, progress: progress)
        }
        return try await transcribeWithRecognizer(audio: url, locale: locale, duration: duration, progress: progress)
    }

    @available(macOS 26, *)
    private static func transcribeWithAnalyzer(audio url: URL, locale: Locale, duration: TimeInterval, progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        let transcriber = makeTranscriber(locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let collector = Task(priority: .background) { () throws -> [TranscriptSegment] in
            var segments: [TranscriptSegment] = []
            for try await result in transcriber.results {
                let text = String(result.text.characters)
                let start = result.range.start.seconds
                let end = CMTimeRangeGetEnd(result.range).seconds
                guard start.isFinite, end.isFinite else { continue }
                segments.append(TranscriptSegment(start: start, end: max(start, end), text: text))
                if duration > 0 { progress(min(1, end / duration)) }
            }
            return segments
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .background, modelRetention: .whileInUse))
        do {
            let file = try AVAudioFile(forReading: url)
            try await withTaskCancellationHandler {
                if let last = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            throw error
        }
        try Task.checkCancellation()
        return try await collector.value.sorted { $0.start < $1.start }
    }

    private static func transcribeWithRecognizer(audio url: URL, locale: Locale, duration: TimeInterval, progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw EngineError.notAllowed }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw EngineError.languageUnavailable
        }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        let box = RecognitionBox()
        let words: [TranscriptWords.Word] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.task = recognizer.recognitionTask(with: request) { result, error in
                    if let result {
                        let segments = result.bestTranscription.segments
                        if let last = segments.last, duration > 0 { progress(min(1, (last.timestamp + last.duration) / duration)) }
                        if result.isFinal {
                            box.finish(continuation, .success(segments.map {
                                TranscriptWords.Word(start: $0.timestamp, duration: $0.duration, text: $0.substring)
                            }))
                        }
                    } else if let error {
                        box.finish(continuation, .failure(EngineError.failed(error.localizedDescription)))
                    }
                }
            }
        } onCancel: {
            box.task?.cancel()
        }
        try Task.checkCancellation()
        return TranscriptWords.segments(words)
    }

    private final class RecognitionBox: @unchecked Sendable {
        var task: SFSpeechRecognitionTask?
        private var done = false
        private let lock = NSLock()

        func finish(_ continuation: CheckedContinuation<[TranscriptWords.Word], Error>, _ result: Result<[TranscriptWords.Word], Error>) {
            lock.lock()
            defer { lock.unlock() }
            guard !done else { return }
            done = true
            continuation.resume(with: result)
        }
    }
}
