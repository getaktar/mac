import Foundation

// O4 (docs/aktar-edge.md, "Same links, different bucket"): the Worker reads
// from an ordered list of origins. Move and Keep Links puts another
// S3-compatible destination in front of what it reads now, copies every
// object there under the same key, then hands that destination the public
// base URL, the `edge` object and the edge key, so links on the
// destination's own domain keep working during and after the move. Stop
// Reading the Old Bucket leaves the new one alone in the list.
//
// Also here: Edge on a non-R2 destination (route mode only, no R2 binding,
// the destination itself as the Worker's only origin).

/// An origin as `PUT origins` takes it and `GET origins` lists it. The
/// secret is write only: left out, the Worker keeps the one it has for the
/// id; listed, there's only `hasSecret`.
struct EdgeOrigin: Equatable, Sendable {
    enum Kind: String, Sendable {
        case r2
        case s3
    }

    var id: String
    var kind: Kind
    var endpoint: String?
    var bucket: String?
    var region: String?
    var pathStyle: Bool?
    var accessKeyId: String?
    var secretAccessKey: String?
    /// As listed: whether the Worker keeps a secret for it.
    var hasSecret = false

    /// The Worker's R2 binding.
    static func r2(id: String = "r2") -> EdgeOrigin {
        EdgeOrigin(id: id, kind: .r2)
    }

    /// One entry of `GET origins`; nil for a kind this version doesn't know.
    init?(_ object: [String: Any]) {
        guard let kind = (object["kind"] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
        self.kind = kind
        id = object["id"] as? String ?? kind.rawValue
        endpoint = object["endpoint"] as? String
        bucket = object["bucket"] as? String
        region = object["region"] as? String
        pathStyle = object["pathStyle"] as? Bool
        accessKeyId = object["accessKeyId"] as? String
        hasSecret = object["hasSecret"] as? Bool ?? false
    }

    init(id: String, kind: Kind, endpoint: String? = nil, bucket: String? = nil, region: String? = nil, pathStyle: Bool? = nil,
         accessKeyId: String? = nil, secretAccessKey: String? = nil) {
        self.id = id
        self.kind = kind
        self.endpoint = endpoint
        self.bucket = bucket
        self.region = region
        self.pathStyle = pathStyle
        self.accessKeyId = accessKeyId
        self.secretAccessKey = secretAccessKey
    }

    /// As `PUT origins` takes it: an R2 origin is its id and kind; an S3
    /// one without a secret keeps the Worker's.
    var json: [String: Any] {
        var object: [String: Any] = ["id": id, "kind": kind.rawValue]
        guard kind == .s3 else { return object }
        if let endpoint { object["endpoint"] = endpoint }
        if let bucket { object["bucket"] = bucket }
        if let region { object["region"] = region }
        if let pathStyle { object["pathStyle"] = pathStyle }
        if let accessKeyId { object["accessKeyId"] = accessKeyId }
        if let secretAccessKey, !secretAccessKey.isEmpty { object["secretAccessKey"] = secretAccessKey }
        return object
    }

    /// The same origin to send back: without its secret, which the Worker
    /// keeps by id.
    var withoutSecret: EdgeOrigin {
        var copy = self
        copy.secretAccessKey = nil
        copy.hasSecret = false
        return copy
    }
}

/// `GET` / `PUT origins`' answer: the list, and whether the Worker has the
/// R2 binding.
struct EdgeOrigins: Equatable, Sendable {
    var origins: [EdgeOrigin]
    var r2: Bool

    init(origins: [EdgeOrigin], r2: Bool) {
        self.origins = origins
        self.r2 = r2
    }

    init(_ object: [String: Any]) {
        origins = (object["origins"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(EdgeOrigin.init) }
        r2 = object["r2"] as? Bool ?? false
    }
}

extension EdgeClient {
    /// `GET origins`.
    func origins() async throws -> EdgeOrigins {
        EdgeOrigins(try await send("GET", "_aktar/v1/admin/origins") ?? [:])
    }

    /// `PUT origins`: replaces the list (1 to 4 entries).
    @discardableResult
    func putOrigins(_ origins: [EdgeOrigin]) async throws -> EdgeOrigins {
        EdgeOrigins(try await send("PUT", "_aktar/v1/admin/origins", body: ["origins": origins.map(\.json)]) ?? [:])
    }
}

enum EdgeMove {
    /// The Worker takes 1 to 4 origins.
    static let maxOrigins = 4

    static var endpointMessage: String {
        String(localized: "Edge reads only from an https endpoint without a folder after the domain.")
    }

    static var noZoneMessage: String {
        String(localized: "Aktar Edge needs this destination\u{2019}s public domain on Cloudflare.")
    }

    // MARK: - Origins

    /// The endpoint as the Worker reads it: `https://<host>` (and a port),
    /// nothing after the host. Nil for an http endpoint or one with a folder.
    static func originEndpoint(_ endpoint: String) -> String? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: withScheme), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.query == nil, components.fragment == nil,
              components.user == nil, components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty else { return nil }
        return "https://" + host + (components.port.map { ":\($0)" } ?? "")
    }

    /// "s3-" and the destination's id lowercased, every run of other
    /// characters than a-z and 0-9 one hyphen, cut to 40 characters without
    /// a trailing hyphen.
    static func originID(destinationID: String) -> String {
        var id = "s3-"
        var lastWasHyphen = false
        for scalar in destinationID.lowercased().unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
                id.unicodeScalars.append(scalar)
                lastWasHyphen = false
            } else if !lastWasHyphen {
                id.append("-")
                lastWasHyphen = true
            }
        }
        id = String(id.prefix(40))
        while id.hasSuffix("-") { id.removeLast() }
        return id
    }

    static func originID(_ destination: DestinationConfig) -> String {
        originID(destinationID: destination.id.uuidString)
    }

    struct OriginError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// A destination as an S3 origin of the Worker, with its keys (sealed
    /// by the Worker with the edge key, never read back).
    static func origin(for destination: DestinationConfig, credentials: StorageCredentials) throws -> EdgeOrigin {
        guard let endpoint = originEndpoint(destination.endpoint) else { throw OriginError(message: endpointMessage) }
        let region = destination.region.trimmingCharacters(in: .whitespacesAndNewlines)
        return EdgeOrigin(
            id: originID(destination),
            kind: .s3,
            endpoint: endpoint,
            bucket: destination.bucket.trimmingCharacters(in: .whitespacesAndNewlines),
            region: region.isEmpty ? "auto" : region,
            pathStyle: destination.forcePathStyle,
            accessKeyId: credentials.accessKeyId,
            secretAccessKey: credentials.secretAccessKey
        )
    }

    /// Step 2: the target first, then what the Worker reads now as the
    /// fallback: the origins it lists (without their secrets, which it
    /// keeps by id), or the R2 binding when it lists none. At most four.
    /// Run again (Continue Move), the target stays first and isn't listed
    /// twice.
    static func moveOrigins(target: EdgeOrigin, current: [EdgeOrigin], hasR2: Bool) -> [EdgeOrigin] {
        let old: [EdgeOrigin]
        if current.isEmpty {
            old = hasR2 ? [.r2()] : []
        } else {
            old = current.filter { $0.id != target.id }.map { $0.kind == .r2 ? .r2(id: $0.id) : $0.withoutSecret }
        }
        return Array(([target] + old).prefix(maxOrigins))
    }

    // MARK: - Targets

    /// Why a destination can't take the files.
    enum TargetProblem: Equatable, Sendable {
        /// Not S3-compatible, the source itself, or without a bucket.
        case notS3
        case hasEdge
        /// http, or a folder after the host.
        case endpoint

        var message: String {
            switch self {
            case .notS3: String(localized: "Pick an S3-compatible destination.")
            case .hasEdge: String(localized: "This destination has its own Aktar Edge.")
            case .endpoint: EdgeMove.endpointMessage
            }
        }
    }

    /// Another S3-compatible destination without its own Edge, with a
    /// bucket and an endpoint the Worker can read.
    static func targetProblem(_ target: DestinationConfig, sourceID: UUID) -> TargetProblem? {
        if target.id == sourceID || target.kind != .s3 { return .notS3 }
        if target.edge != nil { return .hasEdge }
        if target.bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .notS3 }
        if originEndpoint(target.endpoint) == nil { return .endpoint }
        return nil
    }

    /// The destinations a move could go to, each with why it can't when it
    /// can't; usable ones first, in the destinations' order.
    static func targets(for source: DestinationConfig, among destinations: [DestinationConfig]) -> [(destination: DestinationConfig, problem: TargetProblem?)] {
        let all = destinations.filter { $0.id != source.id }.map { ($0, targetProblem($0, sourceID: source.id)) }
        return all.filter { $0.1 == nil } + all.filter { $0.1 != nil }
    }

    /// Move and Keep Links is offered in route mode only: links on the
    /// destination's own domain.
    static func canMove(_ destination: DestinationConfig) -> Bool {
        destination.edge?.mode == .route
    }

    // MARK: - Edge on a non-R2 destination

    /// What the Aktar Edge section offers on a destination without Edge.
    enum SetupOption: Equatable, Sendable {
        /// R2: the bucket binding.
        case r2
        /// Another S3-compatible destination on a domain of its own: route
        /// mode, the destination as the Worker's only origin. The zone is
        /// checked with the token, in Options.
        case s3
        /// Shown with why, without the button.
        case unavailable(String)
    }

    /// Nil for kinds without the section (not S3-compatible).
    static func setupOption(_ destination: DestinationConfig) -> SetupOption? {
        if destination.preset == .cloudflareR2 { return .r2 }
        guard destination.kind == .s3 else { return nil }
        if destination.bucket.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || originEndpoint(destination.endpoint) == nil {
            return .unavailable(endpointMessage)
        }
        guard hasOwnPublicDomain(publicBaseURL: destination.publicBaseURL, endpoint: destination.endpoint) else {
            return .unavailable(noZoneMessage)
        }
        return .s3
    }

    /// One destination per Worker: another destination on this Mac whose
    /// Edge is the Worker this one's setup would use (the old bucket after
    /// a move, or a bucket of the same name elsewhere). Setting up again on
    /// the destination that has it isn't blocked. No request is made.
    static func workerOwner(for destination: DestinationConfig, among destinations: [DestinationConfig]) -> DestinationConfig? {
        let worker = EdgeNames.worker(bucket: destination.bucket)
        return destinations.first { $0.id != destination.id && $0.edge?.worker == worker }
    }

    static func workerTakenMessage(_ owner: DestinationConfig) -> String {
        String(localized: "This bucket\u{2019}s Worker already serves \(owner.name). Remove Edge there first.")
    }

    /// Storage services' own domains, where a public link is never a
    /// domain of the user's.
    static let providerDomains = ["amazonaws.com", "backblazeb2.com", "digitaloceanspaces.com", "wasabisys.com", "cloudflarestorage.com",
                                  "linodeobjects.com", "googleapis.com", "scw.cloud"]

    /// A public link on a domain of the user's own, with nothing after the
    /// host: not r2.dev, not the endpoint's host (or under it) and not a
    /// storage service's own domain.
    static func hasOwnPublicDomain(publicBaseURL: String, endpoint: String) -> Bool {
        let trimmed = publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: withScheme), let host = components.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".r2.dev"), !host.hasSuffix(".workers.dev"),
              components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).isEmpty else { return false }
        func under(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        let endpointTrimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointHost = URLComponents(string: endpointTrimmed.contains("://") ? endpointTrimmed : "https://" + endpointTrimmed)?.host?.lowercased()
        if let endpointHost, !endpointHost.isEmpty, under(endpointHost) { return false }
        return !providerDomains.contains(where: under)
    }

    /// Why the Options step can't go on: a non-R2 destination needs route
    /// mode (no binding to read from on workers.dev).
    static func planProblem(_ plan: EdgeInstaller.Plan, isR2: Bool) -> String? {
        isR2 || plan.mode == .route ? nil : noZoneMessage
    }

    // MARK: - Copying

    /// Share pages (`<file>.html` next to `<file>`), galleries
    /// (`.gallery.html`) and pages put aside by Close Link (`.html.closed`):
    /// written again as pages, not files. `keys` is every key of the bucket.
    static func isAktarPageKey(_ key: String, keys: Set<String>) -> Bool {
        if key.hasSuffix(".gallery.html") || key.hasSuffix(".gallery.html.closed") { return true }
        var page = key
        if page.hasSuffix(".html.closed") { page.removeLast(".closed".count) }
        guard page.hasSuffix(".html") else { return false }
        let file = String(page.dropLast(".html".count))
        return !file.isEmpty && keys.contains(file)
    }

    /// Whether a key goes along: everything but History Sync's own files
    /// (which belong to each bucket) and folder markers.
    static func copiesInMove(_ key: String) -> Bool {
        !SyncLayout.isSyncKey(key) && !key.hasSuffix("/")
    }

    struct Object: Equatable, Sendable {
        let key: String
        let size: Int64
    }

    /// How far a copy is: "Listing files… 1,200 so far", then "Copied
    /// 1,204 of 3,310 files".
    struct Progress: Equatable, Sendable {
        /// Listed so far, then all of them.
        var total = 0
        /// Copied, or already on the target with the same size.
        var copied = 0
        var failed = 0
        var listing = true
    }

    struct Failure: Equatable, Sendable {
        let key: String
        let message: String
    }

    struct CopyResult: Equatable, Sendable {
        var progress: Progress
        var cancelled: Bool
        /// The first few keys that couldn't be copied, with why.
        var failures: [Failure]

        var isComplete: Bool { !cancelled && progress.failed == 0 && progress.copied >= progress.total }
    }

    /// "Listing files… 1,200 so far".
    static func listingText(_ count: Int) -> String {
        String(localized: "Listing files\u{2026} \(count.formatted()) so far")
    }

    /// "Copied 1,204 of 3,310 files", with ", 3 failed." when some did.
    static func copiedText(_ progress: EdgeMove.Progress) -> String {
        let copied = progress.copied.formatted(), total = progress.total.formatted()
        if progress.failed > 0 {
            return String(localized: "Copied \(copied) of \(total) files, \(progress.failed.formatted()) failed.")
        }
        return String(localized: "Copied \(copied) of \(total) files")
    }

    static let failuresKept = 20
    /// Copies at once.
    static let concurrency = 4

    /// Step 3: lists the source, then copies each object the target doesn't
    /// have with the same size. Resumable by nature: a second run skips
    /// what's there. A failure is counted and the copy goes on; the move
    /// finishes only when nothing failed. A listing that fails stops it
    /// (thrown). Cancelling the task stops it after the copies under way.
    @MainActor
    static func copyObjects(_ store: some EdgeMoveStore, report: (Progress) -> Void) async throws -> CopyResult {
        var objects: [Object] = []
        var token: String?
        var progress = Progress()
        repeat {
            if Task.isCancelled { return CopyResult(progress: progress, cancelled: true, failures: []) }
            let page = try await store.list(token: token)
            objects += page.objects.filter { copiesInMove($0.key) }
            progress.total = objects.count
            report(progress)
            token = page.next
        } while token != nil
        progress.listing = false
        report(progress)

        let keys = Set(objects.map(\.key))
        var failures: [Failure] = []
        var next = 0
        var stopped = false
        await withTaskGroup(of: (Object, String?).self) { group in
            func addNext() -> Bool {
                guard next < objects.count, !Task.isCancelled else { return false }
                let object = objects[next]
                next += 1
                let isPage = isAktarPageKey(object.key, keys: keys)
                group.addTask {
                    do {
                        if try await store.targetSize(object.key) != object.size {
                            try await store.copy(object, isPage: isPage)
                        }
                        return (object, nil)
                    } catch {
                        return (object, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
                    }
                }
                return true
            }
            for _ in 0..<concurrency where addNext() {}
            for await (object, failure) in group {
                if let failure {
                    // A request cut short by Cancel isn't a failure of the file.
                    if Task.isCancelled {
                        stopped = true
                    } else {
                        progress.failed += 1
                        if failures.count < failuresKept { failures.append(Failure(key: object.key, message: failure)) }
                    }
                } else {
                    progress.copied += 1
                }
                report(progress)
                if !addNext(), Task.isCancelled { stopped = true }
            }
        }
        let cancelled = (stopped || Task.isCancelled) && progress.copied + progress.failed < progress.total
        return CopyResult(progress: progress, cancelled: cancelled, failures: failures)
    }

    // MARK: - Finishing

    /// Step 4 on the destinations: the target gets the old public base URL
    /// (same host) and the `edge` object as it is (same Worker); with Edge's
    /// 30 days or a year as its link, `temporaryLink` is 7 days as E3 keeps
    /// it. The old destination is kept without Edge and without the
    /// public address it handed over (the host serves the target now); its
    /// other settings stay as they are, and an upload to it stops with the
    /// invalid Public Base URL message until it's given an address.
    static func finishedMove(source: DestinationConfig, target: DestinationConfig) throws -> (source: DestinationConfig, target: DestinationConfig) {
        guard let edge = source.edge else { throw OriginError(message: EdgeLocalAPI.noEdge) }
        var newTarget = target
        newTarget.publicBaseURL = source.publicBaseURL
        if edge.linkDays != nil { newTarget.temporaryLink = .week }
        newTarget.edge = edge
        var newSource = source
        newSource.edge = nil
        newSource.publicBaseURL = ""
        return (newSource, newTarget)
    }

    /// Whether the old destination's Edge section says it has no public
    /// address: only while it's this move's source and still has none.
    static func showsNoPublicAddress(_ destination: DestinationConfig?, state: EdgeMoveState) -> Bool {
        guard let destination, state.sourceId == destination.id.uuidString else { return false }
        return destination.publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The result and the old destination's Edge section after a move.
    static func noPublicAddressText(source: String, host: String, target: String) -> String {
        String(localized: "\(source) no longer has a public address: \(host) serves \(target) now.")
    }

    /// Step 4 in the spec's order: the target saved with the source's
    /// public base URL and `edge`, the edge key moved, the source saved
    /// without `edge`, the records re-pointed, the state `finished`.
    @MainActor
    static func finish(source: DestinationConfig, target: DestinationConfig, state: EdgeMoveState, deps: some EdgeMoveFinishing) throws -> EdgeMoveState {
        let (newSource, newTarget) = try finishedMove(source: source, target: target)
        deps.save(newTarget)
        try deps.moveEdgeKey(from: source.id, to: target.id)
        deps.save(newSource)
        deps.repointRecords(from: source.id, to: newTarget)
        var finished = state
        finished.phase = .finished
        deps.saveState(finished)
        return finished
    }

    /// The R2 bucket Update Edge binds: the destination's own on R2. A
    /// move's target that came from R2 keeps the source's bucket bound
    /// while the old bucket is still read (until Stop Reading the Old
    /// Bucket clears the move); anything else has none.
    static func r2BindingBucket(for destination: DestinationConfig, state: EdgeMoveState?, destinations: [DestinationConfig]) -> String? {
        if let state, state.targetId == destination.id.uuidString,
           let source = destinations.first(where: { $0.id.uuidString == state.sourceId }), source.preset == .cloudflareR2,
           !source.bucket.trimmingCharacters(in: .whitespaces).isEmpty {
            return source.bucket
        }
        return destination.preset == .cloudflareR2 ? destination.bucket : nil
    }
}

/// What a copy needs of the two buckets.
protocol EdgeMoveStore: Sendable {
    /// The source bucket, every key however deep, a page at a time.
    func list(token: String?) async throws -> (objects: [EdgeMove.Object], next: String?)
    /// The size of what the target has at the key, or nil.
    func targetSize(_ key: String) async throws -> Int64?
    func copy(_ object: EdgeMove.Object, isPage: Bool) async throws
}

/// What finishing changes on this Mac.
@MainActor
protocol EdgeMoveFinishing {
    func save(_ destination: DestinationConfig)
    /// The edge key from the source's id to the target's in the Keychain.
    func moveEdgeKey(from: UUID, to: UUID) throws
    /// Library records of the source now belong to the target.
    func repointRecords(from: UUID, to target: DestinationConfig)
    func saveState(_ state: EdgeMoveState)
}

/// The two buckets of a move through their S3 APIs. Pages are read into
/// memory and written as pages; anything else goes through a file in a
/// temporary folder with its content type kept.
struct S3EdgeMoveStore: EdgeMoveStore {
    let source: S3Provider
    let target: S3Provider
    let temp: URL

    /// Pages are small; anything bigger isn't one of Aktar's pages.
    static let pageMaxBytes = 8 * 1024 * 1024
    static let maxBytes: Int64 = 64 * 1024 * 1024 * 1024

    func list(token: String?) async throws -> (objects: [EdgeMove.Object], next: String?) {
        let listing = try await source.listRecursively(prefix: "", continuationToken: token)
        return (listing.objects.map { EdgeMove.Object(key: $0.key, size: $0.size) }, listing.nextContinuationToken)
    }

    func targetSize(_ key: String) async throws -> Int64? {
        try await target.objectSize(key: key)
    }

    func copy(_ object: EdgeMove.Object, isPage: Bool) async throws {
        if isPage, object.size <= Int64(Self.pageMaxBytes) {
            // Gone from the source since the listing: nothing to copy.
            guard let page = try await source.getObject(key: object.key, maxBytes: Self.pageMaxBytes) else { return }
            try await target.putObject(data: page.data, objectKey: object.key, contentType: SharePages.contentType, cacheControl: SharePages.cacheControl)
            return
        }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let file = temp.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let stored = try await source.downloadWithType(key: object.key, to: file, maxBytes: Self.maxBytes) else { return }
        let type = stored.contentType.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "application/octet-stream"
        _ = try await target.upload(fileURL: file, objectKey: object.key, contentType: type, onlyIfNew: false, progress: nil)
    }
}

/// edge-move.json: the move this Mac started, `{sourceId, targetId, phase,
/// startedAt}` (Unix seconds). Not synced.
struct EdgeMoveState: Equatable, Sendable {
    enum Phase: String, Sendable {
        /// From the first origins change until the target took over.
        case copying
        /// The target took over, until Stop Reading the Old Bucket.
        case finished
    }

    var sourceId: String
    var targetId: String
    var phase: Phase
    var startedAt: Int64

    init(sourceId: String, targetId: String, phase: Phase, startedAt: Int64) {
        self.sourceId = sourceId
        self.targetId = targetId
        self.phase = phase
        self.startedAt = startedAt
    }

    init(source: UUID, target: UUID, at date: Date = Date()) {
        self.init(sourceId: source.uuidString, targetId: target.uuidString, phase: .copying, startedAt: Int64(date.timeIntervalSince1970))
    }

    /// Leniently: unknown keys are ignored, anything unusable is no move.
    static func decode(_ data: Data) -> EdgeMoveState? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let source = object["sourceId"] as? String, !source.isEmpty,
              let target = object["targetId"] as? String, !target.isEmpty,
              let phase = (object["phase"] as? String).flatMap(Phase.init(rawValue:)) else { return nil }
        let started = (object["startedAt"] as? NSNumber)?.doubleValue ?? 0
        return EdgeMoveState(sourceId: source, targetId: target, phase: phase, startedAt: started.isFinite ? Int64(started) : 0)
    }

    func encoded() -> Data {
        let object: [String: Any] = ["sourceId": sourceId, "targetId": targetId, "phase": phase.rawValue, "startedAt": startedAt]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    func involves(_ id: UUID) -> Bool {
        sourceId == id.uuidString || targetId == id.uuidString
    }

    /// The saved move against the destinations now: dropped when either one
    /// is gone, or when the one holding Edge lost it (Forget Edge, Remove
    /// Edge), since the Worker can't be told any more.
    static func live(_ state: EdgeMoveState?, destinations: [DestinationConfig]) -> EdgeMoveState? {
        guard let state,
              let source = destinations.first(where: { $0.id.uuidString == state.sourceId }),
              let target = destinations.first(where: { $0.id.uuidString == state.targetId }) else { return nil }
        let holder = state.phase == .copying ? source : target
        return holder.edge != nil ? state : nil
    }
}

/// What a move's result shows: the two destinations' names and the links'
/// host, from the saved state (never the sheet's picker), kept once Stop
/// Reading the Old Bucket has cleared that state.
struct EdgeMoveNames: Equatable, Sendable {
    var source: String
    var target: String
    var host: String
    /// The old destination's id, to see whether it has an address again.
    var sourceId: String?

    init(source: String, target: String, host: String, sourceId: String? = nil) {
        self.source = source
        self.target = target
        self.host = host
        self.sourceId = sourceId
    }

    /// Whether the result says the old destination has no public address:
    /// only while it's still here without one.
    func showsNoPublicAddress(_ destinations: [DestinationConfig]) -> Bool {
        guard let sourceId, let source = destinations.first(where: { $0.id.uuidString == sourceId }) else { return false }
        return source.publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Nil when either destination is gone.
    init?(state: EdgeMoveState, destinations: [DestinationConfig]) {
        guard let source = destinations.first(where: { $0.id.uuidString == state.sourceId }),
              let target = destinations.first(where: { $0.id.uuidString == state.targetId }) else { return nil }
        self.source = source.name
        self.target = target.name
        sourceId = state.sourceId
        // The Worker's host: the source's while copying, the target's after.
        let holder = state.phase == .copying ? source : target
        host = holder.edge?.host ?? source.edge?.host ?? target.edge?.host
            ?? URL(string: holder.publicBaseURL)?.host ?? holder.publicBaseURL
    }
}

/// edge-move.json in Aktar's Application Support folder.
struct EdgeMoveStateFile: Sendable {
    let url: URL

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar", isDirectory: true)
            .appendingPathComponent("edge-move.json")
    }

    init(url: URL = EdgeMoveStateFile.defaultURL) {
        self.url = url
    }

    func load() -> EdgeMoveState? {
        (try? Data(contentsOf: url)).flatMap(EdgeMoveState.decode)
    }

    func save(_ state: EdgeMoveState) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? state.encoded().write(to: url, options: .atomic)
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}
