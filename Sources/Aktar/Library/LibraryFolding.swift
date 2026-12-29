import Foundation

/// Folding for tag and collection names, search and the text index
/// (docs/library.md, "Folding"), the same on every platform: Unicode NFKD,
/// drop combining marks (general category Mn), map dotless i to i,
/// lowercase without a locale, NFC, then collapse runs of whitespace
/// (Unicode White_Space) to one space and trim. The shared vectors are in
/// docs/library-fold-vectors.json.
enum LibraryFolding {
    static func fold(_ text: String) -> String {
        if let folded = foldASCII(text) { return folded }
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

    /// Links, keys and most names are plain ASCII, where all that's left to
    /// do is lowercase the letters and collapse the whitespace; nil for any
    /// other text.
    private static func foldASCII(_ text: String) -> String? {
        var text = text
        return text.withUTF8 { bytes -> String? in
            guard bytes.allSatisfy({ $0 < 0x80 }) else { return nil }
            return String(unsafeUninitializedCapacity: bytes.count) { output in
                var count = 0
                var pendingSpace = false
                for byte in bytes {
                    // White_Space below U+0080: tab to carriage return, space.
                    if byte == 0x20 || (0x09...0x0D).contains(byte) {
                        pendingSpace = count > 0
                        continue
                    }
                    if pendingSpace {
                        output[count] = 0x20
                        count += 1
                        pendingSpace = false
                    }
                    output[count] = (0x41...0x5A).contains(byte) ? byte | 0x20 : byte
                    count += 1
                }
                return count
            }
        }
    }
}
