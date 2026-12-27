import Foundation

/// New Note (docs/share-pages.md, part 9): a text written in Aktar and
/// shared as a text page. One draft, kept until New Note starts another,
/// and tied to its upload once it has one, so sharing it again updates the
/// page at the same link.
struct NoteDraft: Codable, Equatable {
    enum Format: String, Codable, CaseIterable {
        case markdown
        case plain
    }

    var name = ""
    var text = ""
    var format = Format.markdown
    /// The upload it was shared as.
    var recordID: UUID?
    /// The text as last shared, to tell whether there's something new.
    var sharedText: String?

    var hasContent: Bool { ClipboardText.hasContent(text) }
    var hasUnsharedChanges: Bool { hasContent && text != sharedText }

    static let maxNameLength = 60

    /// The file's name: the typed one, or the first line's words. A typed
    /// text extension stays ("deploy.sh" is shown as shell code); anything
    /// else gets the format's.
    var filename: String {
        let typed = Self.cleaned(name)
        if !typed.isEmpty {
            let ext = (typed as NSString).pathExtension.lowercased()
            if !ext.isEmpty, !(typed as NSString).deletingPathExtension.isEmpty, Self.isTextExtension(ext) { return typed }
        }
        let first = text.split(whereSeparator: \.isNewline).lazy
            .map { Self.cleaned(String($0).replacingOccurrences(of: #"^\s*(#{1,6}|[-*+>])\s+"#, with: "", options: .regularExpression)) }
            .first { !$0.isEmpty }
        let base = !typed.isEmpty ? typed : first ?? "note"
        return base + (format == .markdown ? ".md" : ".txt")
    }

    private static func isTextExtension(_ ext: String) -> Bool {
        ["txt", "log", "csv", "tsv"].contains(ext) || SharePages.syntax(forFilename: "x." + ext) != "text"
    }

    /// Without the characters file systems refuse and the marks of
    /// Markdown's emphasis and code, on one line, 60 characters at most.
    static func cleaned(_ raw: String) -> String {
        let refused = CharacterSet(charactersIn: "/\\:*?\"<>|`").union(.controlCharacters).union(.newlines)
        let words = raw.components(separatedBy: refused).joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let edges = CharacterSet(charactersIn: ". ")
        return String(words.trimmingCharacters(in: edges).prefix(maxNameLength)).trimmingCharacters(in: edges)
    }

    // MARK: - Keeping it

    static var fileURL: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Aktar", isDirectory: true).appendingPathComponent("note-draft.json")
    }

    static func load(from url: URL = fileURL) -> NoteDraft {
        guard let data = try? Data(contentsOf: url) else { return NoteDraft() }
        return (try? JSONDecoder().decode(NoteDraft.self, from: data)) ?? NoteDraft()
    }

    func save(to url: URL = fileURL) {
        guard self != NoteDraft() else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}
