import Foundation

/// Adding and removing a file's captions in a page written earlier
/// (docs/local-transcripts.md, step 3): the page's data is read back with
/// its keys in order, the file's `captions` set or left out, and the data
/// written again in place. Nothing else in the page changes, byte for byte.
extension SharePages {
    /// The page with `captions` on the file at `key` (every entry whose link
    /// ends with the key: a page or a gallery), or without them when nil or
    /// empty. Nil when the HTML isn't a page Aktar wrote or doesn't list
    /// the file.
    static func settingCaptions(_ captions: [SharePage.Caption]?, forFileKey key: String, inPageHTML html: String) -> String? {
        guard let start = html.range(of: #"<script id="aktar-data" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              case .fields(var fields)? = JSJSON.parse(String(html[start.upperBound..<end.lowerBound])),
              let filesIndex = fields.firstIndex(where: { $0.key == "files" }),
              case .array(var files) = fields[filesIndex].value else { return nil }
        let suffix = "/" + encodePath(key)
        var matched = false
        for (index, file) in files.enumerated() {
            guard case .fields(var entry) = file,
                  case .string(let url)? = entry.first(where: { $0.key == "url" })?.value,
                  let path = URLComponents(string: url)?.percentEncodedPath, path.hasSuffix(suffix) else { continue }
            matched = true
            entry.removeAll { $0.key == "captions" }
            if let captions, !captions.isEmpty {
                // After `thumb`, before `chapters` and `note`, as the
                // reference writes them.
                let at = (entry.firstIndex { $0.key == "thumb" } ?? entry.count - 1) + 1
                entry.insert(JSJSON.Field(key: "captions", value: .array(captions.map(\.dataValue))), at: min(at, entry.count))
            }
            files[index] = .fields(entry)
        }
        guard matched else { return nil }
        fields[filesIndex] = JSJSON.Field(key: "files", value: .array(files))
        var result = html
        result.replaceSubrange(start.upperBound..<end.lowerBound, with: escapeJSON(JSJSON.fields(fields).serialized))
        return result
    }

    /// The captions a page lists for the file at `key`, nil when none.
    static func captions(forFileKey key: String, inPageHTML html: String) -> [SharePage.Caption]? {
        guard let start = html.range(of: #"<script id="aktar-data" type="application/json">"#),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              case .fields(let fields)? = JSJSON.parse(String(html[start.upperBound..<end.lowerBound])),
              case .array(let files)? = fields.first(where: { $0.key == "files" })?.value else { return nil }
        let suffix = "/" + encodePath(key)
        for case .fields(let entry) in files {
            guard case .string(let url)? = entry.first(where: { $0.key == "url" })?.value,
                  URLComponents(string: url)?.percentEncodedPath.hasSuffix(suffix) == true,
                  case .array(let list)? = entry.first(where: { $0.key == "captions" })?.value else { continue }
            return list.compactMap { item in
                guard case .fields(let caption) = item, case .string(let url)? = caption.first(where: { $0.key == "url" })?.value else { return nil }
                func string(_ name: String) -> String? {
                    if case .string(let value)? = caption.first(where: { $0.key == name })?.value { return value }
                    return nil
                }
                return SharePage.Caption(url: url, lang: string("lang"), label: string("label"))
            }
        }
        return nil
    }
}

extension JSJSON {
    /// Reads JSON keeping the order of object keys (JSONSerialization
    /// doesn't). Integers only: the page data has no other numbers. Nil for
    /// anything it can't read.
    static func parse(_ text: String) -> JSJSON? {
        var parser = Parser(scalars: Array(text.unicodeScalars))
        guard let value = parser.value() else { return nil }
        parser.skipSpace()
        return parser.index == parser.scalars.count ? value : nil
    }

    private struct Parser {
        let scalars: [Unicode.Scalar]
        var index = 0

        init(scalars: [Unicode.Scalar]) { self.scalars = scalars }

        mutating func skipSpace() {
            while index < scalars.count, [" ", "\n", "\r", "\t"].contains(scalars[index]) { index += 1 }
        }

        mutating func value() -> JSJSON? {
            skipSpace()
            guard index < scalars.count else { return nil }
            switch scalars[index] {
            case "{": return object()
            case "[": return array()
            case "\"": return string().map(JSJSON.string)
            case "t": return literal("true", .bool(true))
            case "f": return literal("false", .bool(false))
            case "n": return literal("null", .null)
            default: return number()
            }
        }

        mutating func literal(_ word: String, _ value: JSJSON) -> JSJSON? {
            let word = Array(word.unicodeScalars)
            guard index + word.count <= scalars.count, Array(scalars[index..<index + word.count]) == word else { return nil }
            index += word.count
            return value
        }

        mutating func number() -> JSJSON? {
            var digits = ""
            if index < scalars.count, scalars[index] == "-" { digits.append("-"); index += 1 }
            while index < scalars.count, ("0"..."9").contains(scalars[index]) {
                digits.unicodeScalars.append(scalars[index])
                index += 1
            }
            if index < scalars.count, [".", "e", "E"].contains(scalars[index]) { return nil }
            return Int64(digits).map(JSJSON.int)
        }

        mutating func string() -> String? {
            guard scalars[index] == "\"" else { return nil }
            index += 1
            var out = String.UnicodeScalarView()
            while index < scalars.count {
                let scalar = scalars[index]
                index += 1
                if scalar == "\"" { return String(out) }
                guard scalar == "\\" else { out.append(scalar); continue }
                guard index < scalars.count else { return nil }
                let escape = scalars[index]
                index += 1
                switch escape {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                case "b": out.append("\u{08}")
                case "f": out.append("\u{0C}")
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "u":
                    guard var code = hex4() else { return nil }
                    if (0xD800..<0xDC00).contains(code), index + 1 < scalars.count, scalars[index] == "\\", scalars[index + 1] == "u" {
                        index += 2
                        guard let low = hex4(), (0xDC00..<0xE000).contains(low) else { return nil }
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    }
                    guard let decoded = Unicode.Scalar(code) else { return nil }
                    out.append(decoded)
                default: return nil
                }
            }
            return nil
        }

        mutating func hex4() -> UInt32? {
            guard index + 4 <= scalars.count else { return nil }
            var text = ""
            for scalar in scalars[index..<index + 4] { text.unicodeScalars.append(scalar) }
            index += 4
            return UInt32(text, radix: 16)
        }

        mutating func array() -> JSJSON? {
            index += 1
            var items: [JSJSON] = []
            skipSpace()
            if index < scalars.count, scalars[index] == "]" { index += 1; return .array(items) }
            while true {
                guard let item = value() else { return nil }
                items.append(item)
                skipSpace()
                guard index < scalars.count else { return nil }
                if scalars[index] == "," { index += 1; continue }
                if scalars[index] == "]" { index += 1; return .array(items) }
                return nil
            }
        }

        mutating func object() -> JSJSON? {
            index += 1
            var fields: [JSJSON.Field] = []
            skipSpace()
            if index < scalars.count, scalars[index] == "}" { index += 1; return .fields(fields) }
            while true {
                skipSpace()
                guard index < scalars.count, let key = string() else { return nil }
                skipSpace()
                guard index < scalars.count, scalars[index] == ":" else { return nil }
                index += 1
                guard let value = value() else { return nil }
                fields.append(JSJSON.Field(key: key, value: value))
                skipSpace()
                guard index < scalars.count else { return nil }
                if scalars[index] == "," { index += 1; continue }
                if scalars[index] == "}" { index += 1; return .fields(fields) }
                return nil
            }
        }
    }
}
