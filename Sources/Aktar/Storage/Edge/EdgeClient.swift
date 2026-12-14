import Foundation

/// Why something Edge does didn't work, in the words the apps share
/// (docs/aktar-edge.md, "Worker API").
enum EdgeError: LocalizedError, Equatable {
    /// The Worker said 401: the key it has isn't this one.
    case refusedKey
    /// The Worker answered with an error of its own.
    case answered(String)
    /// No answer, or not one from Aktar Edge.
    case unreachable(String)
    /// The Worker answered 5xx with an error of its own (a new D1 database
    /// still reaching every location, say).
    case failed(status: Int, message: String)

    var errorDescription: String? {
        switch self {
        case .refusedKey: return String(localized: "The edge key was refused. Set up Edge again to make a new one.")
        case .answered(let message), .failed(_, let message): return String(localized: "Aktar Edge answered: \(message)")
        case .unreachable: return String(localized: "Aktar Edge can\u{2019}t be reached right now.")
        }
    }

    /// The underlying error, for the Edge section's red line.
    var detail: String? {
        switch self {
        case .unreachable(let message) where !message.isEmpty: return message
        case .failed(let status, _): return "HTTP \(status)"
        default: return nil
        }
    }

    /// The message with its detail in brackets, for the setup's result
    /// page: "Aktar Edge can't be reached right now. (HTTP 503)".
    var messageWithDetail: String {
        let message = errorDescription ?? ""
        guard let detail else { return message }
        return "\(message) (\(detail))"
    }

    /// The message for any error, with an Edge error's detail.
    static func message(for error: Error) -> String {
        if let edge = error as? EdgeError { return edge.messageWithDetail }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// What a new Worker can answer for a few seconds after the upload
    /// (401, 5xx or nothing), so the setup's check tries again.
    var isTransient: Bool {
        switch self {
        case .refusedKey, .failed: return true
        case .unreachable(let message): return !message.hasPrefix("HTTP 4")
        case .answered: return false
        }
    }
}

/// `GET /_aktar/v1/info`.
struct EdgeInfo: Equatable, Sendable {
    let app: String
    let version: String
    let schema: Int
    let features: [String]
}

/// The Worker's settings from `PUT config` / `GET status`.
struct EdgeRemoteConfig: Equatable, Sendable {
    enum Format: String, Sendable, CaseIterable {
        case ntfy
        case json

        /// The address field's example for this format.
        var placeholder: String {
            switch self {
            case .ntfy: "https://ntfy.sh/your-topic"
            case .json: "https://example.com/webhook"
            }
        }
    }

    /// A new Worker's format (`notify_format` unset: edge src/config.ts).
    static let defaultFormat: Format = .json

    var notifyUrl: String?
    var notifyFormat: Format
    var notifyKinds: [String]
    var turnstileSiteKey: String?
    var hasTurnstileSecret: Bool

    init(notifyUrl: String? = nil, notifyFormat: Format = .json, notifyKinds: [String] = [], turnstileSiteKey: String? = nil, hasTurnstileSecret: Bool = false) {
        self.notifyUrl = notifyUrl
        self.notifyFormat = notifyFormat
        self.notifyKinds = notifyKinds
        self.turnstileSiteKey = turnstileSiteKey
        self.hasTurnstileSecret = hasTurnstileSecret
    }

    init(_ object: [String: Any]) {
        notifyUrl = (object["notifyUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        notifyFormat = (object["notifyFormat"] as? String).flatMap(Format.init(rawValue:)) ?? Self.defaultFormat
        notifyKinds = (object["notifyKinds"] as? [Any] ?? []).compactMap { $0 as? String }
        turnstileSiteKey = (object["turnstileSiteKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        hasTurnstileSecret = object["hasTurnstileSecret"] as? Bool ?? false
    }
}

/// The Worker's public `info` and its admin API, with the edge key as the
/// bearer token. Nothing here is cached; callers keep what they need.
struct EdgeClient: Sendable {
    let base: String
    let edgeKey: String?
    var session: URLSession = EdgeClient.defaultSession

    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    func info() async throws -> EdgeInfo {
        let object = try await request("GET", "_aktar/v1/info", admin: false)
        guard object["app"] as? String == "aktar-edge", let version = object["version"] as? String else {
            throw EdgeError.unreachable(String(localized: "This address doesn\u{2019}t answer as Aktar Edge."))
        }
        return EdgeInfo(
            app: "aktar-edge",
            version: version,
            schema: (object["schema"] as? NSNumber)?.intValue ?? 0,
            features: (object["features"] as? [Any] ?? []).compactMap { $0 as? String }
        )
    }

    /// `GET admin/status`: the version, the config and the newest event id.
    func status() async throws -> (version: String, config: EdgeRemoteConfig, lastEvent: Int) {
        let object = try await request("GET", "_aktar/v1/admin/status")
        let counts = object["counts"] as? [String: Any] ?? [:]
        return (object["version"] as? String ?? "", EdgeRemoteConfig(object["config"] as? [String: Any] ?? [:]), (counts["lastEvent"] as? NSNumber)?.intValue ?? 0)
    }

    /// A partial update: keys left out stay, `NSNull` clears.
    @discardableResult
    func putConfig(_ values: [String: Any]) async throws -> EdgeRemoteConfig {
        EdgeRemoteConfig(try await request("PUT", "_aktar/v1/admin/config", body: values))
    }

    /// Counts for up to 500 keys; keys without any are left out.
    func stats(keys: [String]) async throws -> [String: EdgeStats] {
        var result: [String: EdgeStats] = [:]
        var start = 0
        var seen = Set<String>()
        let unique = keys.filter { seen.insert($0).inserted }
        while start < unique.count {
            let chunk = Array(unique[start..<min(start + 500, unique.count)])
            start += 500
            let object = try await request("POST", "_aktar/v1/admin/stats", body: ["keys": chunk])
            for (key, value) in object["stats"] as? [String: Any] ?? [:] {
                guard let entry = value as? [String: Any] else { continue }
                result[key] = EdgeStats(
                    views: (entry["views"] as? NSNumber)?.intValue ?? 0,
                    downloads: (entry["downloads"] as? NSNumber)?.intValue ?? 0,
                    bots: (entry["bots"] as? NSNumber)?.intValue ?? 0,
                    firstAt: (entry["firstAt"] as? NSNumber)?.intValue,
                    lastAt: (entry["lastAt"] as? NSNumber)?.intValue
                )
            }
        }
        return result
    }

    /// Events after `since`, oldest first, and the last id.
    func events(since: Int, limit: Int = 500) async throws -> (events: [EdgeEvent], last: Int) {
        let object = try await request("GET", "_aktar/v1/admin/events?since=\(max(0, since))&limit=\(min(500, max(1, limit)))")
        let events = (object["events"] as? [Any] ?? []).compactMap { item -> EdgeEvent? in
            guard let entry = item as? [String: Any], let id = (entry["id"] as? NSNumber)?.intValue,
                  let key = entry["key"] as? String else { return nil }
            return EdgeEvent(
                id: id,
                kind: (entry["kind"] as? String).flatMap(EdgeEvent.Kind.init(rawValue:)),
                key: key,
                at: (entry["at"] as? NSNumber)?.intValue ?? 0,
                country: entry["country"] as? String,
                detail: entry["detail"] as? String
            )
        }
        let last = (object["last"] as? NSNumber)?.intValue ?? events.last?.id ?? since
        return (events, max(last, events.map(\.id).max() ?? 0))
    }

    // MARK: - Requests

    private func request(_ method: String, _ path: String, admin: Bool = true, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let object = try await send(method, path, admin: admin, body: body) else {
            throw EdgeError.unreachable(String(localized: "This address doesn\u{2019}t answer as Aktar Edge."))
        }
        return object
    }

    /// One request. With `notFoundIsNil`, a 404 is nil rather than an error
    /// (`GET limits` for a key without one).
    func send(_ method: String, _ path: String, admin: Bool = true, body: [String: Any]? = nil, notFoundIsNil: Bool = false) async throws -> [String: Any]? {
        guard let url = URL(string: EdgeSettings.trimmedBase(base) + "/" + path) else {
            throw EdgeError.unreachable("")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if admin, let edgeKey {
            request.setValue("Bearer \(edgeKey)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw EdgeError.unreachable(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if status == 401 { throw EdgeError.refusedKey }
        if status == 404, notFoundIsNil { return nil }
        guard (200..<300).contains(status) else {
            if let message = object?["error"] as? String, !message.isEmpty {
                throw status >= 500 ? EdgeError.failed(status: status, message: message) : EdgeError.answered(message)
            }
            throw EdgeError.unreachable("HTTP \(status)")
        }
        guard let object else { throw EdgeError.unreachable(String(localized: "This address doesn\u{2019}t answer as Aktar Edge.")) }
        return object
    }
}

// MARK: - Cloudflare's API

/// `https://api.cloudflare.com/client/v4/` with a pasted API token, for
/// setting up, updating and removing Edge. The token is used for one run
/// and forgotten.
struct CloudflareAPI: Sendable {
    let token: String
    var session: URLSession = EdgeClient.defaultSession
    var base = URL(string: "https://api.cloudflare.com/client/v4/")!

    struct Failure: LocalizedError, Equatable {
        let status: Int
        let message: String
        var errorDescription: String? { message }
    }

    /// `result` of a JSON answer.
    @discardableResult
    func call(_ method: String, _ path: String, json: [String: Any]? = nil) async throws -> Any? {
        var body: Data?
        if let json { body = try JSONSerialization.data(withJSONObject: json, options: [.withoutEscapingSlashes]) }
        return try await call(method, path, body: body, contentType: json == nil ? nil : "application/json")
    }

    @discardableResult
    func call(_ method: String, _ path: String, body: Data?, contentType: String?) async throws -> Any? {
        guard let url = URL(string: path, relativeTo: base) else { throw Failure(status: 0, message: String(localized: "Cloudflare refused the request.")) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        // A Worker upload is about 75 KB; give it time on a slow line.
        request.timeoutInterval = body.map { $0.count > 10_000 ? 60 : 20 } ?? 20
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CloudflareSetup.SetupError.noResponse(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard object?["success"] as? Bool == true else {
            let errors = object?["errors"] as? [[String: Any]] ?? []
            let message = errors.compactMap { $0["message"] as? String }.joined(separator: " ")
            throw Failure(status: status, message: message.isEmpty ? String(localized: "Cloudflare refused the request.") : message)
        }
        return object?["result"]
    }

    /// Nil when Cloudflare says 404 (already gone).
    func delete(_ path: String) async throws {
        do {
            try await call("DELETE", path)
        } catch let failure as Failure where failure.status == 404 {
            return
        }
    }
}

// MARK: - Setting up, updating, removing

/// Steps 1 to 6 of docs/aktar-edge.md ("E0"); saving (step 7) is the
/// caller's, with the result.
struct EdgeInstaller: Sendable {
    let api: CloudflareAPI
    /// For the Worker's own address (`info`, `admin/...`).
    var session: URLSession = EdgeClient.defaultSession
    var pollTimeout: Duration = .seconds(20)
    var pollInterval: Duration = .seconds(2)
    /// How long step 6's admin requests are tried again (every
    /// `pollInterval`) on 401, 5xx or no answer.
    var checkTimeout: Duration = .seconds(30)

    enum Stage: CaseIterable, Sendable {
        case database, worker, reach, turnstile, check
    }

    enum InstallError: LocalizedError, Equatable {
        case routeTaken(String)
        case noWorkersDev
        case noAnswer(String)
        case noScript
        case newerDeployed

        var errorDescription: String? {
            switch self {
            case .routeTaken(let host): return String(localized: "Another Worker already answers on \(host).")
            case .noWorkersDev: return String(localized: "Turn on workers.dev in your Cloudflare dashboard first (Workers & Pages), then try again.")
            case .noAnswer(let url): return String(localized: "Aktar Edge didn\u{2019}t answer at \(url) yet. Try again in a minute: the setup picks up where it stopped.")
            case .noScript: return String(localized: "This copy of Aktar is missing its Aktar Edge Worker. Reinstall Aktar.")
            case .newerDeployed: return String(localized: "Edge is newer than this app. Update Aktar to manage it.")
            }
        }
    }

    static let workersDashboard = URL(string: "https://dash.cloudflare.com/?to=/:account/workers-and-pages")!

    /// How Edge will be reached, and why (Options).
    struct Plan: Equatable, Sendable {
        var mode: EdgeSettings.Mode
        /// Route mode: the public host and its zone.
        var host: String?
        var zone: CloudflareSetup.Zone?
    }

    struct Result: Equatable, Sendable {
        var edge: EdgeSettings
        var edgeKey: String
        /// The Turnstile widget couldn't be made (comments are rate limited only).
        var turnstileSkipped: Bool
    }

    /// The token template: Workers Scripts, Workers Routes, D1, R2 (edit),
    /// Zone (read) and Turnstile (edit). A superset of the R2 setup's.
    static var tokenURL: URL {
        let permissions = #"[{"key":"workers_scripts","type":"edit"},{"key":"workers_routes","type":"edit"},{"key":"d1","type":"edit"},{"key":"workers_r2","type":"edit"},{"key":"zone","type":"read"},{"key":"turnstile","type":"edit"}]"#
        var components = URLComponents(string: "https://dash.cloudflare.com/profile/api-tokens")!
        components.queryItems = [
            URLQueryItem(name: "permissionGroupKeys", value: permissions),
            URLQueryItem(name: "accountId", value: "*"),
            URLQueryItem(name: "zoneId", value: "all"),
            URLQueryItem(name: "name", value: "Aktar Edge"),
        ]
        return components.url!
    }

    /// `GET /user/tokens/verify` must say active.
    func verifyToken() async throws {
        let result = try await api.call("GET", "user/tokens/verify")
        let status = (result as? [String: Any])?["status"] as? String ?? "active"
        guard status == "active" else { throw CloudflareSetup.SetupError.inactiveToken }
    }

    func accounts() async throws -> [CloudflareSetup.Account] {
        let result = try await api.call("GET", "accounts?per_page=50")
        return (result as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            return CloudflareSetup.Account(id: id, name: item["name"] as? String ?? id)
        }
    }

    /// The host links use, when route mode can work for it: an https base
    /// URL without a path.
    static func routableHost(publicBaseURL: String) -> String? {
        guard let components = URLComponents(string: publicBaseURL.trimmingCharacters(in: .whitespaces)),
              components.scheme == "https", let host = components.host?.lowercased(), !host.isEmpty,
              components.path.isEmpty || components.path == "/", components.port == nil else { return nil }
        if host.hasSuffix(".r2.dev") || host.hasSuffix(".workers.dev") || host.hasSuffix(".r2.cloudflarestorage.com") { return nil }
        return host
    }

    /// Route mode when the public host is (under) an active zone of the
    /// account, else workers.dev.
    func plan(publicBaseURL: String, account: String) async throws -> Plan {
        guard let host = Self.routableHost(publicBaseURL: publicBaseURL) else { return Plan(mode: .workersDev) }
        let result = try await api.call("GET", "zones?account.id=\(account)&status=active&per_page=50")
        let zones = (result as? [[String: Any]] ?? []).compactMap { item -> CloudflareSetup.Zone? in
            guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
            return CloudflareSetup.Zone(id: id, name: name.lowercased())
        }
        // The longest match, for a zone inside another.
        let zone = zones.filter { host == $0.name || host.hasSuffix("." + $0.name) }.max { $0.name.count < $1.name.count }
        guard let zone else { return Plan(mode: .workersDev) }
        return Plan(mode: .route, host: host, zone: zone)
    }

    /// Steps 1 to 6. `existingKey` is kept (a reinstall keeps links signed
    /// with it valid); `existing` is a previous Edge of this destination.
    /// `origins` (O4, a non-R2 destination: itself with its keys) is sent
    /// with `PUT origins` after the check.
    func install(
        account: String,
        bucket: String,
        r2: Bool,
        plan: Plan,
        existingKey: String?,
        existing: EdgeSettings?,
        script: Data,
        origins: [EdgeOrigin]? = nil,
        progress: @MainActor @Sendable (Stage) -> Void = { _ in },
        keyMade: @MainActor @Sendable (String) -> Void = { _ in }
    ) async throws -> Result {
        let worker = EdgeNames.worker(bucket: bucket)

        // 1. Database: reuse one of the same name, so counts survive.
        await progress(.database)
        let databaseId = try await database(named: worker, account: account)

        // 2. The key.
        let edgeKey = existingKey.flatMap { EdgeKeys.looksValid($0) ? $0 : nil } ?? EdgeKeys.generate()
        // Saved before the upload, so a run after a failed one uses the
        // key of the Worker already deployed.
        await keyMade(edgeKey)

        // 3. The Worker.
        await progress(.worker)
        try await upload(worker: worker, account: account, databaseId: databaseId, bucket: r2 ? bucket : nil, edgeKey: edgeKey, script: script)

        // 4. Reach it.
        await progress(.reach)
        var edge: EdgeSettings
        if plan.mode == .route, let host = plan.host, let zone = plan.zone {
            let routeId = try await route(host: host, zone: zone, worker: worker)
            edge = EdgeSettings(url: "https://\(host)", mode: .route, accountId: account, worker: worker, databaseId: databaseId, zoneId: zone.id, routeId: routeId)
        } else {
            let url = try await workersDev(worker: worker, account: account)
            edge = EdgeSettings(url: url, mode: .workersDev, accountId: account, worker: worker, databaseId: databaseId)
        }
        edge.notify = existing?.notify
        edge.comments = existing?.comments
        edge.linkDays = existing?.linkDays
        // Routes for old hosts (N4) point at the same Worker name.
        edge.hosts = existing?.worker == worker ? existing?.hosts : nil

        // 5. Turnstile, unless there's one; any failure only skips it.
        await progress(.turnstile)
        var turnstile: (siteKey: String, secret: String)?
        var turnstileSkipped = false
        if let siteKey = existing?.turnstileSiteKey {
            edge.turnstileSiteKey = siteKey
        } else if let made = try? await turnstileWidget(bucket: bucket, host: edge.host, account: account) {
            turnstile = made
            edge.turnstileSiteKey = made.siteKey
        } else {
            turnstileSkipped = true
        }

        // 6. Check.
        await progress(.check)
        let client = EdgeClient(base: edge.url, edgeKey: edgeKey, session: session)
        let info = try await waitForInfo(client) { _ in true }
        edge.version = info.version
        // A new Worker and database can answer 401 or 5xx for a few seconds.
        if let turnstile {
            try await retryingCheck { try await client.putConfig(["turnstileSiteKey": turnstile.siteKey, "turnstileSecret": turnstile.secret]) }
        }
        if let origins, !origins.isEmpty {
            try await retryingCheck { try await client.putOrigins(origins) }
        }
        _ = try await retryingCheck { try await client.status() }
        return Result(edge: edge, edgeKey: edgeKey, turnstileSkipped: turnstileSkipped)
    }

    /// Update: the same bindings, key and database; then the check.
    /// Returns the version now answering.
    func update(edge: EdgeSettings, bucket: String, r2: Bool, edgeKey: String, script: Data, bundledVersion: String = EdgeBundle.version) async throws -> String {
        let client = EdgeClient(base: edge.url, edgeKey: edgeKey, session: session)
        // Never replace a newer Worker with an older one.
        if let deployed = try? await client.info(), EdgeVersion.compare(deployed.version, bundledVersion) > 0 {
            throw InstallError.newerDeployed
        }
        try await upload(worker: edge.worker, account: edge.accountId, databaseId: edge.databaseId, bucket: r2 ? bucket : nil, edgeKey: edgeKey, script: script)
        let info = try await waitForInfo(client, acceptLast: true) { $0.version == bundledVersion }
        _ = try await client.status()
        return info.version
    }

    /// Route or workers.dev off, the Worker, the Turnstile widget, and the
    /// database if asked. 404s count as done.
    func remove(edge: EdgeSettings, deleteData: Bool) async throws {
        let account = edge.accountId
        if edge.mode == .route, let zone = edge.zoneId, let route = edge.routeId {
            try await api.delete("zones/\(zone)/workers/routes/\(route)")
        } else if edge.mode == .workersDev {
            do {
                try await api.call("POST", "accounts/\(account)/workers/scripts/\(edge.worker)/subdomain", json: ["enabled": false, "previews_enabled": false])
            } catch let failure as Failure where failure.status == 404 {}
        }
        // Routes made by Add <old host> to Edge (N4) go with the Worker's own.
        for extra in edge.hosts ?? [] {
            try await api.delete("zones/\(extra.zoneId)/workers/routes/\(extra.routeId)")
        }
        try await api.delete("accounts/\(account)/workers/scripts/\(edge.worker)")
        if let siteKey = edge.turnstileSiteKey {
            try await api.delete("accounts/\(account)/challenges/widgets/\(siteKey)")
        }
        if deleteData {
            try await api.delete("accounts/\(account)/d1/database/\(edge.databaseId)")
        }
    }

    private typealias Failure = CloudflareAPI.Failure

    // MARK: - Steps

    func database(named name: String, account: String) async throws -> String {
        let found = try await api.call("GET", "accounts/\(account)/d1/database?name=\(name)")
        if let match = (found as? [[String: Any]] ?? []).first(where: { $0["name"] as? String == name }),
           let id = match["uuid"] as? String {
            return id
        }
        let made = try await api.call("POST", "accounts/\(account)/d1/database", json: ["name": name])
        guard let id = (made as? [String: Any])?["uuid"] as? String else {
            throw Failure(status: 0, message: String(localized: "Cloudflare refused the request."))
        }
        return id
    }

    func upload(worker: String, account: String, databaseId: String, bucket: String?, edgeKey: String, script: Data) async throws {
        let boundary = EdgeBundle.newBoundary()
        let body = EdgeBundle.uploadBody(
            boundary: boundary,
            metadata: EdgeBundle.metadata(databaseId: databaseId, bucket: bucket, edgeKey: edgeKey),
            script: script
        )
        try await api.call("PUT", "accounts/\(account)/workers/scripts/\(worker)", body: body, contentType: "multipart/form-data; boundary=\(boundary)")
    }

    func route(host: String, zone: CloudflareSetup.Zone, worker: String) async throws -> String {
        let pattern = "\(host)/*"
        let routes = try await api.call("GET", "zones/\(zone.id)/workers/routes")
        if let match = (routes as? [[String: Any]] ?? []).first(where: { $0["pattern"] as? String == pattern }) {
            guard match["script"] as? String == worker, let id = match["id"] as? String else { throw InstallError.routeTaken(host) }
            return id
        }
        let made = try await api.call("POST", "zones/\(zone.id)/workers/routes", json: ["pattern": pattern, "script": worker])
        guard let id = (made as? [String: Any])?["id"] as? String else {
            throw Failure(status: 0, message: String(localized: "Cloudflare refused the request."))
        }
        return id
    }

    func workersDev(worker: String, account: String) async throws -> String {
        let subdomain: String?
        do {
            subdomain = (try await api.call("GET", "accounts/\(account)/workers/subdomain") as? [String: Any])?["subdomain"] as? String
        } catch let failure as Failure where failure.status == 404 {
            subdomain = nil
        }
        guard let subdomain, !subdomain.isEmpty else { throw InstallError.noWorkersDev }
        try await api.call("POST", "accounts/\(account)/workers/scripts/\(worker)/subdomain", json: ["enabled": true, "previews_enabled": false])
        return "https://\(worker).\(subdomain).workers.dev"
    }

    func turnstileWidget(bucket: String, host: String, account: String) async throws -> (siteKey: String, secret: String) {
        let made = try await api.call("POST", "accounts/\(account)/challenges/widgets", json: [
            "name": "Aktar Edge \(bucket)",
            "domains": [host],
            "mode": "managed",
        ])
        guard let object = made as? [String: Any], let siteKey = object["sitekey"] as? String, let secret = object["secret"] as? String else {
            throw Failure(status: 0, message: "")
        }
        return (siteKey, secret)
    }

    /// Runs `body` again every `pollInterval` for up to `checkTimeout`
    /// while it fails with 401, 5xx or no answer; then the last error.
    @discardableResult
    func retryingCheck<T>(_ body: () async throws -> T) async throws -> T {
        let clock = ContinuousClock()
        let deadline = clock.now + checkTimeout
        while true {
            do {
                return try await body()
            } catch let error as EdgeError where error.isTransient {
                if clock.now + pollInterval > deadline { throw error }
                try await Task.sleep(for: pollInterval)
            }
        }
    }

    /// Polls `info` until it answers and `accept` agrees, for up to
    /// `pollTimeout`. With `acceptLast`, an answer that never satisfied
    /// `accept` is returned at the end instead of failing.
    func waitForInfo(_ client: EdgeClient, acceptLast: Bool = false, accept: (EdgeInfo) -> Bool) async throws -> EdgeInfo {
        let clock = ContinuousClock()
        let deadline = clock.now + pollTimeout
        var last: EdgeInfo?
        while true {
            if let info = try? await client.info() {
                if accept(info) { return info }
                last = info
            }
            if clock.now + pollInterval > deadline { break }
            try await Task.sleep(for: pollInterval)
        }
        if acceptLast, let last { return last }
        throw InstallError.noAnswer(client.base)
    }
}
