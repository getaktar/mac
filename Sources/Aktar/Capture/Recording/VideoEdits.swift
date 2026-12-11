import Foundation

/// A stretch of a video, in seconds.
struct TimeSpan: Codable, Equatable, Hashable, Sendable {
    var start: Double
    var end: Double

    init(_ start: Double, _ end: Double) {
        self.start = min(start, end)
        self.end = max(start, end)
    }

    var duration: Double { end - start }

    func contains(_ time: Double) -> Bool { time >= start && time < end }

    func overlaps(_ other: TimeSpan) -> Bool { start < other.end && other.start < end }

    func clamped(to other: TimeSpan) -> TimeSpan? {
        let span = TimeSpan(max(start, other.start), min(end, other.end))
        return span.duration > 0 && start < other.end && other.start < end ? span : nil
    }
}

/// The trim editor's edit list (docs/recording-tools.md, part 3): what is
/// kept of the source, what is muted and how fast it plays. All times are
/// seconds of the source video. Saved next to the capture as
/// `edits.json`, so Edit Again reopens it as it was. Pure, so tested.
struct VideoEdits: Codable, Equatable, Sendable {
    /// The speeds offered for the whole video.
    static let speeds: [Double] = [0.5, 1, 1.5, 2]
    /// Above this, the audio is left out (the spec's "muted above 2x").
    static let maximumSpeedWithAudio = 2.0
    /// Pieces shorter than this (left between two cuts) are dropped.
    static let minimumPiece = 0.05
    /// How close a time must be to count as "at a key frame".
    static let keyFrameTolerance = 0.002

    /// The source's length.
    var duration: Double
    /// The trim handles.
    var start: Double
    var end: Double
    /// Ranges cut out between the handles; shown as gaps, can be restored.
    var cuts: [TimeSpan] = []
    /// The whole video without sound.
    var muted = false
    /// Ranges without sound.
    var mutedRanges: [TimeSpan] = []
    var speed: Double = 1

    init(duration: Double) {
        self.duration = max(0, duration)
        start = 0
        end = self.duration
    }

    // MARK: - JSON

    private enum CodingKeys: String, CodingKey {
        case version, duration, start, end, cuts, ranges, muted, mutedRanges, speed
    }

    /// Lenient: odd values fall back to the defaults, so a newer app's
    /// file still opens.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let duration = max(0, (try? container.decode(Double.self, forKey: .duration)) ?? 0)
        self.init(duration: duration)
        let start = (try? container.decode(Double.self, forKey: .start)) ?? 0
        let end = (try? container.decode(Double.self, forKey: .end)) ?? duration
        setTrim(start: start, end: end)
        cuts = Self.merged(((try? container.decode([TimeSpan].self, forKey: .cuts)) ?? []).compactMap { $0.clamped(to: TimeSpan(0, duration)) })
        muted = (try? container.decode(Bool.self, forKey: .muted)) ?? false
        mutedRanges = Self.merged(((try? container.decode([TimeSpan].self, forKey: .mutedRanges)) ?? []).compactMap { $0.clamped(to: TimeSpan(0, duration)) })
        let speed = (try? container.decode(Double.self, forKey: .speed)) ?? 1
        self.speed = Self.speeds.contains(speed) ? speed : 1
    }

    /// `ranges` (what is kept, in order) is written too, for readers that
    /// only play the result; it's derived, so it isn't read back.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(1, forKey: .version)
        try container.encode(duration, forKey: .duration)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
        try container.encode(cuts, forKey: .cuts)
        try container.encode(keptRanges, forKey: .ranges)
        try container.encode(muted, forKey: .muted)
        try container.encode(mutedRanges, forKey: .mutedRanges)
        try container.encode(speed, forKey: .speed)
    }

    static func parse(_ data: Data) -> VideoEdits? {
        try? JSONDecoder().decode(VideoEdits.self, from: data)
    }

    func data() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(self)) ?? Data()
    }

    // MARK: - Editing

    /// Moves the handles, kept inside the video and at least
    /// `minimumPiece` apart.
    mutating func setTrim(start newStart: Double, end newEnd: Double) {
        let piece = min(Self.minimumPiece, duration)
        let lower = min(max(0, newStart), max(0, duration - piece))
        end = min(max(newEnd, lower + piece), duration)
        start = lower
    }

    /// Cuts `span` out (merged with cuts it touches).
    mutating func cut(_ span: TimeSpan) {
        guard let span = span.clamped(to: TimeSpan(0, duration)) else { return }
        cuts = Self.merged(cuts + [span])
    }

    /// Restores the cut at `time`; false when there is none there.
    @discardableResult
    mutating func restoreCut(at time: Double) -> Bool {
        guard let index = cuts.firstIndex(where: { $0.contains(time) || $0.end == time }) else { return false }
        cuts.remove(at: index)
        return true
    }

    func cut(at time: Double) -> TimeSpan? {
        cuts.first { $0.contains(time) }
    }

    mutating func mute(_ span: TimeSpan) {
        guard let span = span.clamped(to: TimeSpan(0, duration)) else { return }
        mutedRanges = Self.merged(mutedRanges + [span])
    }

    /// Gives `span` its sound back (splitting muted ranges around it).
    mutating func unmute(_ span: TimeSpan) {
        mutedRanges = Self.subtract([span], from: mutedRanges)
    }

    func isMuted(at time: Double) -> Bool {
        muted || mutedRanges.contains { $0.contains(time) }
    }

    // MARK: - What it makes

    /// What is kept, in order: the trimmed range minus the cuts, without
    /// pieces shorter than `minimumPiece`.
    var keptRanges: [TimeSpan] {
        Self.subtract(cuts, from: [TimeSpan(start, end)]).filter { $0.duration >= Self.minimumPiece - 1e-9 }
    }

    /// The result's length.
    var outputDuration: Double {
        keptRanges.reduce(0) { $0 + $1.duration } / speed
    }

    /// Whether the result has sound at all.
    var hasAudio: Bool {
        !muted && speed <= Self.maximumSpeedWithAudio
    }

    /// Where a source time ends up in the result, nil when it's cut.
    func outputTime(forSource time: Double) -> Double? {
        var before = 0.0
        for range in keptRanges {
            if range.contains(time) { return (before + time - range.start) / speed }
            before += range.duration
        }
        if let last = keptRanges.last, abs(time - last.end) < 1e-9 { return before / speed }
        return nil
    }

    /// The source time shown at `time` of the result (clamped to it).
    func sourceTime(forOutput time: Double) -> Double {
        let ranges = keptRanges
        guard let first = ranges.first else { return start }
        var remaining = max(0, time) * speed
        for range in ranges {
            if remaining < range.duration { return range.start + remaining }
            remaining -= range.duration
        }
        return ranges.last?.end ?? first.start
    }

    /// For playback: `time` when it's kept, else the start of the next
    /// kept range; nil past the end.
    func playableTime(from time: Double) -> Double? {
        for range in keptRanges {
            if range.contains(time) { return time }
            if time < range.start { return range.start }
        }
        return nil
    }

    /// The muted stretches of the result, in its own time (for the audio
    /// mix's volume).
    var outputMutedRanges: [TimeSpan] {
        guard hasAudio else { return [] }
        var result: [TimeSpan] = []
        var before = 0.0
        for range in keptRanges {
            for muted in mutedRanges {
                guard let piece = muted.clamped(to: range) else { continue }
                result.append(TimeSpan((before + piece.start - range.start) / speed, (before + piece.end - range.start) / speed))
            }
            before += range.duration
        }
        return Self.merged(result)
    }

    /// Nothing changed: the original is the result.
    var isUnchanged: Bool {
        guard !muted, mutedRanges.isEmpty, speed == 1 else { return false }
        let ranges = keptRanges
        guard ranges.count == 1, let range = ranges.first else { return false }
        return range.start <= Self.keyFrameTolerance && range.end >= duration - Self.keyFrameTolerance
    }

    /// The range to copy without re-encoding, when only the start and end
    /// are trimmed and both sit on key frames (or the file's ends):
    /// nil when the result needs a re-encode. `keyFrames` are the source's
    /// sync sample times.
    func passthroughRange(keyFrames: [Double]) -> TimeSpan? {
        let ranges = keptRanges
        guard ranges.count == 1, let range = ranges.first, speed == 1, !muted else { return nil }
        guard !mutedRanges.contains(where: { $0.overlaps(range) }) else { return nil }
        func onKeyFrame(_ time: Double) -> Bool {
            keyFrames.contains { abs($0 - time) <= Self.keyFrameTolerance }
        }
        let startOK = range.start <= Self.keyFrameTolerance || onKeyFrame(range.start)
        let endOK = range.end >= duration - Self.keyFrameTolerance || onKeyFrame(range.end)
        return startOK && endOK ? range : nil
    }

    /// The key frame within `tolerance` of `time`, for the handles to
    /// snap to (so a plain trim stays a passthrough); else `time`.
    static func snapped(_ time: Double, to keyFrames: [Double], tolerance: Double) -> Double {
        guard let nearest = keyFrames.min(by: { abs($0 - time) < abs($1 - time) }), abs(nearest - time) <= tolerance else { return time }
        return nearest
    }

    // MARK: - Span math

    /// Sorted, with overlapping and touching spans joined and empty ones
    /// left out.
    static func merged(_ spans: [TimeSpan]) -> [TimeSpan] {
        var result: [TimeSpan] = []
        for span in spans.filter({ $0.duration > 0 }).sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1].end = max(last.end, span.end)
            } else {
                result.append(span)
            }
        }
        return result
    }

    /// `spans` with `holes` taken out.
    static func subtract(_ holes: [TimeSpan], from spans: [TimeSpan]) -> [TimeSpan] {
        let holes = merged(holes)
        var result: [TimeSpan] = []
        for span in merged(spans) {
            var cursor = span.start
            for hole in holes where hole.end > cursor && hole.start < span.end {
                if hole.start > cursor { result.append(TimeSpan(cursor, hole.start)) }
                cursor = max(cursor, hole.end)
            }
            if cursor < span.end { result.append(TimeSpan(cursor, span.end)) }
        }
        return result
    }
}

/// Undo and redo for any value: every edit pushes the state before it.
struct EditHistory<Value: Equatable>: Equatable {
    private(set) var undoStack: [Value] = []
    private(set) var redoStack: [Value] = []
    let limit: Int

    init(limit: Int = 200) {
        self.limit = limit
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Call with the state before an edit; nothing when it didn't change.
    mutating func record(_ before: Value, after: Value) {
        guard before != after else { return }
        undoStack.append(before)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }

    mutating func undo(_ current: Value) -> Value? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    mutating func redo(_ current: Value) -> Value? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }
}

/// The waveform under the filmstrip: the loudest sample of each bucket,
/// fed in chunks as the audio is read.
struct WaveformPeaks: Sendable {
    let buckets: Int
    let framesPerBucket: Int
    private(set) var peaks: [Float]
    private var frame = 0

    /// `totalFrames`: the audio's length in frames (per channel).
    init(buckets: Int, totalFrames: Int) {
        self.buckets = max(1, buckets)
        framesPerBucket = max(1, Int((Double(max(totalFrames, 1)) / Double(max(1, buckets))).rounded(.up)))
        peaks = Array(repeating: 0, count: max(1, buckets))
    }

    /// Interleaved samples with `channels` channels.
    mutating func add(_ samples: UnsafeBufferPointer<Float>, channels: Int) {
        let channels = max(1, channels)
        var index = 0
        while index + channels <= samples.count {
            var loudest: Float = 0
            for channel in 0 ..< channels { loudest = max(loudest, abs(samples[index + channel])) }
            let bucket = min(frame / framesPerBucket, buckets - 1)
            if loudest > peaks[bucket] { peaks[bucket] = min(1, loudest) }
            frame += 1
            index += channels
        }
    }

    mutating func add(_ samples: [Float], channels: Int) {
        samples.withUnsafeBufferPointer { add($0, channels: channels) }
    }
}
