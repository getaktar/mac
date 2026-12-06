import Foundation

/// A JSON value as sync files carry it (docs/history-sync.md, "Lenient
/// decoding"): anything a newer app wrote is kept as it is and written back,
/// so it needs a type that holds every JSON value, not a Codable struct.
/// Integers stay integers (stamps and dates are Unix milliseconds).
enum SyncJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([SyncJSON])
    case object([String: SyncJSON])

    // MARK: - Reading

    /// Parses UTF-8 JSON; nil for anything that isn't.
    static func parse(_ data: Data) -> SyncJSON? {
        guard let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return SyncJSON(any: any)
    }

    init?(any: Any) {
        switch any {
        case is NSNull:
            self = .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                let double = number.doubleValue
                if double.rounded() == double, abs(double) < 9.007_199_254_740_992e15 {
                    self = .int(Int64(double))
                } else {
                    self = .double(double)
                }
            } else {
                self = .int(number.int64Value)
            }
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            var items: [SyncJSON] = []
            items.reserveCapacity(array.count)
            for item in array {
                guard let value = SyncJSON(any: item) else { return nil }
                items.append(value)
            }
            self = .array(items)
        case let dictionary as [String: Any]:
            var object: [String: SyncJSON] = [:]
            object.reserveCapacity(dictionary.count)
            for (key, item) in dictionary {
                guard let value = SyncJSON(any: item) else { return nil }
                object[key] = value
            }
            self = .object(object)
        default:
            return nil
        }
    }

    subscript(key: String) -> SyncJSON? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    var objectValue: [String: SyncJSON]? {
        if case .object(let object) = self { return object }
        return nil
    }

    var arrayValue: [SyncJSON]? {
        if case .array(let array) = self { return array }
        return nil
    }

    var stringValue: String? {
        if case .string(let string) = self { return string }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let bool) = self { return bool }
        return nil
    }

    /// A whole number (also one written as 5.0).
    var intValue: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value) where value.rounded() == value && abs(value) < 9.2e18: return Int64(value)
        default: return nil
        }
    }

    /// Any number.
    var numberValue: Double? {
        switch self {
        case .int(let value): return Double(value)
        case .double(let value): return value
        default: return nil
        }
    }

    // MARK: - Writing

    /// Compact JSON with object keys sorted, so the same value always gives
    /// the same bytes (what local change detection compares).
    var canonicalData: Data {
        var out = ""
        write(to: &out)
        return Data(out.utf8)
    }

    var canonicalString: String {
        var out = ""
        write(to: &out)
        return out
    }

    private func write(to out: inout String) {
        switch self {
        case .null:
            out += "null"
        case .bool(let value):
            out += value ? "true" : "false"
        case .int(let value):
            out += String(value)
        case .double(let value):
            if value.isFinite {
                if value.rounded() == value, abs(value) < 1e15 {
                    out += String(Int64(value))
                } else {
                    out += "\(value)"
                }
            } else {
                out += "null"
            }
        case .string(let value):
            Self.writeString(value, to: &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(to: &out)
            }
            out += "]"
        case .object(let object):
            out += "{"
            for (index, key) in object.keys.sorted().enumerated() {
                if index > 0 { out += "," }
                Self.writeString(key, to: &out)
                out += ":"
                object[key]!.write(to: &out)
            }
            out += "}"
        }
    }

    private static func writeString(_ value: String, to out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}

extension SyncJSON: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int64) { self = .int(value) }
    init(dictionaryLiteral elements: (String, SyncJSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
    init(arrayLiteral elements: SyncJSON...) { self = .array(elements) }
}

extension SyncJSON {
    /// Two values that mean the same JSON: 5 and 5.0 are equal.
    func sameValue(as other: SyncJSON) -> Bool {
        canonicalString == other.canonicalString
    }
}
