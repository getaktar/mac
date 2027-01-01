import XCTest

/// docs/checks-and-extras.md, part 2: link health's result mapping
/// against docs/link-health-vectors.json.
final class LinkHealthTests: XCTestCase {
    private func section(_ name: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "link-health-vectors", withExtension: "json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(json["version"] as? Int, 1)
        return try XCTUnwrap(json[name] as? [String: Any], name)
    }

    private func failure(_ vector: [String: Any]) -> LinkHealth.Failure? {
        switch vector["error"] as? String {
        case "timeout": .timeout
        case "dns": .dns
        case "connection": .connection
        case "too-many-redirects": .tooManyRedirects
        case "tls": .tls(LinkHealth.TLSKind(rawValue: vector["tls"] as? String ?? "") ?? .other)
        default: nil
        }
    }

    func testFallback() throws {
        for vector in try XCTUnwrap(section("request")["fallbackCases"] as? [[String: Any]]) {
            XCTAssertEqual(LinkHealth.usesFallback(headStatus: vector["headStatus"] as! Int), vector["fallback"] as? Bool, "\(vector)")
            // Through Aktar Edge a GET would count a download: never.
            XCTAssertFalse(LinkHealth.usesFallback(headStatus: vector["headStatus"] as! Int, throughEdge: true), "\(vector)")
        }
    }

    func testStatus() throws {
        for vector in try XCTUnwrap(section("status")["cases"] as? [[String: Any]]) {
            let outcome = LinkHealth.outcome(status: vector["status"] as? Int, failure: failure(vector), consecutive: vector["consecutive"] as? Int ?? 1)
            XCTAssertEqual(outcome.state.rawValue, vector["state"] as? String, "\(vector)")
            XCTAssertEqual(outcome.reason?.rawValue, vector["reason"] as? String, "\(vector)")
        }
    }

    func testExpiring() throws {
        for vector in try XCTUnwrap(section("expiring")["cases"] as? [[String: Any]]) {
            let state = LinkHealth.State(rawValue: vector["state"] as! String)!
            let result = LinkHealth.applyingExpiry(.init(state: state), daysLeft: vector["daysLeft"] as? Double)
            XCTAssertEqual(result.state.rawValue, vector["result"] as? String, "\(vector)")
        }
    }

    func testShortLinks() throws {
        for vector in try XCTUnwrap(section("shortLinks")["cases"] as? [[String: Any]]) {
            let target = URL(string: vector["target"] as! String)!
            let short = URL(string: vector["shortLink"] as? String ?? "https://sho.rt/abc")!
            let verdict = LinkHealth.shortLink(status: vector["status"] as? Int, location: vector["location"] as? String, shortLink: short, target: target)
            let state: String = switch verdict {
            case .checkTarget: "check-target"
            case .broken: "short-link-broken"
            case .transient(let status): LinkHealth.outcome(status: status, failure: nil, consecutive: vector["consecutive"] as? Int ?? 1).state.rawValue
            }
            XCTAssertEqual(state, vector["state"] as? String, "\(vector)")
        }
    }

    func testSelection() throws {
        let iso = ISO8601DateFormatter()
        let now = iso.date(from: "2026-12-10T12:00:00Z")!
        for vector in try XCTUnwrap(section("selection")["cases"] as? [[String: Any]]) {
            let checked = LinkHealth.isChecked(
                uploadedAt: iso.date(from: vector["uploadedAt"] as! String)!, deleted: vector["deleted"] as? Bool ?? false,
                link: vector["link"] as? String, linkExpiresAt: (vector["linkExpiresAt"] as? String).flatMap(iso.date(from:)), now: now)
            XCTAssertEqual(checked, vector["checked"] as? Bool, "\(vector)")
        }
    }

    func testNotification() throws {
        for vector in try XCTUnwrap(section("notification")["cases"] as? [[String: Any]]) {
            let previous = (vector["previous"] as! [Any]).map { ($0 as? String).flatMap(LinkHealth.State.init(rawValue:)) }
            let current = (vector["current"] as! [String]).map { LinkHealth.State(rawValue: $0)! }
            XCTAssertEqual(LinkHealth.newlyBroken(previous: previous, current: current), vector["newlyBroken"] as? Int, "\(vector)")
        }
    }

    /// What was fixed, removed or checked on its own while a run went on
    /// isn't undone by the run's results.
    func testMergingKeepsWhatChangedDuringARun() {
        let previous = ["fixed": 1, "rechecked": 1, "same": 1]
        let updated = ["fixed": 2, "rechecked": 2, "same": 2, "new": 2]
        XCTAssertEqual(LinkHealth.merging(updated, previous: previous, current: ["rechecked": 5, "same": 1, "added": 5]),
                       ["rechecked": 5, "same": 2, "new": 2, "added": 5])
    }
}
