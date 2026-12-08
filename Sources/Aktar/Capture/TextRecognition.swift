import Foundation
import Vision

/// Copy Text from Screen (docs/text-from-screen.md): the text in an image,
/// read on this Mac with Vision, as plain text, Markdown or JSON.
enum TextRecognition {
    /// A run of text and its box, in fractions of the image with the origin
    /// at the top left (Vision's is the bottom left).
    struct Piece: Equatable {
        var text: String
        var box: CGRect
    }

    /// What Copy Text from Screen puts on the clipboard.
    enum Format: String, CaseIterable, Identifiable {
        case plain, markdown, json
        static let settingKey = "textFromScreenFormat"
        var id: String { rawValue }

        static var current: Format {
            UserDefaults.standard.string(forKey: settingKey).flatMap(Format.init(rawValue:)) ?? .plain
        }
    }

    /// The image's text, line by line in reading order; empty when there's
    /// none. Vision picks the language itself; `languages` (BCP 47) come
    /// first when given.
    static func text(in imageURL: URL, languages: [String] = []) -> String {
        format(rows(from: pieces(in: imageURL, languages: languages)), as: .plain)
    }

    /// What Vision read, one piece per observation.
    static func pieces(in imageURL: URL, languages: [String] = []) -> [Piece] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        if !languages.isEmpty {
            let supported = (try? request.supportedRecognitionLanguages()) ?? []
            request.recognitionLanguages = languages.filter { language in
                supported.contains { $0.lowercased().hasPrefix(language.lowercased().prefix(2)) }
            }
        }
        let handler = VNImageRequestHandler(url: imageURL, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { Piece(text: $0.string, box: topLeft(observation.boundingBox)) }
        }
    }

    /// Lines top to bottom; pieces on the same line (a table's cells, two
    /// columns of a toolbar) joined by a tab, left to right. `pieces` have
    /// Vision's boxes (origin bottom left).
    static func lines(from pieces: [(box: CGRect, text: String)]) -> String {
        format(rows(from: pieces.map { Piece(text: $0.text, box: topLeft($0.box)) }), as: .plain)
    }

    private static func topLeft(_ box: CGRect) -> CGRect {
        CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }

    // MARK: Rows (docs/text-from-screen.md, "Pieces and rows")

    static func rows(from pieces: [Piece]) -> [[Piece]] {
        let trimmed = pieces
            .map { Piece(text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines), box: $0.box) }
            .filter { !$0.text.isEmpty }
            .sorted { a, b in
                if a.box.midY != b.box.midY { return a.box.midY < b.box.midY }
                if a.box.minX != b.box.minX { return a.box.minX < b.box.minX }
                return a.text < b.text
            }
        var rows: [[Piece]] = []
        for piece in trimmed {
            if let first = rows.last?.first, abs(first.box.midY - piece.box.midY) < first.box.height / 2 {
                rows[rows.count - 1].append(piece)
            } else {
                rows.append([piece])
            }
        }
        return rows.map { row in
            row.sorted { a, b in a.box.minX != b.box.minX ? a.box.minX < b.box.minX : a.text < b.text }
        }
    }

    // MARK: Formats

    static func format(_ rows: [[Piece]], as format: Format) -> String {
        switch format {
        case .plain: plain(rows)
        case .markdown: markdown(rows)
        case .json: json(rows)
        }
    }

    private static func plain(_ rows: [[Piece]]) -> String {
        rows.map { $0.map(\.text).joined(separator: "\t") }.joined(separator: "\n")
    }

    private static func markdown(_ rows: [[Piece]]) -> String {
        enum Block { case text([String]), table([String]) }
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "|", with: "\\|")
        }
        var blocks: [Block] = []
        var index = 0
        while index < rows.count {
            var end = index
            while end < rows.count, rows[end].count >= 2 { end += 1 }
            if end - index >= 2 {
                let table = rows[index..<end]
                let columns = table.map(\.count).max() ?? 0
                var lines: [String] = []
                for (offset, row) in table.enumerated() {
                    let cells = row.map { escape($0.text) } + Array(repeating: "", count: columns - row.count)
                    lines.append("| " + cells.joined(separator: " | ") + " |")
                    if offset == 0 { lines.append("|" + Array(repeating: " --- ", count: columns).joined(separator: "|") + "|") }
                }
                blocks.append(.table(lines))
                index = end
            } else {
                let line = rows[index].map(\.text).joined(separator: " ")
                if case .text(let lines) = blocks.last {
                    blocks[blocks.count - 1] = .text(lines + [line])
                } else {
                    blocks.append(.text([line]))
                }
                index += 1
            }
        }
        return blocks.map { block in
            switch block {
            case .text(let lines), .table(let lines): lines.joined(separator: "\n")
            }
        }.joined(separator: "\n\n")
    }

    private static func json(_ rows: [[Piece]]) -> String {
        // A decimal, so JSONSerialization writes 0.0333 and not 0.033300000000000003.
        func rounded(_ value: CGFloat) -> NSDecimalNumber {
            NSDecimalNumber(string: String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), Double(value)))
        }
        let object: [String: Any] = [
            "format": "aktar-text",
            "version": 1,
            "text": plain(rows),
            "rows": rows.map { row in
                ["cells": row.map { piece in
                    ["text": piece.text, "box": [rounded(piece.box.minX), rounded(piece.box.minY), rounded(piece.box.width), rounded(piece.box.height)]] as [String: Any]
                }]
            },
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
