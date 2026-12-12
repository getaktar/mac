import Foundation
import Observation
import OSLog
import SwiftData

/// Local transcripts (docs/local-transcripts.md): the setting, getting the
/// speech model ready, and the queue that transcribes uploads one at a
/// time in the background at the lowest priority. The queue is kept in the
/// defaults, so it survives a quit; new uploads are read from an APFS clone
/// of the bytes that were uploaded, older ones are downloaded.
@MainActor
@Observable
final class TranscriptQueue {
    private static let log = Logger(subsystem: "com.getaktar.mac", category: "Transcripts")

    nonisolated static let enabledKey = "transcribeVideos"
    nonisolated static let languageKey = "transcriptLanguage"
    private static let queueKey = "transcriptQueue"
    private static let statesKey = "transcriptStates"
    /// The staging folder is capped; past it, new items are downloaded.
    nonisolated static let stagingCap: Int64 = 8 * 1024 * 1024 * 1024

    enum Preparation: Equatable {
        case idle
        case preparing(Double)
        case failed(String)
    }

    /// Why an upload has no transcript after a try.
    enum Outcome: String {
        case failed, tooLong, noSpeech
    }

    /// What the Library shows for a record.
    enum RowState: Equatable {
        case none
        case waiting
        case transcribing(Double?)
        case failed
        case tooLong
        case noSpeech
    }

    @ObservationIgnored private let repository: UploadRepository
    @ObservationIgnored private let destinationStore: DestinationStore
    @ObservationIgnored private let textIndex: TextIndexQueue
    @ObservationIgnored weak var uploadManager: UploadManager?
    @ObservationIgnored let stagingFolder: URL
    @ObservationIgnored let cacheFolder: URL

    private(set) var isEnabled: Bool
    private(set) var language: String
    private(set) var preparation: Preparation = .idle
    private(set) var languages: [String] = []
    private(set) var queued: [UUID]
    private(set) var outcomes: [UUID: Outcome]
    private(set) var current: UUID?
    private(set) var currentProgress: Double?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var currentWork: Task<Void, Never>?

    init(repository: UploadRepository, destinationStore: DestinationStore, textIndex: TextIndexQueue) {
        self.repository = repository
        self.destinationStore = destinationStore
        self.textIndex = textIndex
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        language = defaults.string(forKey: Self.languageKey) ?? ""
        queued = (defaults.stringArray(forKey: Self.queueKey) ?? []).compactMap(UUID.init(uuidString:))
        outcomes = ((defaults.dictionary(forKey: Self.statesKey) as? [String: String]) ?? [:]).reduce(into: [:]) { result, entry in
            if let id = UUID(uuidString: entry.key), let outcome = Outcome(rawValue: entry.value) { result[id] = outcome }
        }
        let root = TextIndex.defaultURL.deletingLastPathComponent().appendingPathComponent("Transcripts", isDirectory: true)
        cacheFolder = root
        stagingFolder = root.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.createDirectory(at: stagingFolder, withIntermediateDirectories: true)
    }

    private func persist() {
        UserDefaults.standard.set(queued.map(\.uuidString), forKey: Self.queueKey)
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: outcomes.map { ($0.key.uuidString, $0.value.rawValue) }), forKey: Self.statesKey)
    }

    // MARK: - The setting

    /// Turning it on gets the model ready first (with progress and Cancel);
    /// it stays off when that fails.
    func setEnabled(_ on: Bool) {
        guard on else {
            preparing?.cancel()
            preparing = nil
            preparation = .idle
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            stop()
            return
        }
        prepare()
    }

    func setLanguage(_ tag: String) {
        language = tag
        UserDefaults.standard.set(tag, forKey: Self.languageKey)
        if isEnabled { prepare() }
    }

    func cancelPreparation() {
        preparing?.cancel()
    }

    private func prepare() {
        preparing?.cancel()
        preparation = .preparing(0)
        let chosen = language
        preparing = Task { [weak self] in
            do {
                guard let locale = await SpeechEngine.resolvedLocale(chosen: chosen) else { throw SpeechEngine.EngineError.languageUnavailable }
                try await SpeechEngine.prepare(locale: locale) { [weak self] value in
                    if case .preparing = self?.preparation { self?.preparation = .preparing(value) }
                }
                guard let self, !Task.isCancelled else { return }
                self.preparation = .idle
                self.isEnabled = true
                UserDefaults.standard.set(true, forKey: Self.enabledKey)
                self.start()
            } catch {
                guard let self else { return }
                self.isEnabled = false
                UserDefaults.standard.set(false, forKey: Self.enabledKey)
                if error is CancellationError || Task.isCancelled {
                    self.preparation = .idle
                } else {
                    self.preparation = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                    if case SpeechEngine.EngineError.notAllowed = error {
                        PermissionWindow.shared.show(.speechRecognition)
                    }
                }
            }
            self?.preparing = nil
        }
    }

    func loadLanguages() async {
        guard languages.isEmpty else { return }
        languages = await SpeechEngine.supportedLanguages()
    }

    // MARK: - New uploads

    /// Before the upload's temporary file goes: an APFS clone of a video or
    /// audio file, when it'll be transcribed. Nil otherwise, or when
    /// staging is full (it's then downloaded).
    nonisolated static func stage(_ fileURL: URL, in folder: URL, replacing: Bool) -> URL? {
        guard UserDefaults.standard.bool(forKey: enabledKey) || replacing else { return nil }
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let used = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard used + size <= stagingCap else { return nil }
        let target = folder.appendingPathComponent("tmp-" + UUID().uuidString)
        if clonefile(fileURL.path, target.path, 0) == 0 { return target }
        return (try? FileManager.default.copyItem(at: fileURL, to: target)) != nil ? target : nil
    }

    /// A just-uploaded file: queued when the setting is on and it's one to
    /// transcribe. A replaced file loses its old captions and is
    /// transcribed again (also with the setting off, when it had some).
    func uploaded(_ record: UploadRecord, staged: URL?, replaced: Bool) {
        let hadTranscript = record.transcriptKey != nil
        if replaced {
            cancel(record.id)
            removeCache(record.id)
            textIndex.index.deleteTranscript(record.id)
            textIndex.refreshCounts()
            if hadTranscript, let manager = uploadManager {
                Task { await manager.dropStaleTranscript(record) }
            }
        }
        let wanted = (isEnabled || (replaced && hadTranscript)) && record.importSource == nil
        guard wanted, uploadManager?.transcriptProblem(record) == nil else {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            return
        }
        removeStaged(record.id)
        if let staged { try? FileManager.default.moveItem(at: staged, to: stagedURL(record.id)) }
        enqueue([record.id])
    }

    // MARK: - Library actions

    /// Whether the Library offers Transcribe for a record: the setting is
    /// on, it can have one, and it has none (or the last try failed).
    func canTranscribe(_ record: UploadRecord) -> Bool {
        isEnabled && record.transcriptKey == nil && !queued.contains(record.id) && current != record.id
            && uploadManager?.transcriptProblem(record) == nil
    }

    /// Transcribe: older uploads, or again after a failure.
    func transcribe(_ records: [UploadRecord]) {
        for record in records { outcomes[record.id] = nil }
        enqueue(records.map(\.id))
    }

    func removeCaptions(_ record: UploadRecord) async throws {
        try await uploadManager?.removeCaptions(record)
        textIndex.index.deleteTranscript(record.id)
        textIndex.refreshCounts()
        removeCache(record.id)
        outcomes[record.id] = nil
        persist()
    }

    /// The record left history: its queue entry, staged file and cached
    /// captions go.
    func recordRemoved(_ id: UUID) {
        cancel(id)
        outcomes[id] = nil
        removeCache(id)
        persist()
    }

    func state(_ id: UUID) -> RowState {
        if current == id { return .transcribing(currentProgress) }
        if queued.contains(id) { return .waiting }
        switch outcomes[id] {
        case .failed: return .failed
        case .tooLong: return .tooLong
        case .noSpeech: return .noSpeech
        case nil: return .none
        }
    }

    /// The captions for Show Transcript: the copy kept on this Mac, or the
    /// .vtt from the bucket (kept afterwards).
    func transcriptText(_ record: UploadRecord) async -> String? {
        let cached = cacheURL(record.id)
        if let text = try? String(contentsOf: cached, encoding: .utf8) { return text }
        guard let text = await uploadManager?.downloadTranscript(record) else { return nil }
        try? text.write(to: cached, atomically: true, encoding: .utf8)
        if textIndex.index.row(record.id) == nil {
            textIndex.index.store(record.id, text: WebVTT.plainText(WebVTT.parse(text)), engine: TextIndex.speechEngine)
            textIndex.refreshCounts()
        }
        return text
    }

    // MARK: - Files

    private func stagedURL(_ id: UUID) -> URL { stagingFolder.appendingPathComponent(id.uuidString) }
    private func cacheURL(_ id: UUID) -> URL { cacheFolder.appendingPathComponent(id.uuidString + ".vtt") }
    private func removeStaged(_ id: UUID) { try? FileManager.default.removeItem(at: stagedURL(id)) }
    private func removeCache(_ id: UUID) { try? FileManager.default.removeItem(at: cacheURL(id)) }

    // MARK: - Running

    private func enqueue(_ ids: [UUID]) {
        for id in ids where !queued.contains(id) && current != id { queued.append(id) }
        persist()
        start()
    }

    private func cancel(_ id: UUID) {
        queued.removeAll { $0 == id }
        if current == id { currentWork?.cancel() }
        removeStaged(id)
        persist()
    }

    /// The setting went off: the queue is dropped.
    private func stop() {
        task?.cancel()
        task = nil
        currentWork?.cancel()
        for id in queued { removeStaged(id) }
        queued = []
        persist()
    }

    func start() {
        guard isEnabled, task == nil, !queued.isEmpty else { return }
        task = Task(priority: .background) { [weak self] in
            await self?.run()
            self?.task = nil
        }
    }

    private func run() async {
        while !Task.isCancelled, isEnabled, let id = queued.first {
            let battery = TextIndexQueue.batteryState()
            if TextIndexThrottle.reason(enabled: true, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                        thermal: ProcessInfo.processInfo.thermalState, onBattery: battery.onBattery,
                                        batteryPercent: battery.percent) != nil {
                try? await Task.sleep(for: .seconds(60))
                continue
            }
            current = id
            currentProgress = nil
            queued.removeFirst()
            persist()
            let work = Task(priority: .background) { [weak self] () -> Void in await self?.process(id) }
            currentWork = work
            await work.value
            currentWork = nil
            current = nil
            currentProgress = nil
            removeStaged(id)
            persist()
        }
    }

    private func finish(_ id: UUID, _ outcome: Outcome?) {
        outcomes[id] = outcome
    }

    private func process(_ id: UUID) async {
        guard let manager = uploadManager, let record = repository.record(id: id) else { return }
        guard manager.transcriptProblem(record) == nil else { return }
        let writtenAt = record.writtenAt
        let objectKey = record.objectKey
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("aktar-transcript-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            // AVFoundation tells the format by the extension: the staged
            // clone has none, so it's read through a clone that has it.
            let named = (record.localFilename as NSString).pathExtension
            let file = temp.appendingPathComponent("file").appendingPathExtension(named.isEmpty ? (record.objectKey as NSString).pathExtension : named)
            if FileManager.default.fileExists(atPath: stagedURL(id).path) {
                try FileManager.default.copyItem(at: stagedURL(id), to: file)
            } else {
                try await manager.downloadForTranscript(record, to: file)
            }
            let media = file
            guard let duration = await Task.detached(priority: .background, operation: { await SpeechEngine.duration(of: media) }).value else {
                throw SpeechEngine.EngineError.noAudio
            }
            if TranscriptEligibility.problem(duration: duration) == .tooLong {
                finish(id, .tooLong)
                return
            }
            guard let locale = await SpeechEngine.resolvedLocale(chosen: language) else { throw SpeechEngine.EngineError.languageUnavailable }
            let folder = temp
            let report = ProgressReport(self, id: id)
            let segments = try await Task.detached(priority: .background) { () async throws -> [TranscriptSegment] in
                let audio = try await SpeechEngine.extractAudio(from: media, into: folder)
                return try await SpeechEngine.transcribe(audio: audio, locale: locale, duration: duration) { value in
                    report.send(value)
                }
            }.value
            try Task.checkCancellation()
            let cues = WebVTT.cues(segments)
            guard !cues.isEmpty else {
                finish(id, .noSpeech)
                return
            }
            // Still the same upload at the same key?
            guard let now = repository.record(id: id), now.trashedAt == nil, now.writtenAt == writtenAt, now.objectKey == objectKey else { return }
            let vtt = WebVTT.write(segments)
            try await manager.attachTranscript(now, vtt: vtt, lang: TranscriptLanguage.tag(locale))
            try? vtt.write(to: cacheURL(id), atomically: true, encoding: .utf8)
            textIndex.index.store(id, text: WebVTT.plainText(cues), engine: TextIndex.speechEngine)
            textIndex.refreshCounts()
            finish(id, nil)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            Self.log.error("Transcript failed: \(String(describing: error), privacy: .public)")
            finish(id, .failed)
        }
    }

    /// Hands the engine's progress to the queue on the main actor.
    private final class ProgressReport: Sendable {
        nonisolated(unsafe) weak var queue: TranscriptQueue?
        let id: UUID

        init(_ queue: TranscriptQueue, id: UUID) {
            self.queue = queue
            self.id = id
        }

        func send(_ value: Double) {
            let id = id
            Task { @MainActor [weak self] in
                guard let queue = self?.queue, queue.current == id else { return }
                queue.currentProgress = value
            }
        }
    }
}
