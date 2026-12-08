import Foundation

/// Local transcripts and captions (docs/local-transcripts.md): the parts
/// without any engine or storage around them, so the tests can use them.

/// A stretch of speech from the engine: its time and what was said.
struct TranscriptSegment: Equatable, Sendable {
    var start: Double
    var end: Double
    var text: String
}

/// One caption as the WebVTT file has it.
struct TranscriptCue: Equatable, Sendable {
    var start: Double
    var end: Double
    /// Its lines, unescaped.
    var lines: [String]

    var text: String { lines.joined(separator: " ") }
}

/// The WebVTT writer and reader. The writer follows the rules in
/// docs/transcript-vtt-vectors.json byte for byte (the desktop and mobile
/// apps pass the same vectors).
enum WebVTT {
    static let contentType = "text/vtt; charset=utf-8"
    static let maxLineLength = 42
    static let maxCueSeconds: Double = 7

    // MARK: - Writing

    /// The cues of the segments, in order.
    static func cues(_ segments: [TranscriptSegment]) -> [TranscriptCue] {
        var cues: [TranscriptCue] = []
        for segment in segments {
            let words = segment.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            guard !words.isEmpty else { continue }
            let lines = wrap(words)
            let total = words.reduce(0) { $0 + length($1) } + words.count - 1
            let duration = segment.end - segment.start
            // Lines two by two.
            var groups: [[String]] = []
            var index = 0
            while index < lines.count {
                groups.append(Array(lines[index..<min(index + 2, lines.count)]))
                index += 2
            }
            var starts: [Double] = []
            var before = 0
            for group in groups {
                starts.append(segment.start + duration * Double(before) / Double(total))
                before += length(group.joined(separator: " ")) + 1
            }
            for (number, group) in groups.enumerated() {
                let start = starts[number]
                let end = number + 1 < starts.count ? starts[number + 1] : segment.end
                let cueLength = end - start
                if group.count == 2, cueLength > maxCueSeconds {
                    let textLength = length(group.joined(separator: " "))
                    let middle = start + cueLength * Double(length(group[0]) + 1) / Double(textLength + 1)
                    cues.append(TranscriptCue(start: start, end: middle, lines: [group[0]]))
                    cues.append(TranscriptCue(start: middle, end: end, lines: [group[1]]))
                } else {
                    cues.append(TranscriptCue(start: start, end: end, lines: group))
                }
            }
        }
        return cues
    }

    /// The file: `WEBVTT`, a blank line, the cues separated by blank lines,
    /// a final newline.
    static func write(_ segments: [TranscriptSegment]) -> String {
        let cues = cues(segments)
        guard !cues.isEmpty else { return "WEBVTT\n" }
        let body = cues.map { cue in
            timestamp(cue.start) + " --> " + timestamp(cue.end) + "\n" + cue.lines.map(escape).joined(separator: "\n")
        }
        return "WEBVTT\n\n" + body.joined(separator: "\n\n") + "\n"
    }

    /// Greedy lines of at most 42 code points; a longer word stays whole on
    /// a line of its own.
    static func wrap(_ words: [String]) -> [String] {
        var lines: [String] = []
        var current = ""
        for word in words {
            if current.isEmpty {
                current = word
            } else if length(current) + 1 + length(word) <= maxLineLength {
                current += " " + word
            } else {
                lines.append(current)
                current = word
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// Unicode code points, as the vectors count.
    static func length(_ text: String) -> Int { text.unicodeScalars.count }

    /// `HH:MM:SS.mmm`, milliseconds rounded half up.
    static func timestamp(_ seconds: Double) -> String {
        let total = Int64((max(0, seconds) * 1000 + 0.5).rounded(.down))
        let ms = total % 1000
        let s = (total / 1000) % 60
        let m = (total / 60_000) % 60
        let h = total / 3_600_000
        return String(format: "%02lld:%02lld:%02lld.%03lld", h, m, s, ms)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: "\u{00A0}")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: - Reading

    /// The cues of a WebVTT file (Aktar's own or another app's): identifiers,
    /// settings after the times, NOTE and STYLE blocks are skipped.
    static func parse(_ vtt: String) -> [TranscriptCue] {
        let normalized = vtt.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [TranscriptCue] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init).filter { !$0.isEmpty }
            guard let timeIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timeIndex].components(separatedBy: "-->")
            guard parts.count == 2, let start = seconds(parts[0]),
                  let end = seconds(parts[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let text = lines[(timeIndex + 1)...].map(unescape)
            guard !text.isEmpty else { continue }
            cues.append(TranscriptCue(start: start, end: end, lines: text))
        }
        return cues
    }

    /// `HH:MM:SS.mmm` or `MM:SS.mmm` in seconds.
    static func seconds(_ raw: String) -> Double? {
        let parts = raw.trimmingCharacters(in: .whitespaces).split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3, let last = Double(parts[parts.count - 1]) else { return nil }
        let numbers = parts.dropLast().compactMap { Double($0) }
        guard numbers.count == parts.count - 1 else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 } * 60 + last
    }

    /// The transcript as text for the index: the cues' text, one per line.
    static func plainText(_ cues: [TranscriptCue]) -> String {
        cues.map(\.text).joined(separator: "\n")
    }

    /// Show Transcript's Copy and Save As .txt: `[HH:MM:SS] text` per cue.
    static func timestampedText(_ cues: [TranscriptCue]) -> String {
        cues.map { "[" + String(timestamp($0.start).prefix(8)) + "] " + $0.text }.joined(separator: "\n") + (cues.isEmpty ? "" : "\n")
    }
}

/// Words with their own timings (the older on-device engine gives these)
/// grouped into segments for the writer: a new one after a pause of a
/// second or more, after a sentence ends, or before it would pass 7 seconds
/// or two full lines.
enum TranscriptWords {
    struct Word: Equatable, Sendable {
        var start: Double
        var duration: Double
        var text: String
    }

    static func segments(_ words: [Word]) -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        var current: TranscriptSegment?
        for word in words where !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let end = word.start + max(0, word.duration)
            if var segment = current {
                let endsSentence = segment.text.last.map { ".?!\u{3002}\u{FF1F}\u{FF01}".contains($0) } ?? false
                let tooLong = end - segment.start > WebVTT.maxCueSeconds
                    || WebVTT.length(segment.text) + 1 + WebVTT.length(word.text) > 2 * WebVTT.maxLineLength
                if word.start - segment.end >= 1 || endsSentence || tooLong {
                    segments.append(segment)
                    current = TranscriptSegment(start: word.start, end: end, text: word.text)
                } else {
                    segment.text += " " + word.text
                    segment.end = max(segment.end, end)
                    current = segment
                }
            } else {
                current = TranscriptSegment(start: word.start, end: end, text: word.text)
            }
        }
        if let current { segments.append(current) }
        return segments
    }
}

/// Which uploads get a transcript (docs/local-transcripts.md, "Flow").
enum TranscriptEligibility {
    /// At most 2 hours.
    static let maxDuration: TimeInterval = 2 * 3600

    enum Problem: Equatable, Sendable {
        case notMedia, encrypted, requestFile, shareOnce, trashed, unsupportedDestination, tooLong
    }

    static let mediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "webm", "mkv", "avi", "mpg", "mpeg", "3gp",
        "mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac", "ogg", "oga", "opus",
    ]

    /// Video or audio, by type or (for a generic type) extension.
    static func isMedia(mimeType: String, filename: String) -> Bool {
        let type = SharePages.bareType(mimeType).lowercased()
        if type.hasPrefix("video/") || type.hasPrefix("audio/") { return true }
        if type.isEmpty || type == "application/octet-stream" {
            return mediaExtensions.contains((filename as NSString).pathExtension.lowercased())
        }
        return false
    }

    /// What keeps an upload from a transcript, or nil when it can have one.
    /// `destinationSupports`: the destination addresses files by key and
    /// makes their links from it (the .vtt goes next to the file).
    static func problem(mimeType: String, filename: String, isEncrypted: Bool, isRequestFile: Bool, isShareOnce: Bool,
                        isTrashed: Bool, destinationSupports: Bool) -> Problem? {
        if !isMedia(mimeType: mimeType, filename: filename) { return .notMedia }
        if isEncrypted { return .encrypted }
        if isRequestFile { return .requestFile }
        if isShareOnce { return .shareOnce }
        if isTrashed { return .trashed }
        if !destinationSupports { return .unsupportedDestination }
        return nil
    }

    /// The file's length, once it's known.
    static func problem(duration: TimeInterval) -> Problem? {
        duration > maxDuration ? .tooLong : nil
    }

    /// `<file key>.vtt`.
    static func transcriptKey(forFileKey key: String) -> String { key + ".vtt" }
}

/// Caption languages: BCP 47 tags and their names.
enum TranscriptLanguage {
    /// The language's name in that language ("English", "Türkçe"), for the
    /// page's caption label.
    static func label(for tag: String) -> String {
        let locale = Locale(identifier: tag)
        let code = locale.language.languageCode?.identifier ?? tag
        guard let name = locale.localizedString(forLanguageCode: code), !name.isEmpty else { return tag }
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    /// The tag of a locale ("en-US").
    static func tag(_ locale: Locale) -> String {
        locale.identifier(.bcp47)
    }
}
