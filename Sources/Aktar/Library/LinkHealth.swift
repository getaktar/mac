import Foundation

/// Link health (docs/checks-and-extras.md, part 2): the rules, as pure
/// functions, against docs/link-health-vectors.json. `LinkHealthMonitor`
/// makes the requests, keeps the states and shows them.
enum LinkHealth {
    static let maxAgeDays = 90
    static let maxPerRun = 300
    static let timeout: TimeInterval = 10
    static let parallel = 4
    static let maxRedirects = 5
    static let serverErrorRuns = 3
    static let expiringDays = 14.0

    enum State: String, Codable, Sendable, CaseIterable {
        case ok
        case notFound = "not-found"
        case forbidden
        case serverError = "server-error"
        case unreachable
        case certificate
        case shortLinkBroken = "short-link-broken"
        case expiring
        /// This run says nothing new: the previous state stays.
        case unchanged

        var isBroken: Bool {
            switch self {
            case .notFound, .forbidden, .serverError, .unreachable, .certificate, .shortLinkBroken: true
            case .ok, .expiring, .unchanged: false
            }
        }
    }

    enum TLSKind: String, Codable, Sendable {
        case expired
        case wrongName = "wrong-name"
        case untrusted
        case other
    }

    enum Failure: Equatable, Sendable {
        case timeout, dns, connection, tooManyRedirects
        case tls(TLSKind)
    }

    struct Outcome: Equatable, Sendable {
        var state: State
        var reason: TLSKind? = nil
    }

    // MARK: - Requests

    /// HEAD answered this: try a ranged GET instead.
    /// Never for a link through Aktar Edge: a GET there counts a download
    /// (docs/aktar-edge.md, "The owner's own clicks count too"), and the
    /// Worker answers HEAD anyway.
    static func usesFallback(headStatus: Int, throughEdge: Bool = false) -> Bool {
        !throughEdge && (headStatus == 405 || headStatus == 501)
    }

    /// Whether this answer counts toward the 3-run rule (5xx, network,
    /// redirect loops).
    static func isTransient(status: Int?, failure: Failure?) -> Bool {
        if let failure {
            if case .tls = failure { return false }
            return true
        }
        return (status ?? 0) >= 500
    }

    /// The state of one link from its final answer. `consecutive` counts
    /// transient failures in a row, this run included.
    static func outcome(status: Int?, failure: Failure?, consecutive: Int) -> Outcome {
        if let failure {
            switch failure {
            case .tls(let kind):
                return Outcome(state: .certificate, reason: kind)
            case .timeout, .dns, .connection:
                return Outcome(state: consecutive >= serverErrorRuns ? .unreachable : .unchanged)
            case .tooManyRedirects:
                return Outcome(state: consecutive >= serverErrorRuns ? .serverError : .unchanged)
            }
        }
        guard let status else { return Outcome(state: .unchanged) }
        switch status {
        case 200..<300, 304: return Outcome(state: .ok)
        case 401, 403: return Outcome(state: .forbidden)
        case 429: return Outcome(state: .unchanged)
        case 400..<500: return Outcome(state: .notFound)
        case 500...: return Outcome(state: consecutive >= serverErrorRuns ? .serverError : .unchanged)
        default: return Outcome(state: .unchanged)
        }
    }

    /// An OK link whose certificate ends within 14 days.
    static func applyingExpiry(_ outcome: Outcome, daysLeft: Double?) -> Outcome {
        guard outcome.state == .ok, let daysLeft, daysLeft > 0, daysLeft < expiringDays else { return outcome }
        return Outcome(state: .expiring)
    }

    // MARK: - Short links

    enum ShortLinkVerdict: Equatable, Sendable {
        /// It redirects to the file: check the file.
        case checkTarget
        case broken
        /// No verdict from the short link itself (5xx, network): the
        /// outcome comes from these.
        case transient(status: Int?)
    }

    /// The short link's own answer, without following redirects.
    static func shortLink(status: Int?, location: String?, shortLink: URL, target: URL) -> ShortLinkVerdict {
        guard let status else { return .transient(status: nil) }
        if status >= 500 { return .transient(status: status) }
        guard [301, 302, 303, 307, 308].contains(status), let location,
              let resolved = URL(string: location, relativeTo: shortLink)?.absoluteURL else { return .broken }
        return sameTarget(resolved, target) ? .checkTarget : .broken
    }

    /// Scheme and host case-insensitive, default port dropped, path exact,
    /// query and fragment ignored.
    static func sameTarget(_ a: URL, _ b: URL) -> Bool {
        guard let left = URLComponents(url: a, resolvingAgainstBaseURL: true),
              let right = URLComponents(url: b, resolvingAgainstBaseURL: true) else { return false }
        func port(_ c: URLComponents) -> Int? {
            let scheme = c.scheme?.lowercased()
            if let p = c.port, !(scheme == "https" && p == 443), !(scheme == "http" && p == 80) { return p }
            return nil
        }
        let leftPath = left.percentEncodedPath.isEmpty ? "/" : left.percentEncodedPath
        let rightPath = right.percentEncodedPath.isEmpty ? "/" : right.percentEncodedPath
        return left.scheme?.lowercased() == right.scheme?.lowercased()
            && left.host?.lowercased() == right.host?.lowercased()
            && port(left) == port(right)
            && leftPath == rightPath
    }

    // MARK: - Which uploads

    /// Within the last 90 days (inclusive), not deleted, an http(s) link,
    /// and not a temporary link that already expired.
    static func isChecked(uploadedAt: Date, deleted: Bool, link: String?, linkExpiresAt: Date?, now: Date) -> Bool {
        guard !deleted, let link, let scheme = URL(string: link)?.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return false }
        if let linkExpiresAt, linkExpiresAt <= now { return false }
        return uploadedAt >= now.addingTimeInterval(-Double(maxAgeDays) * 86_400)
    }

    // MARK: - Runs

    /// A run's results with what changed while it ran: an entry that isn't
    /// what it was when the run started (`previous`) keeps its `current`
    /// value, or stays away when it's gone.
    static func merging<ID: Hashable, Entry: Equatable>(_ updated: [ID: Entry], previous: [ID: Entry], current: [ID: Entry]) -> [ID: Entry] {
        var merged = updated
        for id in Set(previous.keys).union(current.keys) where previous[id] != current[id] { merged[id] = current[id] }
        return merged
    }

    /// The state to keep: `unchanged` keeps the previous one.
    static func resolved(previous: State?, current: State) -> State? {
        current == .unchanged ? previous : current
    }

    /// Links that became broken in this run.
    static func newlyBroken(previous: [State?], current: [State]) -> Int {
        zip(previous, current).filter { old, new in
            let now = resolved(previous: old, current: new)
            return now?.isBroken == true && old?.isBroken != true
        }.count
    }

    /// "Not found", "Certificate expired", ...
    /// The orange note on a broken row in History.
    static func brokenRowLabel(_ state: State) -> String {
        switch state {
        case .notFound: String(localized: "Link broken \u{00B7} 404")
        case .forbidden: String(localized: "Link broken \u{00B7} 403")
        default: String(localized: "Link broken")
        }
    }

    static func label(_ state: State, reason: TLSKind?) -> String {
        switch state {
        case .ok: String(localized: "Working")
        case .notFound: String(localized: "Not found")
        case .forbidden: String(localized: "Forbidden")
        case .serverError: String(localized: "Server error")
        case .unreachable: String(localized: "Can\u{2019}t be reached")
        case .certificate:
            switch reason ?? .other {
            case .expired: String(localized: "Certificate expired")
            case .wrongName: String(localized: "Certificate for another name")
            case .untrusted: String(localized: "Certificate not trusted")
            case .other: String(localized: "Certificate problem")
            }
        case .shortLinkBroken: String(localized: "Short link broken")
        case .expiring: String(localized: "Certificate ends soon")
        case .unchanged: String(localized: "Not checked")
        }
    }
}
