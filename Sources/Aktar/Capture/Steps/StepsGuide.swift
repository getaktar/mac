import Foundation

/// What a step capture's Finish uploads with its files
/// (docs/capture-editor.md, "Step capture"): the guide's title, each
/// step's one-line caption (the page's `files[].note`) and whether the
/// Markdown version is copied. Pure, for the tests.
struct StepsGuide: Sendable, Hashable {
    var title: String
    /// By step, in order; empty when a step has none.
    var notes: [String]
    var copyMarkdown: Bool

    init(title: String, notes: [String], copyMarkdown: Bool = false) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.isEmpty ? Self.defaultTitle() : trimmed
        self.notes = notes.map(Self.caption)
        self.copyMarkdown = copyMarkdown
    }

    /// "Steps 8 Dec 2026".
    static func defaultTitle(date: Date = .now, locale: Locale = .current) -> String {
        let day = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale))
        return String(localized: "Steps \(day)")
    }

    /// One line, at most the page's 500 characters.
    static func caption(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(line.unicodeScalars.prefix(SharePageNoteLimit.value))
    }

    /// The caption of the step at `index`, nil when it has none.
    func note(at index: Int) -> String? {
        guard notes.indices.contains(index), !notes[index].isEmpty else { return nil }
        return notes[index]
    }

    /// `# title`, the page's link when there is one, then `## 1. caption`
    /// and `![](url)` for every step that made it (`files`: the step's
    /// index and its file's link).
    func markdown(pageLink: String?, files: [(Int, String)]) -> String {
        var blocks = ["# " + title]
        if let pageLink { blocks.append(pageLink) }
        for (number, file) in files.enumerated() {
            let caption = note(at: file.0) ?? ""
            blocks.append(("## \(number + 1). " + caption).trimmingCharacters(in: .whitespaces))
            blocks.append("![](\(file.1))")
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }
}

/// `SharePages.noteLimit`, without needing the share page code here.
enum SharePageNoteLimit {
    static let value = 500
}
