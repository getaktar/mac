import Foundation

/// Check Bucket (docs/checks-and-extras.md, part 3): the rules, as pure
/// functions of what the bucket answered, against
/// docs/bucket-check-vectors.json. `BucketCheckRunner` makes the requests.
enum BucketCheck {
    enum Level: String, Codable, Sendable, Comparable {
        case ok, info, warning, problem, unknown

        private var order: Int {
            switch self {
            case .problem: 0
            case .warning: 1
            case .unknown: 2
            case .info: 3
            case .ok: 4
            }
        }

        static func < (a: Level, b: Level) -> Bool { a.order < b.order }
    }

    /// Why a check couldn't be made.
    enum Reason: String, Sendable {
        case forbidden, unsupported, failed
    }

    /// A keyed GET's reply, before the check's own rule.
    enum Reply: Equatable, Sendable {
        case read(String)
        case none
        case unknown(Reason)
    }

    enum Action: String, Codable, Sendable {
        case addAbortRule = "add-abort-rule"
        case setUpExpiryRules = "set-up-expiry-rules"
    }

    /// The order the list shows them in.
    enum CheckID: String, Codable, CaseIterable, Sendable {
        case publicListing = "public-listing"
        case publicWrite = "public-write"
        case cors
        case lifecycleMultipart = "lifecycle-multipart"
        case lifecycleExpiry = "lifecycle-expiry"
        case versioning
        case r2Dev = "r2-dev"
        case egress
        case encryption
        case objectLock = "object-lock"
    }

    struct Result: Codable, Equatable, Sendable, Identifiable {
        let id: CheckID
        let level: Level
        let title: String
        let detail: String?
        let fix: String?
        let action: Action?
    }

    static let abortRuleID = "aktar-abort-multipart"
    static let abortRuleDays = 7

    // MARK: - Replies

    private static let noneCodes: Set<String> = [
        "NoSuchBucketPolicy", "NoSuchCORSConfiguration", "NoSuchLifecycleConfiguration",
        "ServerSideEncryptionConfigurationNotFoundError", "ObjectLockConfigurationNotFoundError",
    ]
    private static let unsupportedCodes: Set<String> = ["NotImplemented", "MethodNotAllowed", "InvalidRequest"]

    /// nil status: the request didn't get an answer.
    static func reply(status: Int?, body: String) -> Reply {
        guard let status else { return .unknown(.failed) }
        if (200..<300).contains(status) { return .read(body) }
        let code = LifecycleXML.error(in: body).code
        if status == 404, let code, noneCodes.contains(code) { return .none }
        if status == 403 { return .unknown(.forbidden) }
        if status == 501 { return .unknown(.unsupported) }
        if [400, 405].contains(status), let code, unsupportedCodes.contains(code) { return .unknown(.unsupported) }
        return .unknown(.failed)
    }

    // MARK: - Rules

    /// An anonymous listing's answer; nil status is a network error.
    static func publicListing(status: Int?, body: String) -> Level {
        guard let status else { return .unknown }
        return status == 200 && body.contains("<ListBucketResult") ? .problem : .ok
    }

    /// Whether a bucket policy lets anyone write: problem without a
    /// Condition, warning with one, unknown when it isn't JSON.
    static func publicWrite(policy: String?) -> Level {
        guard let policy else { return .ok }
        guard let data = policy.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .unknown }
        let statements: [[String: Any]] = if let list = object["Statement"] as? [[String: Any]] {
            list
        } else if let one = object["Statement"] as? [String: Any] {
            [one]
        } else {
            []
        }
        var level = Level.ok
        for statement in statements {
            guard (statement["Effect"] as? String) == "Allow", statement["NotPrincipal"] == nil,
                  isEveryone(statement["Principal"]), allowsPut(statement["Action"]) else { continue }
            if statement["Condition"] == nil { return .problem }
            level = .warning
        }
        return level
    }

    private static func isEveryone(_ principal: Any?) -> Bool {
        if let text = principal as? String { return text == "*" }
        guard let map = principal as? [String: Any] else { return false }
        if let aws = map["AWS"] as? String { return aws == "*" }
        if let aws = map["AWS"] as? [String] { return aws.contains("*") }
        return false
    }

    private static func allowsPut(_ action: Any?) -> Bool {
        let actions: [String] = (action as? [String]) ?? [action as? String].compactMap { $0 }
        return actions.contains { glob($0.lowercased(), matches: "s3:putobject") }
    }

    /// `*` any run, `?` one character.
    static func glob(_ pattern: String, matches text: String) -> Bool {
        let p = Array(pattern), t = Array(text)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count, p[pi] == "?" || p[pi] == t[ti] {
                pi += 1; ti += 1
            } else if pi < p.count, p[pi] == "*" {
                star = pi; mark = ti; pi += 1
            } else if star >= 0 {
                pi = star + 1; mark += 1; ti = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// `AllowedOrigin` `*` with PUT or DELETE in the same rule.
    static func cors(xml: String?) -> Level {
        guard let xml else { return .ok }
        for rule in LifecycleXML.blocks("CORSRule", in: xml) {
            let origins = LifecycleXML.blocks("AllowedOrigin", in: rule).map { LifecycleXML.unescape($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            let methods = LifecycleXML.blocks("AllowedMethod", in: rule).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            if origins.contains("*"), methods.contains("PUT") || methods.contains("DELETE") { return .warning }
        }
        return .ok
    }

    /// A rule's prefix: `Filter/Prefix`, `Filter/And/Prefix` or the legacy
    /// top-level one; "" when there's none.
    static func prefix(of rule: LifecycleXML.Rule) -> String {
        (rule.prefix ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isEnabled(_ rule: LifecycleXML.Rule) -> Bool {
        rule.status?.trimmingCharacters(in: .whitespacesAndNewlines) == "Enabled"
    }

    /// Whether an enabled rule aborts unfinished multipart uploads under
    /// the destination's folder.
    static func abortsMultipart(_ rules: [LifecycleXML.Rule], destinationPrefix: String) -> Bool {
        rules.contains { rule in
            guard isEnabled(rule), !LifecycleXML.blocks("AbortIncompleteMultipartUpload", in: rule.raw).isEmpty,
                  LifecycleXML.value("DaysAfterInitiation", in: rule.raw) != nil else { return false }
            let prefix = prefix(of: rule)
            return prefix.isEmpty || (!destinationPrefix.isEmpty && destinationPrefix.hasPrefix(prefix))
        }
    }

    /// The configuration Add Rule writes: every other rule as it came,
    /// then Aktar's abort rule.
    static func mergedWithAbortRule(_ rules: [LifecycleXML.Rule]) -> String {
        let kept = rules.filter { $0.id != abortRuleID }.map(\.raw)
        let ours = "<ID>\(abortRuleID)</ID><Filter><Prefix></Prefix></Filter><Status>Enabled</Status>"
            + "<AbortIncompleteMultipartUpload><DaysAfterInitiation>\(abortRuleDays)</DaysAfterInitiation></AbortIncompleteMultipartUpload>"
        return #"<?xml version="1.0" encoding="UTF-8"?>"#
            + #"<LifecycleConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/">"#
            + (kept + [ours]).map { "<Rule>\($0)</Rule>" }.joined()
            + "</LifecycleConfiguration>"
    }

    /// Delete after in use without all of Aktar's rules: problem. Nil when
    /// Delete after isn't used (the check isn't listed).
    static func expiry(usesDeleteAfter: Bool, rules: [LifecycleXML.Rule]) -> Level? {
        guard usesDeleteAfter else { return nil }
        return LifecycleXML.isInPlace(rules) ? .ok : .problem
    }

    /// Versioning on without a rule expiring old versions. `lifecycle` nil
    /// when it couldn't be read.
    static func versioning(xml: String?, lifecycle: [LifecycleXML.Rule]?) -> Level {
        guard let xml, LifecycleXML.value("Status", in: xml)?.trimmingCharacters(in: .whitespacesAndNewlines) == "Enabled" else { return .ok }
        guard let lifecycle else { return .warning }
        let expires = lifecycle.contains { isEnabled($0) && !LifecycleXML.blocks("NoncurrentVersionExpiration", in: $0.raw).isEmpty }
        return expires ? .ok : .warning
    }

    static func isR2Dev(publicURL: String?) -> Bool {
        guard let publicURL, let host = URLComponents(string: publicURL)?.host?.lowercased() else { return false }
        return host == "r2.dev" || host.hasSuffix(".r2.dev")
    }

    /// Amazon S3 without a CDN in front.
    static func showsEgress(preset: String, endpointHost: String?, publicURL: String?) -> Bool {
        let endpoint = (endpointHost ?? "").lowercased()
        let isAmazon = preset == ProviderPreset.amazonS3.rawValue || endpoint.hasSuffix(".amazonaws.com") || endpoint == "amazonaws.com"
        guard isAmazon else { return false }
        guard let publicURL, !publicURL.isEmpty else { return true }
        let host = URLComponents(string: publicURL)?.host?.lowercased() ?? ""
        return host.hasSuffix(".amazonaws.com")
    }

    /// "AES256", "aws:kms", or "none".
    static func encryption(xml: String?) -> String {
        guard let xml, let algorithm = LifecycleXML.value("SSEAlgorithm", in: xml)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !algorithm.isEmpty else { return "none" }
        return algorithm
    }

    /// "Enabled GOVERNANCE 30 days", "Enabled", or "off".
    static func objectLock(xml: String?) -> String {
        guard let xml, LifecycleXML.value("ObjectLockEnabled", in: xml)?.trimmingCharacters(in: .whitespacesAndNewlines) == "Enabled" else { return "off" }
        var parts = ["Enabled"]
        if let mode = LifecycleXML.value("Mode", in: xml) { parts.append(mode) }
        if let days = LifecycleXML.value("Days", in: xml) { parts.append("\(days) days") }
        if let years = LifecycleXML.value("Years", in: xml) { parts.append("\(years) years") }
        return parts.joined(separator: " ")
    }
}

// MARK: - The list

extension BucketCheck {
    /// What the requests brought back, for `results`.
    struct Inputs: Sendable {
        var preset: ProviderPreset
        var endpointHost: String?
        var publicURL: String?
        var destinationPrefix: String
        var usesDeleteAfter: Bool
        var listing: (status: Int?, body: String)
        var policy: Reply
        var cors: Reply
        var lifecycle: Reply
        var versioning: Reply
        var encryption: Reply
        var objectLock: Reply
        /// presetPrices.amazonS3.egress of s3-providers.json.
        var egressNote: String?
    }

    /// "Couldn't check: the key can't read <thing>."
    private static func unknownDetail(_ reason: Reason, thing: String) -> String {
        switch reason {
        case .forbidden: String(localized: "Couldn\u{2019}t check: the key can\u{2019}t read \(thing).")
        case .unsupported: String(localized: "Couldn\u{2019}t check: this service doesn\u{2019}t offer \(thing).")
        case .failed: String(localized: "Couldn\u{2019}t check \(thing) right now.")
        }
    }

    /// Where a provider's public access setting is.
    static func publicAccessFix(_ preset: ProviderPreset) -> String {
        switch preset {
        case .cloudflareR2: String(localized: "In Cloudflare, open R2, the bucket, Settings, and turn off public access for the S3 API; keep only r2.dev or a custom domain public.")
        case .backblazeB2: String(localized: "In Backblaze, open Buckets, Bucket Settings, and set Files in Bucket to Private (links can still be public through a custom domain or Cloudflare).")
        case .amazonS3: String(localized: "In AWS, open S3, the bucket, Permissions: remove s3:ListBucket for everyone from the bucket policy and turn on Block public access for ACLs.")
        default: String(localized: "Remove the bucket policy or ACL that lets everyone list the bucket; reading single files can stay public.")
        }
    }

    static func results(_ inputs: Inputs) -> [Result] {
        var results: [Result] = []

        // Public listing.
        let listing = publicListing(status: inputs.listing.status, body: inputs.listing.body)
        let listingDetail: String = switch listing {
        case .problem: String(localized: "Anyone can list every file in this bucket.")
        case .unknown: unknownDetail(.failed, thing: String(localized: "anonymous listing"))
        default: String(localized: "Anonymous listing is refused.")
        }
        results.append(Result(
            id: .publicListing, level: listing, title: String(localized: "Public listing"),
            detail: listingDetail,
            fix: listing == .problem ? publicAccessFix(inputs.preset) : nil, action: nil))

        // Public write.
        let write: Level
        var writeDetail: String
        switch inputs.policy {
        case .read(let json):
            write = publicWrite(policy: json)
            writeDetail = switch write {
            case .problem: String(localized: "The bucket policy lets anyone upload or overwrite files.")
            case .warning: String(localized: "The bucket policy lets anyone upload under some conditions.")
            case .unknown: String(localized: "The bucket policy couldn\u{2019}t be read.")
            default: String(localized: "The bucket policy doesn\u{2019}t let anyone else upload.")
            }
        case .none:
            write = .ok
            writeDetail = String(localized: "No bucket policy, so nobody else can upload.")
        case .unknown(let reason):
            write = .unknown
            writeDetail = unknownDetail(reason, thing: String(localized: "the bucket policy"))
        }
        results.append(Result(
            id: .publicWrite, level: write, title: String(localized: "Public write"), detail: writeDetail,
            fix: write == .problem || write == .warning ? String(localized: "Remove s3:PutObject for everyone (Principal *) from the bucket policy.") : nil,
            action: nil))

        // CORS.
        switch inputs.cors {
        case .read(let xml):
            let level = cors(xml: xml)
            results.append(Result(
                id: .cors, level: level, title: String(localized: "CORS"),
                detail: level == .warning
                    ? String(localized: "A CORS rule lets any website send PUT or DELETE requests to the bucket.")
                    : String(localized: "No CORS rule lets any website write."),
                fix: level == .warning ? String(localized: "Limit that rule to your own sites, or to GET and HEAD. File requests only need Aktar\u{2019}s own rule.") : nil,
                action: nil))
        case .none:
            results.append(Result(id: .cors, level: .ok, title: String(localized: "CORS"), detail: String(localized: "No CORS rules."), fix: nil, action: nil))
        case .unknown(let reason):
            results.append(Result(id: .cors, level: .unknown, title: String(localized: "CORS"), detail: unknownDetail(reason, thing: String(localized: "the CORS rules")), fix: nil, action: nil))
        }

        // Lifecycle.
        var rules: [LifecycleXML.Rule]?
        switch inputs.lifecycle {
        case .read(let xml): rules = LifecycleXML.configurationRules(in: xml)
        case .none: rules = []
        case .unknown: rules = nil
        }
        if let rules {
            let covered = abortsMultipart(rules, destinationPrefix: inputs.destinationPrefix)
            results.append(Result(
                id: .lifecycleMultipart, level: covered ? .ok : .warning, title: String(localized: "Unfinished uploads"),
                detail: covered
                    ? String(localized: "A rule removes unfinished multipart uploads.")
                    : String(localized: "No rule removes unfinished multipart uploads, so their parts are kept and billed."),
                fix: covered ? nil : String(localized: "Add a rule that removes them after 7 days. Other rules stay as they are."),
                action: covered ? nil : .addAbortRule))
            if let level = expiry(usesDeleteAfter: inputs.usesDeleteAfter, rules: rules) {
                results.append(Result(
                    id: .lifecycleExpiry, level: level, title: String(localized: "Delete after rules"),
                    detail: level == .ok
                        ? String(localized: "Aktar\u{2019}s rules for Delete after are in place.")
                        : String(localized: "Delete after is used, but some of Aktar\u{2019}s rules are missing, so those files won\u{2019}t be deleted."),
                    fix: level == .ok ? nil : String(localized: "Set the rules up again."),
                    action: level == .ok ? nil : .setUpExpiryRules))
            }
        } else if case .unknown(let reason) = inputs.lifecycle {
            results.append(Result(id: .lifecycleMultipart, level: .unknown, title: String(localized: "Unfinished uploads"),
                                  detail: unknownDetail(reason, thing: String(localized: "the lifecycle rules")), fix: nil, action: nil))
        } else {
            results.append(Result(id: .lifecycleMultipart, level: .unknown, title: String(localized: "Unfinished uploads"),
                                  detail: String(localized: "The lifecycle rules couldn\u{2019}t be read."), fix: nil, action: nil))
        }

        // Versioning.
        switch inputs.versioning {
        case .read(let xml):
            let level = versioning(xml: xml, lifecycle: rules)
            let on = LifecycleXML.value("Status", in: xml)?.trimmingCharacters(in: .whitespacesAndNewlines) == "Enabled"
            results.append(Result(
                id: .versioning, level: level, title: String(localized: "Versioning"),
                detail: !on ? String(localized: "Versioning is off.")
                    : level == .ok ? String(localized: "Versioning is on, and old versions expire.")
                    : rules == nil ? String(localized: "Versioning is on, and the lifecycle rules couldn\u{2019}t be read to see whether old versions expire.")
                    : String(localized: "Versioning is on without a rule that expires old versions, so deleted and replaced files keep costing."),
                fix: level == .warning ? String(localized: "Add a lifecycle rule that expires noncurrent versions, or turn versioning off.") : nil,
                action: nil))
        case .none:
            results.append(Result(id: .versioning, level: .ok, title: String(localized: "Versioning"), detail: String(localized: "Versioning is off."), fix: nil, action: nil))
        case .unknown(let reason):
            results.append(Result(id: .versioning, level: .unknown, title: String(localized: "Versioning"), detail: unknownDetail(reason, thing: String(localized: "the versioning setting")), fix: nil, action: nil))
        }

        // r2.dev.
        if isR2Dev(publicURL: inputs.publicURL) {
            results.append(Result(
                id: .r2Dev, level: .warning, title: String(localized: "r2.dev link"),
                detail: String(localized: "Links use r2.dev, which is rate limited and meant for testing."),
                fix: String(localized: "Connect a custom domain to the bucket (Set Up Cloudflare R2 can do it) and use it as the public URL."),
                action: nil))
        }

        // Egress.
        if showsEgress(preset: inputs.preset.rawValue, endpointHost: inputs.endpointHost, publicURL: inputs.publicURL) {
            results.append(Result(
                id: .egress, level: .info, title: String(localized: "Download costs"),
                detail: [String(localized: "Links go straight to Amazon S3, which charges for every download."), inputs.egressNote].compactMap { $0 }.joined(separator: " "),
                fix: String(localized: "A CDN such as CloudFront in front of the bucket lowers the cost."),
                action: nil))
        }

        // Encryption and object lock: notes.
        switch inputs.encryption {
        case .read(let xml):
            let value = encryption(xml: xml)
            results.append(Result(id: .encryption, level: .info, title: String(localized: "Default encryption"),
                                  detail: value == "none" ? String(localized: "None set.") : value, fix: nil, action: nil))
        case .none:
            results.append(Result(id: .encryption, level: .info, title: String(localized: "Default encryption"), detail: String(localized: "None set."), fix: nil, action: nil))
        case .unknown(let reason):
            results.append(Result(id: .encryption, level: .unknown, title: String(localized: "Default encryption"), detail: unknownDetail(reason, thing: String(localized: "the encryption setting")), fix: nil, action: nil))
        }
        switch inputs.objectLock {
        case .read(let xml):
            let value = objectLock(xml: xml)
            results.append(Result(id: .objectLock, level: .info, title: String(localized: "Object lock"),
                                  detail: value == "off" ? String(localized: "Off.") : value, fix: nil, action: nil))
        case .none:
            results.append(Result(id: .objectLock, level: .info, title: String(localized: "Object lock"), detail: String(localized: "Off."), fix: nil, action: nil))
        case .unknown(let reason):
            results.append(Result(id: .objectLock, level: .unknown, title: String(localized: "Object lock"), detail: unknownDetail(reason, thing: String(localized: "the object lock setting")), fix: nil, action: nil))
        }
        return results
    }

    /// The static part of a path template, as a folder: "shots/{year}/x"
    /// gives "shots/".
    static func destinationPrefix(template: String) -> String {
        let fixed = template.split(separator: "{", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard let slash = fixed.lastIndex(of: "/") else { return "" }
        var prefix = String(fixed[...slash])
        while prefix.hasPrefix("/") { prefix.removeFirst() }
        return prefix
    }
}

// MARK: - Running

/// Runs Check Bucket against a destination's bucket: read-only requests
/// with its own keys, plus one anonymous listing.
enum BucketCheckRunner {
    @MainActor
    static func run(_ provider: S3Provider) async -> [BucketCheck.Result] {
        let config = provider.config
        async let listing = provider.anonymousListing()
        async let policy = provider.bucketGET(query: "policy")
        async let cors = provider.bucketGET(query: "cors")
        async let lifecycle = provider.bucketGET(query: "lifecycle")
        async let versioning = provider.bucketGET(query: "versioning")
        async let encryption = provider.bucketGET(query: "encryption")
        async let objectLock = provider.bucketGET(query: "object-lock")
        let endpoint = config.endpoint.contains("://") ? config.endpoint : "https://\(config.endpoint)"
        let publicURL = config.publicBaseURL.trimmingCharacters(in: .whitespaces)
        let uses = (config.expiryDays ?? 0) > 0 || ExpiryRuleStore.shared.isActive(config.id)
        let egress = (S3Providers.prices.presetPrices?[ProviderPreset.amazonS3.rawValue] ?? nil)?.egress
        let inputs = BucketCheck.Inputs(
            preset: config.preset,
            endpointHost: URLComponents(string: endpoint)?.host,
            publicURL: publicURL.isEmpty ? nil : publicURL,
            destinationPrefix: BucketCheck.destinationPrefix(template: config.objectPathTemplate),
            usesDeleteAfter: uses,
            listing: await listing,
            policy: reply(await policy),
            cors: reply(await cors),
            lifecycle: reply(await lifecycle),
            versioning: reply(await versioning),
            encryption: reply(await encryption),
            objectLock: reply(await objectLock),
            egressNote: egress
        )
        return BucketCheck.results(inputs)
    }

    private static func reply(_ answer: (status: Int?, body: String)) -> BucketCheck.Reply {
        BucketCheck.reply(status: answer.status, body: answer.body)
    }
}
