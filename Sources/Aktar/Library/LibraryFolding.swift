import Foundation

/// Folding for tag and collection names, search and the text index
/// (docs/library.md, "Folding"), the same on every platform: Unicode NFKD,
/// drop combining marks (general category Mn), map dotless i to i,
/// lowercase without a locale, NFC, then collapse runs of whitespace
/// (Unicode White_Space) to one space and trim. The shared vectors are in
/// docs/library-fold-vectors.json.
enum LibraryFolding {
    static func fold(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark { continue }
            // U+0131 LATIN SMALL LETTER DOTLESS I.
            scalars.append(scalar.value == 0x131 ? "i" : scalar)
        }
        let lowered = String(scalars).lowercased().precomposedStringWithCanonicalMapping
        var result = ""
        result.reserveCapacity(lowered.utf8.count)
        var pendingSpace = false
        for scalar in lowered.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !result.isEmpty
                continue
            }
            if pendingSpace {
                result.append(" ")
                pendingSpace = false
            }
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}
