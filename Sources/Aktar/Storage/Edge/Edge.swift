import CryptoKit
import Foundation
import Security

/// Aktar Edge (docs/aktar-edge.md): an optional Cloudflare Worker in the
/// user's own account, in front of the bucket. A destination with it has an
/// `edge` object in destinations.json; its edge key is in the Keychain
/// (`EdgeKeychain`). Without it nothing here is used.
struct EdgeSettings: Codable, Hashable, Sendable {
    /// How the Worker is reached: a Workers route on the destination's own
    /// domain, or its workers.dev address.
    enum Mode: String, Codable, Sendable {
        case route
        case workersDev
    }

    /// Which events become notifications (E1). Absent means all on.
    struct Notify: Codable, Hashable, Sendable {
        var firstView = true
        var limit = true
        var comments = true

        init(firstView: Bool = true, limit: Bool = true, comments: Bool = true) {
            self.firstView = firstView
            self.limit = limit
            self.comments = comments
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            firstView = (try? container.decodeIfPresent(Bool.self, forKey: .firstView)) ?? true
            limit = (try? container.decodeIfPresent(Bool.self, forKey: .limit)) ?? true
            comments = (try? container.decodeIfPresent(Bool.self, forKey: .comments)) ?? true
        }

        /// The Worker's names for the kinds that are on (`notifyKinds`).
        var kinds: [String] {
            var kinds: [String] = []
            if firstView { kinds.append(EdgeEvent.Kind.firstView.rawValue) }
            if limit { kinds.append(EdgeEvent.Kind.limitReached.rawValue) }
            if comments { kinds.append(EdgeEvent.Kind.comment.rawValue) }
            return kinds
        }

        func allows(_ kind: EdgeEvent.Kind) -> Bool {
            switch kind {
            case .firstView: firstView
            case .limitReached: limit
            case .comment: comments
            }
        }
    }

    /// The Edge base, no trailing slash.
    var url: String
    var mode: Mode
    var accountId: String
    var worker: String
    var databaseId: String
    var zoneId: String?
    var routeId: String?
    var turnstileSiteKey: String?
    /// The version last seen from `/_aktar/v1/info`.
    var version: String?
    var notify: Notify?
    /// New share pages get comments and reactions (E4).
    var comments: Bool?
    /// E3's default for the copied link, 30 or 365.
    var linkDays: Int?
    /// Routes made by Add <old host> to Edge (N4) for another service's old
    /// host, on the same Worker; Remove Edge deletes them too.
    var hosts: [EdgeHost]?

    init(url: String, mode: Mode, accountId: String, worker: String, databaseId: String, zoneId: String? = nil, routeId: String? = nil,
         turnstileSiteKey: String? = nil, version: String? = nil, notify: Notify? = nil, comments: Bool? = nil, linkDays: Int? = nil,
         hosts: [EdgeHost]? = nil) {
        self.url = url
        self.mode = mode
        self.accountId = accountId
        self.worker = worker
        self.databaseId = databaseId
        self.zoneId = zoneId
        self.routeId = routeId
        self.turnstileSiteKey = turnstileSiteKey
        self.version = version
        self.notify = notify
        self.comments = comments
        self.linkDays = linkDays
        self.hosts = hosts
    }

    /// What Edge can't work without must be there; anything else of a
    /// type or value this version doesn't know is left unset.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let url = try container.decode(String.self, forKey: .url)
        guard EdgeSettings.isValidBase(url) else {
            throw DecodingError.dataCorruptedError(forKey: .url, in: container, debugDescription: "Not an https address")
        }
        self.url = EdgeSettings.trimmedBase(url)
        mode = try container.decode(Mode.self, forKey: .mode)
        accountId = try container.decode(String.self, forKey: .accountId)
        worker = try container.decode(String.self, forKey: .worker)
        databaseId = try container.decode(String.self, forKey: .databaseId)
        func optionalString(_ key: CodingKeys) -> String? {
            ((try? container.decodeIfPresent(String.self, forKey: key)) ?? nil).flatMap { $0.isEmpty ? nil : $0 }
        }
        zoneId = optionalString(.zoneId)
        routeId = optionalString(.routeId)
        turnstileSiteKey = optionalString(.turnstileSiteKey)
        version = optionalString(.version)
        notify = (try? container.decodeIfPresent(Notify.self, forKey: .notify)) ?? nil
        comments = (try? container.decodeIfPresent(Bool.self, forKey: .comments)) ?? nil
        linkDays = ((try? container.decodeIfPresent(Int.self, forKey: .linkDays)) ?? nil).flatMap { [30, 365].contains($0) ? $0 : nil }
        hosts = EdgeHost.usable((try? container.decodeIfPresent([EdgeHost.Loose].self, forKey: .hosts)) ?? nil)
    }

    /// `hosts` with this route added, or in place of an earlier one for the
    /// same host.
    func withHost(_ added: EdgeHost) -> [EdgeHost] {
        let host = added.host.lowercased()
        return (hosts ?? []).filter { $0.host != host } + [EdgeHost(host: host, zoneId: added.zoneId, routeId: added.routeId)]
    }

    var effectiveNotify: Notify { notify ?? Notify() }

    /// The host Edge answers on.
    var host: String { URL(string: url)?.host ?? url }

    static func isValidBase(_ url: String) -> Bool {
        guard let components = URLComponents(string: url), components.scheme == "https", let host = components.host, !host.isEmpty else { return false }
        return true
    }

    static func trimmedBase(_ url: String) -> String {
        var url = url
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }
}

/// A Workers route for another service's old host on the same Worker
/// (N4, `edge.hosts`).
struct EdgeHost: Codable, Hashable, Sendable {
    var host: String
    var zoneId: String
    var routeId: String

    /// One entry as it may come: anything missing or of another type is nil.
    struct Loose: Decodable {
        var host: String?
        var zoneId: String?
        var routeId: String?

        private enum CodingKeys: String, CodingKey {
            case host, zoneId, routeId
        }

        init(from decoder: Decoder) throws {
            let container = try? decoder.container(keyedBy: CodingKeys.self)
            host = (try? container?.decodeIfPresent(String.self, forKey: .host)) ?? nil
            zoneId = (try? container?.decodeIfPresent(String.self, forKey: .zoneId)) ?? nil
            routeId = (try? container?.decodeIfPresent(String.self, forKey: .routeId)) ?? nil
        }
    }

    /// The entries with a host, zone and route; nil when none is left.
    static func usable(_ loose: [Loose]?) -> [EdgeHost]? {
        let hosts = (loose ?? []).compactMap { entry -> EdgeHost? in
            guard let host = entry.host?.lowercased(), !host.isEmpty, let zone = entry.zoneId, !zone.isEmpty,
                  let route = entry.routeId, !route.isEmpty else { return nil }
            return EdgeHost(host: host, zoneId: zone, routeId: route)
        }
        return hosts.isEmpty ? nil : hosts
    }
}

// MARK: - Names, keys and links

enum EdgeNames {
    /// "aktar-edge-" + the bucket lowercased, every run of characters other
    /// than a-z and 0-9 one hyphen, at most 63 characters, no trailing
    /// hyphen. Both the Worker and its D1 database.
    static func worker(bucket: String) -> String {
        var slug = ""
        var lastWasHyphen = false
        for scalar in bucket.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                slug.unicodeScalars.append(scalar)
                lastWasHyphen = false
            } else if !lastWasHyphen {
                slug.append("-")
                lastWasHyphen = true
            }
        }
        while slug.hasPrefix("-") { slug.removeFirst() }
        var name = String(("aktar-edge-" + slug).prefix(63))
        while name.hasSuffix("-") { name.removeLast() }
        return name
    }
}

enum EdgeKeys {
    static let prefix = "edge_"

    /// 32 random bytes from the secure generator, base64url without
    /// padding, after `edge_`: 48 characters.
    static func generate() -> String {
        prefix + base64URL(randomBytes(32))
    }

    static func looksValid(_ key: String) -> Bool {
        key.hasPrefix(prefix) && key.count >= 20 && key.count <= 200
            && key.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }
    }

    /// `HMAC-SHA256(edgeKey, "aktar-edge-link-key-v1")`, the key long
    /// private links are signed with (E3).
    static func linkKey(edgeKey: String) -> Data {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("aktar-edge-link-key-v1".utf8), using: SymmetricKey(data: Data(edgeKey.utf8)))
        return Data(mac)
    }

    struct SignedLink: Equatable {
        let json: String
        let payload: String
        let sig: String
        var token: String { payload + "." + sig }
    }

    /// A long private link's token for `key`, valid until `expires` (Unix
    /// seconds), made on this device without a request.
    static func sign(key: String, expires: Int, edgeKey: String) -> SignedLink {
        let json = "{\"k\":\(EdgeJSON.string(key)),\"x\":\(expires)}"
        let payload = base64URL(Data(json.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data("aktar-edge-link-v1:\(payload)".utf8), using: SymmetricKey(data: linkKey(edgeKey: edgeKey)))
        return SignedLink(json: json, payload: payload, sig: base64URL(Data(mac).prefix(16)))
    }

    /// `edge.url + "/_aktar/s/" + token + "/" + the encoded file name`.
    static func longLink(base: String, key: String, expires: Int, edgeKey: String) -> String {
        let name = key.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? key
        return EdgeSettings.trimmedBase(base) + "/_aktar/s/" + sign(key: key, expires: expires, edgeKey: edgeKey).token + "/" + EdgeJSON.encodeURIComponent(name)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return Data(bytes)
    }
}

/// The few pieces of JavaScript's JSON and URL encoding the Worker and the
/// vectors use, so the bytes come out the same on every platform.
enum EdgeJSON {
    /// `JSON.stringify` of a string: quotes, backslashes and control
    /// characters escaped; `/` and non-ASCII as they are.
    static func string(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    /// `encodeURIComponent`.
    static func encodeURIComponent(_ value: String) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        allowed.insert(charactersIn: "-_.!~*'()")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - The bundled Worker

enum EdgeBundle {
    /// `worker.version` and `worker.compatibilityDate` of the bundled
    /// copy; a test checks them against docs/edge/edge-vectors.json.
    static let version = "1.0.0"
    static let compatibilityDate = "2026-12-01"
    static let moduleName = "aktar-edge.mjs"

    private final class BundleToken {}

    /// docs/edge/aktar-edge.mjs as shipped in the app, byte for byte.
    static func script() -> Data? {
        guard let url = Bundle(for: BundleToken.self).url(forResource: "aktar-edge", withExtension: "mjs") else { return nil }
        return try? Data(contentsOf: url)
    }

    /// "aktar-edge-" and 24 random hex characters.
    static func newBoundary() -> String {
        "aktar-edge-" + EdgeKeys.randomBytes(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The upload's metadata part, as `JSON.stringify` writes it: keys in
    /// this order, no spaces. Without `bucket` (O4) there's no R2 binding.
    static func metadata(databaseId: String, bucket: String?, edgeKey: String, compatibilityDate: String = compatibilityDate) -> String {
        var bindings = ["{\"type\":\"d1\",\"name\":\"DB\",\"id\":\(EdgeJSON.string(databaseId))}"]
        if let bucket {
            bindings.append("{\"type\":\"r2_bucket\",\"name\":\"BUCKET\",\"bucket_name\":\(EdgeJSON.string(bucket))}")
        }
        bindings.append("{\"type\":\"secret_text\",\"name\":\"EDGE_KEY\",\"text\":\(EdgeJSON.string(edgeKey))}")
        return "{\"main_module\":\(EdgeJSON.string(moduleName)),\"compatibility_date\":\(EdgeJSON.string(compatibilityDate)),\"bindings\":[\(bindings.joined(separator: ","))]}"
    }

    /// The multipart body of `PUT /accounts/{a}/workers/scripts/<worker>`,
    /// built by hand so it's identical on every platform.
    static func uploadBody(boundary: String, metadata: String, script: Data) -> Data {
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"metadata\"\r\n".utf8))
        body.append(Data("Content-Type: application/json\r\n\r\n".utf8))
        body.append(Data(metadata.utf8))
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(moduleName)\"; filename=\"\(moduleName)\"\r\n".utf8))
        body.append(Data("Content-Type: application/javascript+module\r\n\r\n".utf8))
        body.append(script)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }
}

/// Semantic versions as the Worker reports them ("1.0.0").
enum EdgeVersion {
    /// Negative when `a` is older than `b`, 0 when the same, positive when newer.
    static func compare(_ a: String, _ b: String) -> Int {
        let left = parts(a), right = parts(b)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    private static func parts(_ version: String) -> [Int] {
        let core = version.split(separator: "-").first.map(String.init) ?? version
        return core.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
    }

    enum State: Equatable {
        case upToDate
        /// The bundled Worker is newer: offer Update Edge.
        case updateAvailable(String)
        /// The deployed Worker is newer than this app knows.
        case newerThanApp
    }

    static func state(deployed: String, bundled: String = EdgeBundle.version) -> State {
        let order = compare(deployed, bundled)
        if order < 0 { return .updateAvailable(bundled) }
        if order > 0 { return .newerThanApp }
        return .upToDate
    }
}

// MARK: - Events (E1)

struct EdgeEvent: Equatable, Sendable {
    enum Kind: String, Sendable {
        case firstView = "first_view"
        case limitReached = "limit_reached"
        case comment
    }

    let id: Int
    /// Nil for a kind this version doesn't know.
    let kind: Kind?
    let key: String
    let at: Int
    let country: String?
    let detail: String?
}

struct EdgeStats: Equatable, Sendable {
    var views: Int
    var downloads: Int
    var bots: Int
    var firstAt: Int?
    var lastAt: Int?
}

// MARK: - The edge key's Keychain item

/// Service `com.getaktar.mac.edge`, account = the destination's UUID. The
/// key is never logged, shown or synced.
enum EdgeKeychain {
    private static let service = "com.getaktar.mac.edge"

    static func save(_ key: String, for destinationID: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: destinationID.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = Data(key.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unhandled(status) }
    }

    static func load(for destinationID: UUID) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: destinationID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        let key = String(decoding: data, as: UTF8.self)
        return key.isEmpty ? nil : key
    }

    static func delete(for destinationID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: destinationID.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
