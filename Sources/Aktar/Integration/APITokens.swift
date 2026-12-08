import CryptoKit
import Foundation
import Security

/// A named token for one client of the local API (docs/api-tokens.md).
/// The Default token, the one every companion was paired with before named
/// tokens existed, is not one of these: it keeps its own Keychain item so
/// nothing that is connected today breaks.
struct APIToken: Codable, Equatable, Sendable, Identifiable {
    enum Access: String, Codable, Sendable, CaseIterable {
        case full
        case read
    }

    var id: String
    var name: String
    var token: String
    var access: Access
    var createdAt: Date
    var lastUsedAt: Date?

    /// Written with `null` for a token never used, so every client of the
    /// shared format sees the same keys.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(token, forKey: .token)
        try container.encode(access, forKey: .access)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(lastUsedAt, forKey: .lastUsedAt)
    }
}

/// Who made a request, as far as the token check could tell.
struct APITokenMatch: Equatable, Sendable {
    let id: String
    let name: String
    let access: APIToken.Access
    let isDefault: Bool
}

/// What `GET /v1/tokens` and Settings show: everything but the secret.
struct APITokenInfo: Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let access: APIToken.Access
    let createdAt: Date?
    let lastUsedAt: Date?
    let isDefault: Bool
}

enum APITokens {
    static let defaultName = "Default"
    static let maxNameLength = 60
    /// `lastUsedAt` is written at most this often per token, so a busy
    /// client doesn't turn every request into a Keychain write.
    static let lastUsedInterval: TimeInterval = 60

    /// Lowercase hex of SHA-256 over the token, first 16 characters. Shown
    /// in Settings (first 8), logged, and sent by clients as `client=` in
    /// `/v1/hello`; it can't be turned back into the token.
    static func id(for token: String) -> String {
        String(SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// `akt_` and 32 random bytes in base64url without padding (43
    /// characters), so a pasted token is easy to tell apart from the
    /// Default token's plain hex.
    static func generate() -> String {
        "akt_" + base64URL(randomBytes(32))
    }

    static func randomBytes(_ count: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            // Never fall back to the zeroed buffer; the system RNG behind
            // SystemRandomNumberGenerator is cryptographically secure too.
            var generator = SystemRandomNumberGenerator()
            bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return bytes
    }

    static func base64URL(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    enum NameProblem: Equatable {
        case empty
        case tooLong
        case taken
    }

    /// The trimmed name, or why it can't be used. Names are compared
    /// without case, so "Raycast" and "raycast" can't both exist, and none
    /// can be called Default.
    static func checkName(_ raw: String, existing: [String]) -> Result<String, NameProblemError> {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .failure(NameProblemError(problem: .empty)) }
        if name.count > maxNameLength { return .failure(NameProblemError(problem: .tooLong)) }
        let taken = ([defaultName] + existing).contains { $0.compare(name, options: .caseInsensitive) == .orderedSame }
        if taken { return .failure(NameProblemError(problem: .taken)) }
        return .success(name)
    }

    struct NameProblemError: Error, Equatable, LocalizedError {
        let problem: NameProblem

        var errorDescription: String? {
            switch problem {
            case .empty: return String(localized: "Enter a name for the token.")
            case .tooLong: return String(localized: "Use a name of at most 60 characters.")
            case .taken: return String(localized: "A token with this name already exists.")
            }
        }
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for index in a.indices {
            difference |= a[index] ^ b[index]
        }
        return difference == 0
    }
}

/// The tokens the local API accepts, shared by the server (which checks
/// requests on its own queue) and Settings (on the main actor), so a token
/// revoked in Settings is refused by the very next request without
/// restarting the server.
final class APITokenRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var defaultToken: String
    private var defaultLastUsedAt: Date?
    private var named: [APIToken]
    /// Called, off the lock, when a token's last used date moved on enough
    /// to be worth saving. Settings persists and redraws from here.
    var onUsed: (@Sendable () -> Void)?

    init(defaultToken: String, defaultLastUsedAt: Date? = nil, named: [APIToken] = []) {
        self.defaultToken = defaultToken
        self.defaultLastUsedAt = defaultLastUsedAt
        self.named = named
    }

    var defaultTokenValue: String {
        lock.withLock { defaultToken }
    }

    var defaultTokenLastUsedAt: Date? {
        lock.withLock { defaultLastUsedAt }
    }

    var namedTokens: [APIToken] {
        lock.withLock { named }
    }

    func setDefault(_ token: String) {
        lock.withLock {
            defaultToken = token
            defaultLastUsedAt = nil
        }
    }

    func restoreDefaultLastUsed(_ date: Date) {
        lock.withLock { defaultLastUsedAt = date }
    }

    func setNamed(_ tokens: [APIToken]) {
        lock.withLock { named = tokens }
    }

    /// Default first, then the named tokens in the order they were made.
    var infos: [APITokenInfo] {
        lock.withLock {
            var list: [APITokenInfo] = []
            if !defaultToken.isEmpty {
                list.append(APITokenInfo(
                    id: APITokens.id(for: defaultToken),
                    name: APITokens.defaultName,
                    access: .full,
                    createdAt: nil,
                    lastUsedAt: defaultLastUsedAt,
                    isDefault: true
                ))
            }
            list += named.map {
                APITokenInfo(id: $0.id, name: $0.name, access: $0.access, createdAt: $0.createdAt, lastUsedAt: $0.lastUsedAt, isDefault: false)
            }
            return list
        }
    }

    /// The token a bearer value matches, if any. Every token is compared
    /// in constant time, so the answer's timing doesn't hint at which one
    /// came close.
    func match(bearer: String) -> APITokenMatch? {
        lock.withLock {
            var found: APITokenMatch?
            if !defaultToken.isEmpty, APITokens.constantTimeEquals(bearer, defaultToken) {
                found = APITokenMatch(id: APITokens.id(for: defaultToken), name: APITokens.defaultName, access: .full, isDefault: true)
            }
            for token in named where APITokens.constantTimeEquals(bearer, token.token) {
                found = APITokenMatch(id: token.id, name: token.name, access: token.access, isDefault: false)
            }
            return found
        }
    }

    /// The token `/v1/hello` proves knowledge of: the one `client` names,
    /// else the Default token, which is what every client asked for before
    /// `client` existed. An unknown id isn't reported as such (the proof
    /// just won't match), so hello can't be used to test ids.
    func helloToken(client: String?) -> String {
        lock.withLock {
            if let client, !client.isEmpty {
                if let token = named.first(where: { $0.id == client }) { return token.token }
            }
            return defaultToken
        }
    }

    /// Notes that `id` was just used. Returns whether the date moved on
    /// enough to be saved (at most once a minute per token).
    @discardableResult
    func touch(id: String, now: Date = Date()) -> Bool {
        let changed: Bool = lock.withLock {
            if !defaultToken.isEmpty, APITokens.id(for: defaultToken) == id {
                guard Self.isStale(defaultLastUsedAt, now: now) else { return false }
                defaultLastUsedAt = now
                return true
            }
            guard let index = named.firstIndex(where: { $0.id == id }),
                  Self.isStale(named[index].lastUsedAt, now: now) else { return false }
            named[index].lastUsedAt = now
            return true
        }
        if changed { onUsed?() }
        return changed
    }

    private static func isStale(_ date: Date?, now: Date) -> Bool {
        guard let date else { return true }
        return now.timeIntervalSince(date) >= APITokens.lastUsedInterval
    }
}

/// The tokens are secrets like storage credentials, so they're kept in the
/// Keychain under the local API's service: the Default token in its own
/// item as before, the named ones together as one JSON array.
enum APITokenKeychain {
    private static let service = "com.getaktar.mac.local-api"
    private static let defaultAccount = "token"
    private static let namedAccount = "tokens"

    /// The Default token's format, unchanged: 32 random bytes in hex.
    static func generateDefault() -> String {
        APITokens.randomBytes(32).map { String(format: "%02x", $0) }.joined()
    }

    static func loadDefault() -> String? {
        load(account: defaultAccount).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func saveDefault(_ token: String) {
        save(Data(token.utf8), account: defaultAccount)
    }

    static func loadNamed() -> [APIToken] {
        guard let data = load(account: namedAccount) else { return [] }
        return (try? decoder.decode([APIToken].self, from: data)) ?? []
    }

    static func saveNamed(_ tokens: [APIToken]) {
        guard let data = try? encoder.encode(tokens) else { return }
        save(data, account: namedAccount)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static func load(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private static func save(_ data: Data, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attributes as CFDictionary, nil)
    }
}

/// `GET /v1/tokens` (docs/api-tokens.md, "Local API").
enum APITokenAPI {
    /// The tokens without their secrets, so a client can tell which one it
    /// uses. Only for full access: a read-only token for a viewer shouldn't
    /// learn what else is connected. Tokens can't be made or revoked here.
    static func list(_ tokens: APITokenRegistry?, request: HTTPRequest) -> HTTPResponse {
        guard request.token?.access == .full else {
            return .error(403, "Only a token with full access can list tokens.")
        }
        let list = (tokens?.infos ?? []).map(TokenDTO.init)
        return .json(200, list)
    }
}

struct TokenDTO: Encodable, Equatable {
    let id: String
    let name: String
    let access: String
    let createdAt: Date?
    let lastUsedAt: Date?
    let isDefault: Bool

    init(_ info: APITokenInfo) {
        id = info.id
        name = info.name
        access = info.access.rawValue
        createdAt = info.createdAt
        lastUsedAt = info.lastUsedAt
        isDefault = info.isDefault
    }

    /// `null` for dates that aren't known, so the shape stays fixed.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(access, forKey: .access)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(lastUsedAt, forKey: .lastUsedAt)
        try container.encode(isDefault, forKey: .isDefault)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, access, createdAt, lastUsedAt, isDefault
    }
}
