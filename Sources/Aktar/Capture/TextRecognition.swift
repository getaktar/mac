import Foundation
import Vision

/// Copy Text from Screen (docs/text-from-screen.md): the text in an image,
/// read on this Mac with Vision.
enum TextRecognition {
    /// The image's text, line by line in reading order; empty when there's
    /// none. Vision picks the language itself; `languages` (BCP 47) come
    /// first when given.
    static func text(in imageURL: URL, languages: [String] = []) -> String {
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
        guard (try? handler.perform([request])) != nil else { return "" }
        return lines(from: (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { (box: observation.boundingBox, text: $0.string) }
        })
    }

    /// Lines top to bottom; pieces on the same line (a table's cells, two
    /// columns of a toolbar) joined by a tab, left to right.
    static func lines(from pieces: [(box: CGRect, text: String)]) -> String {
        let sorted = pieces.sorted { $0.box.midY > $1.box.midY }
        var rows: [[(box: CGRect, text: String)]] = []
        for piece in sorted {
            // Vision's origin is the bottom left; a piece whose middle is
            // inside the row's first piece is on the same line.
            if let first = rows.last?.first, abs(first.box.midY - piece.box.midY) < first.box.height / 2 {
                rows[rows.count - 1].append(piece)
            } else {
                rows.append([piece])
            }
        }
        return rows
            .map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: "\t") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
