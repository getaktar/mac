import Foundation

/// The templates a custom uploader reads its answer with
/// (docs/custom-uploaders.md, "The answer"): ShareX's syntax, `{name}` or
/// `{name:arg1|arg2}`, calls nested inside arguments, `\` escaping the next
/// character. Parsed when the uploader is saved or imported, so a template
/// Aktar can't evaluate is refused then, never at upload time.
enum UploaderTemplate {
    indirect enum Node: Equatable {
        case text(String)
        case call(name: String, args: [[Node]])
    }

    /// The functions that read the server's answer.
    static let answerFunctions: Set<String> = ["response", "json", "xml", "regex", "header", "responseurl", "filename"]

    enum ParseError: LocalizedError, Equatable {
        case unclosed
        case emptyName
        case unknownFunction(String)
        case arguments(String)

        var errorDescription: String? {
            switch self {
            case .unclosed:
                return String(localized: "A { in the template isn't closed. Write \\{ for a brace that's text.")
            case .emptyName:
                return String(localized: "The template has {} without a function name.")
            case .unknownFunction(let name):
                return String(localized: "The template uses {\(name)}, which Aktar can't evaluate.")
            case .arguments(let name):
                return String(localized: "{\(name)} has the wrong number of arguments.")
            }
        }
    }

    /// The template as nodes. `allowed` is the set of function names that
    /// may appear (lowercased).
    static func parse(_ source: String, allowed: Set<String> = answerFunctions) throws -> [Node] {
        var parser = Parser(scalars: Array(source), allowed: allowed)
        let nodes = try parser.sequence(inCall: false)
        return nodes
    }

    /// Whether `source` parses with `allowed`.
    static func validate(_ source: String, allowed: Set<String> = answerFunctions) throws {
        _ = try parse(source, allowed: allowed)
    }

    /// Writes `text` so that it parses back as that text.
    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            if "{}|\\".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }

    private struct Parser {
        let scalars: [Character]
        let allowed: Set<String>
        var index = 0

        init(scalars: [Character], allowed: Set<String>) {
            self.scalars = scalars
            self.allowed = allowed
        }

        /// Text and calls up to the end, or (inside a call) up to the `|`
        /// or `}` that ends the argument, which is left for the caller.
        mutating func sequence(inCall: Bool) throws -> [Node] {
            var nodes: [Node] = []
            var text = ""
            func flush() {
                if !text.isEmpty { nodes.append(.text(text)); text = "" }
            }
            while index < scalars.count {
                let character = scalars[index]
                switch character {
                case "\\":
                    index += 1
                    if index < scalars.count { text.append(scalars[index]); index += 1 }
                case "{":
                    flush()
                    index += 1
                    nodes.append(try call())
                case "|" where inCall, "}" where inCall:
                    flush()
                    return nodes
                default:
                    // Outside a call a stray | or } is text.
                    text.append(character)
                    index += 1
                }
            }
            if inCall { throw ParseError.unclosed }
            flush()
            return nodes
        }

        /// After a `{`: the name, then arguments after the first `:`.
        mutating func call() throws -> Node {
            var name = ""
            while index < scalars.count, scalars[index] != ":", scalars[index] != "}" {
                name.append(scalars[index])
                index += 1
            }
            guard index < scalars.count else { throw ParseError.unclosed }
            name = name.trimmingCharacters(in: .whitespaces).lowercased()
            guard !name.isEmpty else { throw ParseError.emptyName }
            guard allowed.contains(name) else { throw ParseError.unknownFunction(name) }
            var args: [[Node]] = []
            if scalars[index] == ":" {
                index += 1
                while true {
                    args.append(try sequence(inCall: true))
                    let end = scalars[index]
                    index += 1
                    if end == "}" { break }
                }
            } else {
                index += 1
            }
            try UploaderTemplate.checkArity(name, args.count)
            return .call(name: name, args: args)
        }
    }

    static func checkArity(_ name: String, _ count: Int) throws {
        let ok: Bool
        switch name {
        case "response", "responseurl", "filename": ok = count == 0
        case "json", "xml": ok = count == 1 || count == 2
        case "regex": ok = (1...3).contains(count)
        case "header": ok = count == 1
        case "token", "basename", "ext", "mime", "basic": ok = count == 0
        default: ok = true
        }
        if !ok { throw ParseError.arguments(name) }
    }

    // MARK: - Evaluating

    /// What a template is evaluated against.
    struct Answer {
        var body: Data
        var headers: [String: String]
        var url: URL?
        var filename: String

        var text: String { String(decoding: body, as: UTF8.self) }

        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    enum EvalError: LocalizedError, Equatable {
        case notJSON
        case notXML
        case badRegex(String)

        var errorDescription: String? {
            switch self {
            case .notJSON: return String(localized: "The server's answer isn't JSON.")
            case .notXML: return String(localized: "The server's answer isn't XML.")
            case .badRegex(let pattern): return String(localized: "The pattern \(pattern) isn't a valid regular expression.")
            }
        }
    }

    static func evaluate(_ source: String, answer: Answer) throws -> String {
        try evaluate(parse(source), answer: answer)
    }

    static func evaluate(_ nodes: [Node], answer: Answer) throws -> String {
        var out = ""
        for node in nodes {
            switch node {
            case .text(let text): out += text
            case .call(let name, let args):
                let values = try args.map { try evaluate($0, answer: answer) }
                out += try call(name, values, answer: answer)
            }
        }
        return out
    }

    private static func call(_ name: String, _ args: [String], answer: Answer) throws -> String {
        switch name {
        case "response":
            return answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "responseurl":
            return answer.url?.absoluteString ?? ""
        case "filename":
            return answer.filename
        case "header":
            return answer.header(args[0]) ?? ""
        case "json":
            let (input, path) = args.count == 2 ? (Data(args[0].utf8), args[1]) : (answer.body, args[0])
            guard let object = try? JSONSerialization.jsonObject(with: input, options: [.fragmentsAllowed]) else { throw EvalError.notJSON }
            return JSONPath.string(JSONPath.select(path, in: object))
        case "xml":
            let (input, path) = args.count == 2 ? (Data(args[0].utf8), args[1]) : (answer.body, args[0])
            guard let document = try? XMLDocument(data: input) else { throw EvalError.notXML }
            guard let node = try? document.nodes(forXPath: path).first else { return "" }
            return node.stringValue ?? ""
        case "regex":
            let input: String, pattern: String, group: String?
            switch args.count {
            case 1: (input, pattern, group) = (answer.text, args[0], nil)
            case 2: (input, pattern, group) = (answer.text, args[0], args[1])
            default: (input, pattern, group) = (args[0], args[1], args[2])
            }
            guard let regex = try? NSRegularExpression(pattern: pattern) else { throw EvalError.badRegex(pattern) }
            let range = NSRange(input.startIndex..., in: input)
            guard let match = regex.firstMatch(in: input, range: range) else { return "" }
            var matchRange = match.range
            if let group, !group.isEmpty {
                if let number = Int(group) {
                    guard number <= match.numberOfRanges - 1 else { return "" }
                    matchRange = match.range(at: number)
                } else {
                    matchRange = match.range(withName: group)
                }
            }
            guard let swiftRange = Range(matchRange, in: input) else { return "" }
            return String(input[swiftRange])
        default:
            return ""
        }
    }
}

/// The JSONPath that ShareX reads with Newtonsoft's `SelectToken`, for the
/// paths uploaders use: `$.a.b`, `a[0].b`, `['a b']`, `$[0]`.
enum JSONPath {
    enum Step: Equatable {
        case key(String)
        case index(Int)
    }

    static func steps(_ path: String) -> [Step]? {
        var chars = Array(path.trimmingCharacters(in: .whitespaces))
        if chars.first == "$" { chars.removeFirst() }
        var steps: [Step] = []
        var index = 0
        var key = ""
        func flush() {
            if !key.isEmpty { steps.append(.key(key)); key = "" }
        }
        while index < chars.count {
            let c = chars[index]
            if c == "." {
                flush()
                index += 1
            } else if c == "[" {
                flush()
                guard let close = chars[index...].firstIndex(of: "]") else { return nil }
                var inner = String(chars[(index + 1)..<close]).trimmingCharacters(in: .whitespaces)
                if let number = Int(inner) {
                    steps.append(.index(number))
                } else {
                    if (inner.hasPrefix("'") && inner.hasSuffix("'")) || (inner.hasPrefix("\"") && inner.hasSuffix("\"")), inner.count >= 2 {
                        inner = String(inner.dropFirst().dropLast())
                    }
                    guard !inner.isEmpty else { return nil }
                    steps.append(.key(inner))
                }
                index = close + 1
            } else {
                key.append(c)
                index += 1
            }
        }
        flush()
        return steps
    }

    static func select(_ path: String, in object: Any) -> Any? {
        guard let steps = steps(path) else { return nil }
        var current: Any? = object
        for step in steps {
            switch step {
            case .key(let key):
                current = (current as? [String: Any])?[key]
            case .index(let index):
                guard let array = current as? [Any], index >= 0, index < array.count else { return nil }
                current = array[index]
            }
        }
        return current
    }

    /// Strings as they are, numbers and booleans written out, objects and
    /// arrays as JSON, null and missing as "".
    static func string(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return ""
        case let string as String: return string
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
            return number.stringValue
        case let other?:
            guard JSONSerialization.isValidJSONObject(other),
                  let data = try? JSONSerialization.data(withJSONObject: other, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
