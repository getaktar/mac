import Foundation

/// Scrolling capture's stitching (docs/capture-editor.md, "Scrolling
/// capture"), pure so the shared vectors in
/// docs/scrolling-capture-vectors.json test it.
///
/// Frames come in as downscaled grayscale "lines": rows for a vertical
/// scroll, columns for a horizontal one (see `GrayFrame`). Each new frame
/// is matched against the last one used: the offset where its content
/// overlaps, found on per-line means first and checked on the whole lines.
/// Bands at the start and end that are identical in every frame are the
/// sticky header and footer: they're left out of the matching and kept
/// once.
enum ScrollDirection: String, CaseIterable, Sendable {
    case vertical, horizontal
}

/// A frame as lines of grayscale samples, in scroll order. Lines are
/// downscaled across (at most `maxSamples` samples), never along, so
/// offsets stay exact.
struct GrayFrame: Sendable {
    static let maxSamples = 64

    /// Lines along the scroll (the frame's height for a vertical scroll).
    let count: Int
    /// Samples per line.
    let samples: Int
    /// `count` x `samples`, line by line, 0-255 as Float.
    let values: [Float]

    /// From an 8-bit grayscale buffer of `width` x `height`, row by row.
    init(width: Int, height: Int, pixels: [UInt8], direction: ScrollDirection) {
        let lines = direction == .vertical ? height : width
        let across = direction == .vertical ? width : height
        let samples = max(1, min(Self.maxSamples, across))
        var values = [Float](repeating: 0, count: lines * samples)
        for line in 0..<lines {
            for sample in 0..<samples {
                let from = sample * across / samples
                let to = max(from + 1, (sample + 1) * across / samples)
                var sum: Float = 0
                for position in from..<to {
                    let index = direction == .vertical ? line * width + position : position * width + line
                    sum += Float(pixels[index])
                }
                values[line * samples + sample] = sum / Float(to - from)
            }
        }
        count = lines
        self.samples = samples
        self.values = values
    }

    /// Mean absolute difference of line `a` here and line `b` of `other`.
    func lineDifference(_ a: Int, _ other: GrayFrame, _ b: Int) -> Float {
        var sum: Float = 0
        let start = a * samples, otherStart = b * samples
        for index in 0..<samples {
            sum += abs(values[start + index] - other.values[otherStart + index])
        }
        return sum / Float(samples)
    }

    /// How many samples of line `a` here and line `b` of `other` differ by
    /// more than `threshold`.
    func differingSamples(_ a: Int, _ other: GrayFrame, _ b: Int, threshold: Float) -> Int {
        var count = 0
        let start = a * samples, otherStart = b * samples
        for index in 0..<samples where abs(values[start + index] - other.values[otherStart + index]) > threshold {
            count += 1
        }
        return count
    }

    func lineMean(_ line: Int) -> Float {
        var sum: Float = 0
        for index in 0..<samples { sum += values[line * samples + index] }
        return sum / Float(samples)
    }
}

struct ScrollStitcher: Sendable {
    /// Mean difference (of 255) under which two lines count as the same.
    static let tolerance: Float = 3
    /// A sample differing by more than this (of 255) counts as different
    /// when a shift is checked on the whole lines...
    static let sampleThreshold: Float = 24
    /// ...and a shift is no match when more than this share of the
    /// overlap's samples (at least 2) are different.
    static let maxDifferingShare: Float = 0.005
    /// The longest result, in pixels along the scroll.
    static let maxLength = 30_000

    enum Outcome: Equatable, Sendable {
        /// The first frame.
        case started
        /// Moved by this many lines since the last frame used.
        case appended(Int)
        /// No movement: not used.
        case skipped
        /// No overlap with the last frame used: the capture ends.
        case noOverlap
        /// Using it would pass `maxLength`: the capture ends.
        case tooLong
    }

    /// Where a used frame goes in the result, along the scroll.
    struct Placement: Equatable, Sendable {
        /// Index among the frames passed to `add` (skipped ones counted).
        let frame: Int
        let offset: Int
    }

    private(set) var placements: [Placement] = []
    private(set) var deltas: [Int] = []
    private(set) var stoppedEarly = false
    /// The sticky bands, in lines: identical in every frame used so far.
    private(set) var leadingBand = 0
    private(set) var trailingBand = 0
    private var last: GrayFrame?
    private var bandsKnown = false
    private var added = 0

    var framesUsed: Int { placements.count }
    var isFinished: Bool { stoppedEarly }

    /// Lines of the result: the last offset plus a whole frame.
    var length: Int {
        guard let lastPlacement = placements.last, let last else { return 0 }
        return lastPlacement.offset + last.count
    }

    @discardableResult
    mutating func add(_ frame: GrayFrame) -> Outcome {
        defer { added += 1 }
        guard !stoppedEarly else { return .noOverlap }
        guard let previous = last else {
            last = frame
            placements.append(Placement(frame: added, offset: 0))
            return .started
        }
        guard frame.count == previous.count, frame.samples == previous.samples else { return .skipped }
        let lines = frame.count
        // Identical lines at the same place at both ends.
        var leading = 0
        while leading < lines, frame.lineDifference(leading, previous, leading) <= Self.tolerance { leading += 1 }
        if leading == lines { return .skipped }
        var trailing = 0
        while trailing < lines - leading, frame.lineDifference(lines - 1 - trailing, previous, lines - 1 - trailing) <= Self.tolerance { trailing += 1 }
        let lead = bandsKnown ? min(leadingBand, leading) : leading
        let trail = bandsKnown ? min(trailingBand, trailing) : trailing
        let content = lines - lead - trail
        let minimumOverlap = max(4, content / 10)
        guard content > minimumOverlap else { return .skipped }

        // No overlap ends the capture, also after scrolling back (a move
        // back can't be told from a jump on repeating content).
        guard let delta = Self.offset(previous, frame, from: lead, content: content, minimumOverlap: minimumOverlap) else {
            stoppedEarly = true
            return .noOverlap
        }
        guard delta > 0 else { return .skipped }
        let offset = (placements.last?.offset ?? 0) + delta
        if offset + lines > Self.maxLength {
            stoppedEarly = true
            return .tooLong
        }
        leadingBand = lead
        trailingBand = trail
        bandsKnown = true
        placements.append(Placement(frame: added, offset: offset))
        deltas.append(delta)
        last = frame
        return .appended(delta)
    }

    /// How far `next`'s content moved on from `previous`'s: the smallest
    /// difference over every shift that leaves `minimumOverlap` lines,
    /// shortlisted on line means. Nil when nothing matches.
    static func offset(_ previous: GrayFrame, _ next: GrayFrame, from start: Int, content: Int, minimumOverlap: Int) -> Int? {
        let previousMeans = (0..<content).map { previous.lineMean(start + $0) }
        let nextMeans = (0..<content).map { next.lineMean(start + $0) }
        var candidates: [(shift: Int, cost: Float)] = []
        for shift in 0...(content - minimumOverlap) {
            let overlap = content - shift
            var sum: Float = 0
            for line in 0..<overlap { sum += abs(previousMeans[line + shift] - nextMeans[line]) }
            candidates.append((shift, sum / Float(overlap)))
        }
        candidates.sort { $0.cost != $1.cost ? $0.cost < $1.cost : $0.shift < $1.shift }
        var best: (shift: Int, cost: Float)?
        for candidate in candidates.prefix(8) where candidate.cost <= tolerance {
            let overlap = content - candidate.shift
            var sum: Float = 0
            var differing = 0
            for line in 0..<overlap {
                sum += previous.lineDifference(start + line + candidate.shift, next, start + line)
                differing += previous.differingSamples(start + line + candidate.shift, next, start + line, threshold: sampleThreshold)
            }
            let cost = sum / Float(overlap)
            // A small mean can hide real differences on content that
            // repeats (rows of a list that differ only in a number): a
            // shift with more than a few clearly different samples is no
            // match.
            let allowed = max(2, Int(Float(overlap * next.samples) * maxDifferingShare))
            if cost <= tolerance, differing <= allowed, best == nil || cost < best!.cost || (cost == best!.cost && candidate.shift < best!.shift) {
                best = (candidate.shift, cost)
            }
        }
        return best?.shift
    }

    // MARK: - Putting it together

    /// One piece of a frame in the result: lines `from..<to` of frame
    /// `frame` go at `at` along the scroll.
    struct Piece: Equatable, Sendable {
        let frame: Int
        let from: Int
        let to: Int
        let at: Int
    }

    /// The pieces in drawing order: the first frame but its trailing
    /// band, then from every later one only the lines it added (the last
    /// `delta` of its content), then the last frame's trailing band. So a
    /// frame after the first is only ever needed from line
    /// `lines - trailingBand - delta` on (`neededFrom`).
    func pieces(lines: Int) -> [Piece] {
        guard let first = placements.first else { return [] }
        let contentEnd = lines - trailingBand
        var result = [Piece(frame: first.frame, from: 0, to: contentEnd, at: 0)]
        for (index, placement) in placements.enumerated().dropFirst() {
            let delta = deltas[index - 1]
            result.append(Piece(frame: placement.frame, from: contentEnd - delta, to: contentEnd, at: placement.offset + contentEnd - delta))
        }
        if trailingBand > 0, let last = placements.last {
            result.append(Piece(frame: last.frame, from: contentEnd, to: lines, at: last.offset + contentEnd))
        }
        return result
    }

    /// The first line of a just appended frame that `pieces` can ask for,
    /// whatever later frames do to the bands (they only shrink).
    func neededFrom(lines: Int) -> Int {
        guard let delta = deltas.last else { return 0 }
        return max(0, lines - trailingBand - delta)
    }
}
