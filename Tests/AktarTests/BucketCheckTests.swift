import XCTest

/// docs/checks-and-extras.md, part 3: Check Bucket's rules against
/// docs/bucket-check-vectors.json.
final class BucketCheckTests: XCTestCase {
    private func section(_ name: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "bucket-check-vectors", withExtension: "json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        return try XCTUnwrap(json[name] as? [String: Any], name)
    }

    private func cases(_ name: String) throws -> [[String: Any]] {
        try XCTUnwrap(section(name)["cases"] as? [[String: Any]], name)
    }

    private func level(_ level: BucketCheck.Level?) -> String { level?.rawValue ?? "absent" }

    func testResponses() throws {
        for vector in try cases("responses") {
            let status = vector["status"] as? Int
            let code = vector["code"] as? String
            let body = code.map { "<Error><Code>\($0)</Code><Message>m</Message></Error>" } ?? ""
            let reply = BucketCheck.reply(status: status, body: body)
            let expected: BucketCheck.Reply = switch vector["result"] as? String {
            case "read": .read(body)
            case "none": .none
            default: .unknown(BucketCheck.Reason(rawValue: vector["reason"] as? String ?? "")!)
            }
            XCTAssertEqual(reply, expected, "\(vector)")
        }
    }

    func testPublicListing() throws {
        for vector in try cases("publicListing") {
            XCTAssertEqual(BucketCheck.publicListing(status: vector["status"] as? Int, body: vector["body"] as? String ?? "").rawValue,
                           vector["level"] as? String, "\(vector)")
        }
    }

    func testPublicWrite() throws {
        for vector in try cases("publicWrite") {
            XCTAssertEqual(BucketCheck.publicWrite(policy: vector["policy"] as? String).rawValue, vector["level"] as? String, "\(vector)")
        }
    }

    func testCORS() throws {
        for vector in try cases("cors") {
            XCTAssertEqual(BucketCheck.cors(xml: vector["xml"] as? String).rawValue, vector["level"] as? String, "\(vector)")
        }
    }

    func testLifecycleMultipart() throws {
        for vector in try cases("lifecycleMultipart") {
            let xml = vector["xml"] as? String
            let rules = try xml.map { try XCTUnwrap(LifecycleXML.configurationRules(in: $0)) } ?? []
            let covered = BucketCheck.abortsMultipart(rules, destinationPrefix: vector["destinationPrefix"] as? String ?? "")
            XCTAssertEqual(covered ? "ok" : "warning", vector["level"] as? String, "\(vector)")
            if let merged = vector["merged"] as? [String] {
                let after = try XCTUnwrap(LifecycleXML.configurationRules(in: BucketCheck.mergedWithAbortRule(rules)))
                XCTAssertEqual(after.compactMap(\.id), merged)
                XCTAssertTrue(BucketCheck.abortsMultipart(after, destinationPrefix: vector["destinationPrefix"] as? String ?? ""))
                // The other rules go back as they came.
                for rule in rules where rule.id != BucketCheck.abortRuleID {
                    XCTAssertTrue(after.contains { $0.raw == rule.raw })
                }
            }
        }
    }

    func testLifecycleExpiry() throws {
        let all = LifecycleXML.merged([])!
        for vector in try cases("lifecycleExpiry") {
            var xml = vector["xml"] as? String
            if xml == "ALL_AKTAR_RULES" { xml = all }
            let rules = xml.flatMap { LifecycleXML.configurationRules(in: $0) } ?? []
            XCTAssertEqual(level(BucketCheck.expiry(usesDeleteAfter: vector["usesDeleteAfter"] as? Bool ?? false, rules: rules)),
                           vector["level"] as? String, "\(vector)")
        }
    }

    func testVersioning() throws {
        for vector in try cases("versioning") {
            let lifecycle = (vector["lifecycle"] as? String).flatMap { LifecycleXML.configurationRules(in: $0) } ?? []
            XCTAssertEqual(BucketCheck.versioning(xml: vector["versioning"] as? String, lifecycle: lifecycle).rawValue,
                           vector["level"] as? String, "\(vector)")
        }
        // Lifecycle that couldn't be read while versioning is on.
        XCTAssertEqual(BucketCheck.versioning(xml: "<VersioningConfiguration><Status>Enabled</Status></VersioningConfiguration>", lifecycle: nil), .warning)
    }

    func testR2DevAndEgress() throws {
        for vector in try cases("r2dev") {
            XCTAssertEqual(BucketCheck.isR2Dev(publicURL: vector["publicURL"] as? String) ? "warning" : "absent", vector["level"] as? String, "\(vector)")
        }
        for vector in try cases("egress") {
            let shows = BucketCheck.showsEgress(preset: vector["preset"] as? String ?? "", endpointHost: vector["endpointHost"] as? String,
                                                publicURL: vector["publicURL"] as? String)
            XCTAssertEqual(shows ? "info" : "absent", vector["level"] as? String, "\(vector)")
        }
    }

    func testEncryptionAndObjectLock() throws {
        for vector in try cases("encryption") {
            XCTAssertEqual(BucketCheck.encryption(xml: vector["xml"] as? String), vector["value"] as? String)
        }
        for vector in try cases("objectLock") {
            XCTAssertEqual(BucketCheck.objectLock(xml: vector["xml"] as? String), vector["value"] as? String)
        }
    }

    func testCheckIDsMatchTheVectorsOrder() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "bucket-check-vectors", withExtension: "json"))
        let notes = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["notes"] as? String)
        XCTAssertTrue(notes.contains(BucketCheck.CheckID.allCases.map(\.rawValue).joined(separator: ", ")))
    }

    func testResultsListAndPrefix() {
        XCTAssertEqual(BucketCheck.destinationPrefix(template: "shots/{year}/{uuid}.{ext}"), "shots/")
        XCTAssertEqual(BucketCheck.destinationPrefix(template: "{year}/{month}/{uuid}.{ext}"), "")
        XCTAssertEqual(BucketCheck.destinationPrefix(template: "/a/b/{uuid}"), "a/b/")
        let results = BucketCheck.results(BucketCheck.Inputs(
            preset: .cloudflareR2, endpointHost: "x.r2.cloudflarestorage.com", publicURL: "https://pub-1.r2.dev",
            destinationPrefix: "", usesDeleteAfter: true,
            listing: (403, "<Error><Code>AccessDenied</Code></Error>"),
            policy: .unknown(.unsupported), cors: .none, lifecycle: .none,
            versioning: .unknown(.forbidden), encryption: .none, objectLock: .unknown(.unsupported), egressNote: nil))
        XCTAssertEqual(results.map(\.id), [.publicListing, .publicWrite, .cors, .lifecycleMultipart, .lifecycleExpiry, .versioning, .r2Dev, .encryption, .objectLock])
        XCTAssertEqual(results.map(\.level), [.ok, .unknown, .ok, .warning, .problem, .unknown, .warning, .info, .unknown])
        XCTAssertEqual(results.first { $0.id == .lifecycleMultipart }?.action, .addAbortRule)
        XCTAssertEqual(results.first { $0.id == .lifecycleExpiry }?.action, .setUpExpiryRules)
    }
}
