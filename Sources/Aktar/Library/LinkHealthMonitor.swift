import Foundation
import Observation
import Security
import SwiftData

/// Link health (docs/checks-and-extras.md, part 2): once a day while Aktar
/// runs (and from Check Now), every shared link of the last 90 days
/// gets one request; links that stopped working are marked in the
/// Library and announced once. Nothing is sent anywhere but the links
/// themselves.
@MainActor
@Observable
final class LinkHealthMonitor {
    /// One link's last known state.
    struct Entry: Codable, Equatable, Sendable {
        var state: LinkHealth.State
        var reason: LinkHealth.TLSKind?
        /// Transient failures in a row (5xx, network): reported from 3.
        var consecutive: Int
        var checkedAt: Date
        /// When it was first seen broken in a row of broken runs.
        var brokenSince: Date?

        var isBroken: Bool { state.isBroken }
    }

    static let defaultsKey = "linkHealthDaily"
    static let lastRunKey = "linkHealthLastRun"

    /// Settings > General > Check shared links daily (on by default).
    static var isDailyEnabled: Bool {
        get { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }

    private(set) var entries: [UUID: Entry] = [:]
    private(set) var isRunning = false
    private(set) var lastRun: Date? = UserDefaults.standard.object(forKey: lastRunKey) as? Date
    private(set) var progress: (done: Int, total: Int) = (0, 0)
    /// Links being checked on their own (Retry).
    private(set) var rechecking: Set<UUID> = []

    @ObservationIgnored private let repository: UploadRepository
    @ObservationIgnored private let destinations: DestinationStore
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let fileURL: URL

    init(repository: UploadRepository, destinations: DestinationStore, directory: URL? = nil) {
        self.repository = repository
        self.destinations = destinations
        let support = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aktar", isDirectory: true)
        fileURL = support.appendingPathComponent("LinkHealth.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder.iso.decode([String: Entry].self, from: data) {
            entries = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
        }
    }

    /// Checks every hour whether a day has passed since the last run.
    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runIfDue() }
        }
        // A while after launch, not while it's busy starting.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(120))
            self?.runIfDue()
        }
    }

    func runIfDue(now: Date = .now) {
        guard Self.isDailyEnabled, !isRunning else { return }
        if let lastRun, now.timeIntervalSince(lastRun) < 86_400 { return }
        Task { await run() }
    }

    func entry(for id: UUID) -> Entry? { entries[id] }

    /// Broken links the user hasn't set aside.
    var brokenIDs: Set<UUID> { Set(entries.filter { $0.value.isBroken && ignored[$0.key] == nil }.keys) }

    /// Broken links set aside with Ignore ("Deleted on purpose"), and when.
    private(set) var ignored: [UUID: Date] = LinkHealthMonitor.loadIgnored()

    static let ignoredKey = "linkHealthIgnored"

    var ignoredBrokenIDs: Set<UUID> { Set(entries.filter { $0.value.isBroken && ignored[$0.key] != nil }.keys) }

    func ignore(_ id: UUID) {
        ignored[id] = .now
        saveIgnored()
    }

    func stopIgnoring(_ id: UUID) {
        ignored.removeValue(forKey: id)
        saveIgnored()
    }

    private static func loadIgnored() -> [UUID: Date] {
        let raw = UserDefaults.standard.dictionary(forKey: ignoredKey) as? [String: Date] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    private func saveIgnored() {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: ignored.map { ($0.key.uuidString, $0.value) }), forKey: Self.ignoredKey)
    }

    /// A link the user fixed or removed: its mark goes.
    func forget(_ id: UUID) {
        guard entries.removeValue(forKey: id) != nil else { return }
        save()
    }

    // MARK: - A run

    private struct Target: Sendable {
        let id: UUID
        let name: String
        let link: URL
        /// A short link and what it should redirect to.
        let shortLink: URL?
        let shortTarget: URL?
        /// Its destination has Aktar Edge: HEAD only.
        let throughEdge: Bool
    }

    /// The uploads to check, newest first, at most 300.
    private func targets(now: Date) -> [Target] {
        let since = now.addingTimeInterval(-Double(LinkHealth.maxAgeDays) * 86_400)
        var descriptor = FetchDescriptor<UploadRecord>(
            predicate: #Predicate { $0.trashedAt == nil && $0.remoteDeletedAt == nil && $0.createdAt >= since },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        descriptor.fetchLimit = LinkHealth.maxPerRun * 2
        let records = (try? repository.modelContext.fetch(descriptor)) ?? []
        let shortLinks = Dictionary(grouping: (try? repository.modelContext.fetch(FetchDescriptor<ShortLink>())) ?? [], by: \.uploadID)
        var result: [Target] = []
        for record in records {
            guard let target = target(for: record, uploadedAt: record.createdAt, shortLinks: shortLinks[record.id] ?? [], now: now) else { continue }
            result.append(target)
            if result.count == LinkHealth.maxPerRun { break }
        }
        return result
    }

    /// What to ask for one upload's link, or nil when it isn't checked.
    private func target(for record: UploadRecord, uploadedAt: Date, shortLinks: [ShortLink], now: Date) -> Target? {
        guard let destination = destinations.destination(for: record),
              // A temporary link was copied: it isn't kept, and it's
              // expected to stop.
              destination.temporaryLink == nil,
              // A limited link (docs/aktar-edge.md, E2): checking it
              // could use up a download, and it's meant to stop.
              !record.isEdgeLimited,
              // Deleted by Delete after: expected too.
              record.expiresAt.map({ $0 > now }) ?? true else { return nil }
        guard let link = record.shareURL,
              LinkHealth.isChecked(uploadedAt: uploadedAt, deleted: record.remoteDeletedAt != nil,
                                   link: link.absoluteString, linkExpiresAt: nil, now: now) else { return nil }
        let short = ShortLinkRules.active(shortLinks)
        return Target(id: record.id, name: record.localFilename, link: link,
                      shortLink: short?.url, shortTarget: short.flatMap { URL(string: $0.targetUrl) },
                      throughEdge: destination.edge != nil)
    }

    /// Checks one link now (Retry on the Broken Links page), however old its
    /// upload is. The daily run keeps its time.
    func recheck(_ record: UploadRecord, now: Date = .now) async {
        let id = record.id
        guard !rechecking.contains(id) else { return }
        let shortLinks = (try? repository.modelContext.fetch(FetchDescriptor<ShortLink>(predicate: #Predicate { $0.uploadID == id }))) ?? []
        guard let target = target(for: record, uploadedAt: now, shortLinks: shortLinks, now: now) else { return }
        rechecking.insert(id)
        defer { rechecking.remove(id) }
        let result = await Probe.check(target.link, shortLink: target.shortLink, shortTarget: target.shortTarget,
                                       consecutive: entries[id]?.consecutive ?? 0, throughEdge: target.throughEdge)
        // Removed or uploaded again while it was being checked.
        guard let old = entries[id], let entry = Self.entry(after: result, previous: old, now: now) else { return }
        entries[id] = entry
        save()
    }

    /// An upload's entry after a check; nil when nothing was learned.
    private static func entry(after result: Probe.Result, previous old: Entry?, now: Date) -> Entry? {
        guard !result.offline else { return nil }
        guard let state = LinkHealth.resolved(previous: old?.state, current: result.outcome.state) else {
            // Never checked before and no verdict yet: keep the count.
            return result.transient ? Entry(state: .ok, reason: nil, consecutive: 1, checkedAt: now, brokenSince: nil) : nil
        }
        return Entry(
            state: state, reason: result.outcome.state == .unchanged ? old?.reason : result.outcome.reason,
            consecutive: result.transient ? (old?.consecutive ?? 0) + 1 : 0,
            checkedAt: now, brokenSince: state.isBroken ? (old?.brokenSince ?? now) : nil)
    }

    /// Checks the links now. Returns how many stopped working in this run.
    @discardableResult
    func run(now: Date = .now) async -> Int {
        guard !isRunning else { return 0 }
        isRunning = true
        defer { isRunning = false }
        let targets = targets(now: now)
        progress = (0, targets.count)
        let previous = entries
        var updated = entries
        var newlyBroken: [String] = []

        await withTaskGroup(of: (Target, Probe.Result).self) { group in
            var iterator = targets.makeIterator()
            func addNext() {
                guard let target = iterator.next() else { return }
                let consecutive = previous[target.id]?.consecutive ?? 0
                group.addTask { (target, await Probe.check(target.link, shortLink: target.shortLink, shortTarget: target.shortTarget, consecutive: consecutive, throughEdge: target.throughEdge)) }
            }
            for _ in 0..<LinkHealth.parallel { addNext() }
            for await (target, result) in group {
                progress.done += 1
                let old = previous[target.id]
                if let entry = Self.entry(after: result, previous: old, now: now) {
                    updated[target.id] = entry
                    if entry.isBroken, old?.isBroken != true { newlyBroken.append(target.name) }
                }
                addNext()
            }
        }
        // Uploads no longer in history lose their entries.
        let known = Set(((try? repository.modelContext.fetch(FetchDescriptor<UploadRecord>())) ?? []).map(\.id))
        updated = updated.filter { known.contains($0.key) }
        // Links fixed, removed or checked on their own meanwhile stay that way.
        entries = LinkHealth.merging(updated, previous: previous, current: entries)
        save()
        lastRun = now
        UserDefaults.standard.set(now, forKey: Self.lastRunKey)
        if !newlyBroken.isEmpty {
            NotificationService.notifyBrokenLinks(count: newlyBroken.count, firstName: newlyBroken[0])
        }
        return newlyBroken.count
    }

    private func save() {
        let saved = Dictionary(uniqueKeysWithValues: entries.map { ($0.key.uuidString, $0.value) })
        guard let data = try? JSONEncoder.iso.encode(saved) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

private extension JSONDecoder {
    static let iso: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

private extension JSONEncoder {
    static let iso: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

// MARK: - Requests

/// One link's requests: HEAD (or a ranged GET), 10 s, no cookies, up to 5
/// redirects, and the server certificate's end date.
enum Probe {
    struct Result: Sendable {
        var outcome: LinkHealth.Outcome
        /// Counts toward the 3-run rule.
        var transient: Bool
        /// No network at all: nothing is learned.
        var offline = false
    }

    struct Answer: Sendable {
        var status: Int?
        var location: String?
        var failure: LinkHealth.Failure?
        var offline = false
        var certificateEnd: Date?
    }

    static func check(_ link: URL, shortLink: URL?, shortTarget: URL?, consecutive: Int, throughEdge: Bool = false) async -> Result {
        var url = link
        if let shortLink, let shortTarget {
            let answer = await request(shortLink, method: "GET", followRedirects: false)
            if answer.offline { return Result(outcome: .init(state: .unchanged), transient: false, offline: true) }
            if let failure = answer.failure {
                let transient = LinkHealth.isTransient(status: nil, failure: failure)
                return Result(outcome: LinkHealth.outcome(status: nil, failure: failure, consecutive: consecutive + 1), transient: transient)
            }
            switch LinkHealth.shortLink(status: answer.status, location: answer.location, shortLink: shortLink, target: shortTarget) {
            case .broken:
                return Result(outcome: .init(state: .shortLinkBroken), transient: false)
            case .transient(let status):
                return Result(outcome: LinkHealth.outcome(status: status, failure: nil, consecutive: consecutive + 1), transient: true)
            case .checkTarget:
                url = shortTarget
            }
        }
        var answer = await request(url, method: "HEAD", followRedirects: true)
        if let status = answer.status, LinkHealth.usesFallback(headStatus: status, throughEdge: throughEdge) {
            answer = await request(url, method: "GET", followRedirects: true)
        }
        if answer.offline { return Result(outcome: .init(state: .unchanged), transient: false, offline: true) }
        let transient = LinkHealth.isTransient(status: answer.status, failure: answer.failure)
        var outcome = LinkHealth.outcome(status: answer.status, failure: answer.failure, consecutive: transient ? consecutive + 1 : 0)
        let daysLeft = answer.certificateEnd.map { $0.timeIntervalSinceNow / 86_400 }
        outcome = LinkHealth.applyingExpiry(outcome, daysLeft: daysLeft)
        return Result(outcome: outcome, transient: transient)
    }

    static func request(_ url: URL, method: String, followRedirects: Bool) async -> Answer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = LinkHealth.timeout
        configuration.timeoutIntervalForResource = LinkHealth.timeout
        let delegate = ProbeDelegate(followRedirects: followRedirects)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Aktar link check", forHTTPHeaderField: "User-Agent")
        if method == "GET" { request.setValue("bytes=0-0", forHTTPHeaderField: "Range") }
        do {
            let (_, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            var answer = Answer(status: http?.statusCode, location: http?.value(forHTTPHeaderField: "Location"),
                                certificateEnd: delegate.certificateEnd)
            if delegate.tooManyRedirects, let status = answer.status, (300..<400).contains(status) {
                answer.failure = .tooManyRedirects
                answer.status = nil
            }
            return answer
        } catch {
            return Answer(failure: failure(error), offline: (error as? URLError)?.code == .notConnectedToInternet,
                          certificateEnd: delegate.certificateEnd)
        }
    }

    /// The kind of a failed request.
    static func failure(_ error: Error) -> LinkHealth.Failure {
        guard let error = error as? URLError else { return .connection }
        switch error.code {
        case .timedOut: return .timeout
        case .cannotFindHost, .dnsLookupFailed: return .dns
        case .httpTooManyRedirects, .redirectToNonExistentLocation: return .tooManyRedirects
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid: return .tls(.expired)
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            return .tls(trustKind(error) ?? .untrusted)
        case .secureConnectionFailed, .clientCertificateRejected, .clientCertificateRequired: return .tls(trustKind(error) ?? .other)
        default: return .connection
        }
    }

    /// What SecTrust says about the server's certificate, when the error
    /// carries it.
    private static func trustKind(_ error: URLError) -> LinkHealth.TLSKind? {
        guard let value = error.errorUserInfo["NSURLErrorFailingURLPeerTrustErrorKey"] else { return nil }
        let trust = value as! SecTrust
        var cfError: CFError?
        guard !SecTrustEvaluateWithError(trust, &cfError), let cfError else { return nil }
        switch Int32(CFErrorGetCode(cfError)) {
        case errSecCertificateExpired, errSecCertificateNotValidYet: return .expired
        case errSecHostNameMismatch: return .wrongName
        case errSecNotTrusted, errSecCertificateRevoked, errSecCreateChainFailed: return .untrusted
        default: return .other
        }
    }
}

/// Counts redirects (or refuses them) and reads the server certificate's
/// end date; the trust decision itself is the system's.
private final class ProbeDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let followRedirects: Bool
    private let lock = NSLock()
    private var redirects = 0
    private var _tooManyRedirects = false
    private var _certificateEnd: Date?

    init(followRedirects: Bool) {
        self.followRedirects = followRedirects
    }

    var tooManyRedirects: Bool { lock.withLock { _tooManyRedirects } }
    var certificateEnd: Date? { lock.withLock { _certificateEnd } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard followRedirects else { return completionHandler(nil) }
        let allowed: Bool = lock.withLock {
            redirects += 1
            if redirects > LinkHealth.maxRedirects { _tooManyRedirects = true }
            return redirects <= LinkHealth.maxRedirects
        }
        completionHandler(allowed ? request : nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust,
           let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
           let end = Self.notAfter(leaf) {
            lock.withLock { _certificateEnd = end }
        }
        completionHandler(.performDefaultHandling, nil)
    }

    static func notAfter(_ certificate: SecCertificate) -> Date? {
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
              let number = entry[kSecPropertyKeyValue as String] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: number.doubleValue)
    }
}
