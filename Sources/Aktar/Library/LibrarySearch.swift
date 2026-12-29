import Foundation

/// A file's kind by its MIME type, for `type:` and Statistics.
enum LibraryFileKind: String, CaseIterable, Sendable {
    case image, video, audio, pdf, text, archive, other

    static let archiveTypes: Set<String> = [
        "application/zip", "application/x-7z-compressed", "application/x-tar",
        "application/gzip", "application/x-gzip", "application/x-rar-compressed", "application/vnd.rar",
    ]

    static func of(mimeType raw: String) -> LibraryFileKind {
        let type = SharePages.bareType(raw).lowercased()
        if type.hasPrefix("image/") { return .image }
        if type.hasPrefix("video/") { return .video }
        if type.hasPrefix("audio/") { return .audio }
        if type == "application/pdf" { return .pdf }
        if SharePages.isTextType(type) { return .text }
        if archiveTypes.contains(type) { return .archive }
        return .other
    }

    var label: String {
        switch self {
        case .image: String(localized: "Images")
        case .video: String(localized: "Videos")
        case .audio: String(localized: "Audio")
        case .pdf: String(localized: "PDFs")
        case .text: String(localized: "Text")
        case .archive: String(localized: "Archives")
        case .other: String(localized: "Other")
        }
    }
}

/// The search syntax (docs/library.md, part 2): words ANDed, each folded
/// and matched as a substring, quoted phrases, and filters.
struct LibraryQuery: Equatable {
    enum Term: Equatable {
        /// Folded; a phrase is one word with spaces.
        case word(String)
        /// `tag:` (folded name, exact).
        case tag(String)
        case collection(String)
        case starred
        case hasNote
        case hasTag
        case hasText
        case type(LibraryFileKind)
        /// `dest:` folded prefix of the destination's name.
        case destination(String)
        /// Local day, inclusive.
        case after(Date)
        /// Local day, exclusive.
        case before(Date)
    }

    struct Clause: Equatable {
        var term: Term
        var negated: Bool
    }

    var clauses: [Clause] = []

    var isEmpty: Bool { clauses.isEmpty }

    /// The plain words (not negated), for the image text index and
    /// snippets.
    var positiveWords: [String] {
        clauses.compactMap { clause in
            if case .word(let word) = clause.term, !clause.negated { return word }
            return nil
        }
    }

    var usesImageText: Bool {
        clauses.contains { clause in
            switch clause.term {
            case .word, .hasText: return true
            default: return false
            }
        }
    }

    static func parse(_ raw: String, calendar: Calendar = .current) -> LibraryQuery {
        var query = LibraryQuery()
        for token in tokenize(raw) {
            if token.isPhrase {
                let word = LibraryFolding.fold(token.text)
                if !word.isEmpty { query.clauses.append(Clause(term: .word(word), negated: token.negated)) }
                continue
            }
            var text = token.text
            var negated = false
            if text.hasPrefix("-"), text.count > 1 || token.quotedValue != nil {
                negated = true
                text.removeFirst()
            }
            if let term = filter(text, quotedValue: token.quotedValue, calendar: calendar) {
                query.clauses.append(Clause(term: term, negated: negated))
            } else {
                let word = LibraryFolding.fold(text + (token.quotedValue ?? ""))
                if !word.isEmpty { query.clauses.append(Clause(term: .word(word), negated: negated)) }
            }
        }
        return query
    }

    /// A `name:value` filter, or nil when it's a plain word (an unknown
    /// name, or a value that isn't valid for it, so `https://...` still
    /// works).
    private static func filter(_ text: String, quotedValue: String?, calendar: Calendar) -> Term? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let name = text[..<colon].lowercased()
        let rawValue = quotedValue ?? String(text[text.index(after: colon)...])
        let value = LibraryFolding.fold(rawValue)
        guard !value.isEmpty else { return nil }
        switch name {
        case "tag": return .tag(value)
        case "in": return .collection(value)
        case "is": return value == "starred" ? .starred : nil
        case "has":
            switch value {
            case "note": return .hasNote
            case "tag": return .hasTag
            case "text": return .hasText
            default: return nil
            }
        case "type": return LibraryFileKind(rawValue: value).map(Term.type)
        case "dest": return .destination(value)
        case "after": return day(value, calendar: calendar).map(Term.after)
        case "before": return day(value, calendar: calendar).map(Term.before)
        default: return nil
        }
    }

    private static func day(_ value: String, calendar: Calendar) -> Date? {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, value.count == 10 else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        guard let date = calendar.date(from: components),
              calendar.component(.month, from: date) == parts[1], calendar.component(.day, from: date) == parts[2] else { return nil }
        return calendar.startOfDay(for: date)
    }

    private struct Token {
        var text: String
        /// A quoted phrase ("build failed", -"build failed"): always words.
        var isPhrase = false
        var negated = false
        /// `name:"value"`: the part in quotes.
        var quotedValue: String?
    }

    /// Splits on whitespace, keeping quoted runs together: `"a b"`,
    /// `tag:"a b"`, `-"a b"`. An unclosed quote runs to the end.
    private static func tokenize(_ raw: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var quoted: String?
        var isPhrase = false
        var negatedPhrase = false
        var inQuote = false
        var started = false

        func flush() {
            defer {
                current = ""
                quoted = nil
                isPhrase = false
                negatedPhrase = false
                started = false
            }
            guard started else { return }
            if isPhrase {
                tokens.append(Token(text: quoted ?? "", isPhrase: true, negated: negatedPhrase))
            } else {
                tokens.append(Token(text: current, quotedValue: quoted))
            }
        }

        for character in raw {
            if inQuote {
                if character == "\"" { inQuote = false } else { quoted = (quoted ?? "") + String(character) }
                continue
            }
            if character == "\"" {
                inQuote = true
                if quoted == nil {
                    if current.isEmpty || current == "-" {
                        isPhrase = true
                        negatedPhrase = current == "-"
                    }
                    quoted = ""
                }
                started = true
                continue
            }
            if character.isWhitespace {
                flush()
                continue
            }
            started = true
            if quoted != nil {
                // Text right after a closing quote stays with it.
                quoted! += String(character)
            } else {
                current.append(character)
            }
        }
        flush()
        return tokens
    }
}

/// What the search needs of one upload.
struct LibrarySearchItem {
    var id: UUID
    var mimeType: String
    var destinationName: String
    var createdAt: Date
    var isStarred: Bool
    var hasNote: Bool
    /// Its name, link, key and note.
    var text: LibrarySearchText
    /// Folded names.
    var tagNames: [String]
    var collectionNames: [String]

    init(id: UUID, text: LibrarySearchText, mimeType: String, destinationName: String, createdAt: Date, isStarred: Bool,
         hasNote: Bool, tagNames: [String], collectionNames: [String]) {
        self.id = id
        self.text = text
        self.mimeType = mimeType
        self.destinationName = destinationName
        self.createdAt = createdAt
        self.isStarred = isStarred
        self.hasNote = hasNote
        self.tagNames = tagNames
        self.collectionNames = collectionNames
    }

    init(id: UUID, filename: String, url: String, objectKey: String, mimeType: String, destinationName: String, createdAt: Date,
         isStarred: Bool, note: String?, tagNames: [String], collectionNames: [String]) {
        self.init(id: id, text: LibrarySearchText(filename: filename, url: url, objectKey: objectKey, note: note), mimeType: mimeType,
                  destinationName: destinationName, createdAt: createdAt, isStarred: isStarred, hasNote: !(note?.isEmpty ?? true),
                  tagNames: tagNames, collectionNames: collectionNames)
    }
}

/// The text of an upload that words are looked for in, folded the first
/// time one is and kept: folding every name and link again for each letter
/// typed is what made searching a long history slow.
final class LibrarySearchText {
    private var fields: [String]
    private var folded: String?

    init(filename: String, url: String, objectKey: String, note: String?) {
        fields = [filename, url, objectKey] + (note.map { [$0] } ?? [])
    }

    /// Whether one of the fields has `word` (folded) in it, compared as the
    /// other platforms do: by code point, not by whole characters.
    func contains(_ word: String) -> Bool {
        if folded == nil {
            // A folded text has no line breaks, so a word never matches
            // across two fields.
            var text = fields.map(LibraryFolding.fold).joined(separator: "\n")
            text.makeContiguousUTF8()
            folded = text
            fields = []
        }
        return folded!.containsBytes(of: word)
    }
}

extension String {
    /// Whether the bytes of `other` are in this text. Between two folded
    /// texts it's what `contains` answers, a good deal quicker.
    func containsBytes(of other: String) -> Bool {
        var text = self, other = other
        return text.withUTF8 { text in
            other.withUTF8 { other in
                guard let needle = other.baseAddress, !other.isEmpty else { return true }
                guard let haystack = text.baseAddress else { return false }
                return memmem(haystack, text.count, needle, other.count) != nil
            }
        }
    }
}

/// Image text matches from the text index (part 5), merged into the
/// in-memory search.
struct LibraryTextMatches {
    /// Per folded word, the uploads whose image text contains it.
    var byWord: [String: Set<UUID>] = [:]
    /// Uploads where text was found (`has:text`).
    var withText: Set<UUID> = []

    static let none = LibraryTextMatches()
}

enum LibrarySearch {
    /// Whether `item` matches every clause. `knownTags` and
    /// `knownCollections` are the folded names that exist: `tag:` with an
    /// unknown name matches nothing.
    static func matches(_ item: LibrarySearchItem, query: LibraryQuery, text: LibraryTextMatches = .none) -> Bool {
        query.clauses.allSatisfy { clause in
            matches(item, term: clause.term, text: text) != clause.negated
        }
    }

    /// Whether `item` matched only through its image text: some word was
    /// found in the image and not in its other fields.
    static func matchedByTextOnly(_ item: LibrarySearchItem, query: LibraryQuery, text: LibraryTextMatches) -> Bool {
        query.positiveWords.contains { word in
            !fieldsContain(item, word) && (text.byWord[word]?.contains(item.id) ?? false)
        }
    }

    private static func matches(_ item: LibrarySearchItem, term: LibraryQuery.Term, text: LibraryTextMatches) -> Bool {
        switch term {
        case .word(let word):
            return fieldsContain(item, word) || (text.byWord[word]?.contains(item.id) ?? false)
        case .tag(let name):
            return item.tagNames.contains(name)
        case .collection(let name):
            return item.collectionNames.contains(name)
        case .starred:
            return item.isStarred
        case .hasNote:
            return item.hasNote
        case .hasTag:
            return !item.tagNames.isEmpty
        case .hasText:
            return text.withText.contains(item.id)
        case .type(let kind):
            return LibraryFileKind.of(mimeType: item.mimeType) == kind
        case .destination(let prefix):
            return LibraryFolding.fold(item.destinationName).hasPrefix(prefix)
        case .after(let day):
            return item.createdAt >= day
        case .before(let day):
            return item.createdAt < day
        }
    }

    static func fieldsContain(_ item: LibrarySearchItem, _ word: String) -> Bool {
        item.text.contains(word)
            || item.tagNames.contains { $0.containsBytes(of: word) }
            || item.collectionNames.contains { $0.containsBytes(of: word) }
    }

    /// The first `tag:` name of the query that no tag has, for the empty
    /// state ("No tag named ...").
    static func unknownTag(in query: LibraryQuery, known: Set<String>) -> String? {
        for clause in query.clauses {
            if case .tag(let name) = clause.term, !clause.negated, !known.contains(name) { return name }
        }
        return nil
    }

    /// The `tag:` / `in:` name being typed at the end of `text`, for the
    /// completion menu: the term ("tag" or "in") and what's typed so far.
    static func completionContext(_ text: String) -> (term: String, typed: String)? {
        let last = text.split(separator: " ", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        var token = last.hasPrefix("-") ? String(last.dropFirst()) : last
        for term in ["tag", "in"] where token.lowercased().hasPrefix(term + ":") {
            token = String(token.dropFirst(term.count + 1))
            if token.hasPrefix("\"") { token.removeFirst() }
            return (term, token)
        }
        return nil
    }

    /// `text` with its last term completed to `name` (quoted when it has a
    /// space), and a space after.
    static func complete(_ text: String, term: String, name: String) -> String {
        var parts = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        let negated = parts.last?.hasPrefix("-") ?? false
        let value = name.contains(" ") ? "\"\(name)\"" : name
        let completed = (negated ? "-" : "") + term + ":" + value
        if parts.isEmpty { parts = [completed] } else { parts[parts.count - 1] = completed }
        return parts.joined(separator: " ") + " "
    }

    /// The line of `text` with the first match, the match in bold, cut to
    /// about 80 characters around it.
    static func snippet(text: String, words: [String]) -> AttributedString? {
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            let folded = LibraryFolding.fold(line)
            guard let word = words.first(where: { !$0.isEmpty && folded.contains($0) }) else { continue }
            return snippetLine(line, word: word)
        }
        return nil
    }

    /// Finds `word` (folded) in `line` by folding a growing window, since
    /// folding can change lengths.
    static func snippetLine(_ line: String, word: String, width: Int = 80) -> AttributedString {
        let characters = Array(line.replacingOccurrences(of: "\t", with: " "))
        var matchStart: Int?
        var matchEnd = 0
        outer: for start in characters.indices where !characters[start].isWhitespace {
            var end = start
            while end < characters.count, end - start <= word.count * 3 + 2 {
                end += 1
                let piece = LibraryFolding.fold(String(characters[start..<end]))
                if piece == word {
                    matchStart = start
                    matchEnd = end
                    break outer
                }
                if !word.hasPrefix(piece) && !piece.isEmpty { break }
            }
        }
        guard let matchStart else {
            return AttributedString(String(characters.prefix(width)))
        }
        let room = max(0, width - (matchEnd - matchStart))
        var from = max(0, matchStart - room / 2)
        let to = min(characters.count, from + width)
        from = max(0, min(from, to - width))
        var result = AttributedString(from > 0 ? "\u{2026}" : "")
        result += AttributedString(String(characters[from..<matchStart]))
        var bold = AttributedString(String(characters[matchStart..<min(matchEnd, to)]))
        bold.inlinePresentationIntent = .stronglyEmphasized
        result += bold
        if matchEnd < to { result += AttributedString(String(characters[matchEnd..<to])) }
        if to < characters.count { result += AttributedString("\u{2026}") }
        return result
    }
}
