import Foundation

/// Secrets and personal data in a text (docs/capture-editor.md, "Sensitive
/// info"): the patterns, checks and overlap rules of the shared vectors in
/// docs/sensitive-info-vectors.json, and the masking. Pure, so the vectors
/// test it; `SensitiveCheck` runs it before uploads.
enum SensitiveInfo {
    /// In the vectors' order, which is also the tie-break order.
    enum Kind: String, CaseIterable, Sendable {
        case privateKey = "private-key"
        case jwt
        case awsAccessKey = "aws-access-key"
        case githubToken = "github-token"
        case slackToken = "slack-token"
        case stripeKey = "stripe-key"
        case googleAPIKey = "google-api-key"
        case apiKey = "api-key"
        /// A value after a name like SECRET or PASSWORD and = or :
        /// (`AWS_SECRET_ACCESS_KEY=...`): only the value counts.
        case labelledSecret = "labelled-secret"
        case email
        case iban
        case card
        case phone

        /// The reference regular expression (NSRegularExpression has the
        /// lookarounds).
        var pattern: String {
            switch self {
            case .privateKey: #"-----BEGIN [A-Z ]*PRIVATE KEY-----(?:[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----|[\s\S]*$)"#
            case .jwt: #"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(?![A-Za-z0-9_-])"#
            case .awsAccessKey: #"(?<![A-Za-z0-9])(?:AKIA|ASIA)[A-Z0-9]{16}(?![A-Za-z0-9])"#
            case .githubToken: #"(?<![A-Za-z0-9_])(?:(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{22,})(?![A-Za-z0-9_])"#
            case .slackToken: #"(?<![A-Za-z0-9])xox[abprs]-[A-Za-z0-9-]{10,}(?![A-Za-z0-9-])"#
            case .stripeKey: #"(?<![A-Za-z0-9_])(?:sk|rk)_live_[A-Za-z0-9]{16,}(?![A-Za-z0-9])"#
            case .googleAPIKey: #"(?<![A-Za-z0-9_-])AIza[A-Za-z0-9_-]{35}(?![A-Za-z0-9_-])"#
            case .apiKey: #"(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}(?![A-Za-z0-9_-])"#
            case .labelledSecret: #"(?<![A-Za-z0-9_])[A-Za-z0-9_]*(?:SECRET|Secret|secret|PASSWORD|Password|password|PASSWD|passwd|TOKEN|Token|token|API_?KEY|Api_?Key|api_?key|apiKey|ACCESS_?KEY|Access_?Key|access_?key|accessKey|PRIVATE_?KEY|Private_?Key|private_?key|privateKey)[A-Za-z0-9_]*["']?[ \t]*[:=][ \t]*["']?([A-Za-z0-9/+=_.~-]{8,})(?![A-Za-z0-9/+=_.~-])"#
            case .email: #"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(?![A-Za-z0-9-])"#
            case .iban: #"(?<![A-Za-z0-9])[A-Z]{2}[0-9]{2}(?: ?[A-Z0-9]){11,30}(?![A-Za-z0-9])"#
            case .card: #"(?<![0-9+])[0-9](?:[ -]?[0-9]){12,18}(?![0-9])"#
            case .phone: #"(?<![A-Za-z0-9+])\+[0-9](?:[ ()-]{0,2}[0-9]){7,14}(?![0-9])"#
            }
        }

        /// What the sheet counts it as.
        var category: Category {
            switch self {
            case .privateKey: .privateKey
            case .jwt: .token
            case .awsAccessKey, .githubToken, .slackToken, .stripeKey, .googleAPIKey, .apiKey, .labelledSecret: .apiKey
            case .email: .email
            case .iban: .iban
            case .card: .card
            case .phone: .phone
            }
        }
    }

    /// How the sheet and the notification name what was found.
    enum Category: Int, CaseIterable, Comparable, Sendable {
        case apiKey, token, privateKey, email, card, iban, phone
        /// A PDF's Author or XMP creator (docs/checks-and-extras.md, part 1).
        case authorName

        static func < (a: Category, b: Category) -> Bool { a.rawValue < b.rawValue }

        /// "API key": a row's name in the image review.
        var title: String {
            switch self {
            case .apiKey: String(localized: "API key")
            case .token: String(localized: "Access token")
            case .privateKey: String(localized: "Private key")
            case .email: String(localized: "Email address")
            case .card: String(localized: "Card number")
            case .iban: String(localized: "IBAN")
            case .phone: String(localized: "Phone number")
            case .authorName: String(localized: "Author name")
            }
        }

        /// "2 API keys", "1 email address".
        func counted(_ count: Int) -> String {
            switch (self, count == 1) {
            case (.apiKey, true): String(localized: "1 API key")
            case (.apiKey, false): String(localized: "\(count) API keys")
            case (.token, true): String(localized: "1 access token")
            case (.token, false): String(localized: "\(count) access tokens")
            case (.privateKey, true): String(localized: "1 private key")
            case (.privateKey, false): String(localized: "\(count) private keys")
            case (.email, true): String(localized: "1 email address")
            case (.email, false): String(localized: "\(count) email addresses")
            case (.card, true): String(localized: "1 card number")
            case (.card, false): String(localized: "\(count) card numbers")
            case (.iban, true): String(localized: "1 IBAN")
            case (.iban, false): String(localized: "\(count) IBANs")
            case (.phone, true): String(localized: "1 phone number")
            case (.phone, false): String(localized: "\(count) phone numbers")
            case (.authorName, true): String(localized: "1 author name")
            case (.authorName, false): String(localized: "\(count) author names")
            }
        }
    }

    struct Match: Equatable, Sendable {
        let kind: Kind
        /// UTF-16 offsets into the text (the vectors' texts are ASCII, so
        /// they equal its character offsets).
        let range: NSRange

        var start: Int { range.location }
        var end: Int { range.location + range.length }
    }

    private static let expressions: [(Kind, NSRegularExpression)] = Kind.allCases.compactMap { kind in
        (try? NSRegularExpression(pattern: kind.pattern)).map { (kind, $0) }
    }

    // MARK: - Text read from an image

    /// A run of up to five words before `:` or `=` (group 1).
    static let labelWordsPattern = #"([A-Za-z0-9_]+(?: [A-Za-z0-9_]+){1,4})[ \t]*[:=]"#
    /// The names of a labelled secret.
    static let labelNamesPattern = #"SECRET|Secret|secret|PASSWORD|Password|password|PASSWD|passwd|TOKEN|Token|token|API_?KEY|Api_?Key|api_?key|apiKey|ACCESS_?KEY|Access_?Key|access_?key|accessKey|PRIVATE_?KEY|Private_?Key|private_?key|privateKey"#
    private static let labelWords = try! NSRegularExpression(pattern: labelWordsPattern)
    private static let labelNames = try! NSRegularExpression(pattern: labelNamesPattern)

    /// Text read from an image with the spaces of a label joined by `_`
    /// when that makes a secret's name (text recognition reads
    /// `AWS_SECRET_ACCESS_KEY` as `AWS SECRET ACCESS KEY`). Same length, so
    /// ranges in it are ranges in `text` (docs/sensitive-info-vectors.json,
    /// `recognizedText`).
    static func joiningLabelWords(_ text: String) -> String {
        let string = NSMutableString(string: text)
        for result in labelWords.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            let range = result.range(at: 1)
            let joined = string.substring(with: range).replacingOccurrences(of: " ", with: "_")
            guard labelNames.firstMatch(in: joined, range: NSRange(location: 0, length: (joined as NSString).length)) != nil else { continue }
            string.replaceCharacters(in: range, with: joined)
        }
        return string as String
    }

    // MARK: - Finding

    /// Every match, after the checks and the overlap rule.
    static func matches(in text: String) -> [Match] {
        let string = text as NSString
        let whole = NSRange(location: 0, length: string.length)
        var found: [Match] = []
        for (kind, expression) in expressions {
            for result in expression.matches(in: text, range: whole) {
                // A labelled secret is its value, the first group.
                let matched = kind == .labelledSecret ? result.range(at: 1) : result.range
                if let range = validated(kind, range: matched, in: string) {
                    found.append(Match(kind: kind, range: range))
                }
            }
        }
        let order = Dictionary(uniqueKeysWithValues: Kind.allCases.enumerated().map { ($1, $0) })
        found.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.range.length != b.range.length { return a.range.length > b.range.length }
            return order[a.kind, default: 0] < order[b.kind, default: 0]
        }
        var kept: [Match] = []
        for match in found {
            // Dropped when it starts inside one kept before it.
            if kept.contains(where: { match.start >= $0.start && match.start < $0.end }) { continue }
            kept.append(match)
        }
        return kept
    }

    /// The match as it counts (an IBAN can shrink), or nil when its check
    /// fails.
    private static func validated(_ kind: Kind, range: NSRange, in string: NSString) -> NSRange? {
        let value = string.substring(with: range)
        switch kind {
        case .card:
            let digits = value.filter(\.isASCIIDigit)
            return (13...19).contains(digits.count) && luhn(digits) ? range : nil
        case .iban:
            // The longest prefix with 15-34 characters (spaces aside) that
            // passes mod-97; a prefix ending in a space is the same as the
            // one without it.
            let characters = Array(value)
            var length = characters.count
            while length > 0 {
                let prefix = characters[0..<length]
                if prefix.last != " " {
                    let compact = String(prefix.filter { $0 != " " })
                    if (15...34).contains(compact.count), ibanValid(compact) {
                        return NSRange(location: range.location, length: (String(prefix) as NSString).length)
                    }
                }
                length -= 1
            }
            return nil
        case .jwt:
            guard let first = value.split(separator: ".").first,
                  let data = base64URLDecode(String(first)),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["alg"] != nil else { return nil }
            return range
        case .phone:
            let digits = value.filter(\.isASCIIDigit).count
            return (8...15).contains(digits) ? range : nil
        case .labelledSecret:
            return value.contains(where: \.isASCIIDigit) && value.contains(where: { $0.isASCII && $0.isLetter }) ? range : nil
        default:
            return range
        }
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (index, character) in digits.reversed().enumerated() {
            guard var digit = character.wholeNumberValue else { return false }
            if index % 2 == 1 {
                digit *= 2
                if digit > 9 { digit -= 9 }
            }
            sum += digit
        }
        return !digits.isEmpty && sum % 10 == 0
    }

    /// ISO 13616: the first four characters moved to the end, letters as
    /// 10-35, the number mod 97 is 1.
    static func ibanValid(_ iban: String) -> Bool {
        let characters = Array(iban.uppercased())
        guard characters.count >= 5 else { return false }
        var remainder = 0
        for character in characters[4...] + characters[..<4] {
            if let digit = character.wholeNumberValue, character.isASCII {
                remainder = (remainder * 10 + digit) % 97
            } else if let ascii = character.asciiValue, character.isLetter {
                let value = Int(ascii) - 55
                guard (10...35).contains(value) else { return false }
                remainder = (remainder * 100 + value) % 97
            } else {
                return false
            }
        }
        return remainder == 1
    }

    static func base64URLDecode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }

    // MARK: - Masking

    /// Each match keeps its first 4 characters; every other character
    /// (newlines included) becomes a bullet.
    static func masked(_ text: String, matches: [Match]) -> String {
        let string = text as NSString
        var result = ""
        var cursor = 0
        for match in matches.sorted(by: { $0.start < $1.start }) where match.start >= cursor {
            result += string.substring(with: NSRange(location: cursor, length: match.start - cursor))
            let value = string.substring(with: match.range)
            for (index, scalar) in value.unicodeScalars.enumerated() {
                result.unicodeScalars.append(index < 4 ? scalar : "\u{2022}")
            }
            cursor = match.end
        }
        result += string.substring(from: cursor)
        return result
    }

    // MARK: - Summary

    /// How many of each category, in the sheet's order.
    static func counts(_ kinds: [Kind]) -> [(Category, Int)] {
        var counts: [Category: Int] = [:]
        for kind in kinds { counts[kind.category, default: 0] += 1 }
        return counts.keys.sorted().map { ($0, counts[$0] ?? 0) }
    }

    /// "2 API keys and 1 email address".
    /// What a row shows of a match: its start and end, the middle left
    /// out ("sk-live-\u{2026}7f3a", "m\u{2026}@mert.dev").
    static func preview(_ value: String) -> String {
        let value = value.trimmingCharacters(in: .whitespaces)
        if let at = value.firstIndex(of: "@") {
            return String(value.prefix(1)) + "\u{2026}" + String(value[at...])
        }
        guard value.count > 12 else { return String(value.prefix(2)) + "\u{2026}" }
        return String(value.prefix(8)) + "\u{2026}" + String(value.suffix(4))
    }

    static func summary(_ kinds: [Kind]) -> String {
        let parts = counts(kinds).map { $0.0.counted($0.1) }
        return ListFormatter.localizedString(byJoining: parts)
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
