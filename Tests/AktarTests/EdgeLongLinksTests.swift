import XCTest

/// Private links longer than 7 days (docs/aktar-edge.md, E3): links made
/// through the app's own path against the vectors, the Link picker's
/// fallback in destinations.json, expiry dates and the local API's choice.
final class EdgeLongLinksTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "edge-vectors", withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func destination(edge: Bool, temporaryLink: Int? = nil, linkDays: Int? = nil) throws -> DestinationConfig {
        let edgePart = edge
            ? #","edge":{"url":"https://files.example.com","mode":"route","accountId":"acc","worker":"aktar-edge-aktar","databaseId":"db"\#(linkDays.map { ",\"linkDays\":\($0)" } ?? "")}"#
            : ""
        let link = temporaryLink.map { ",\"temporaryLink\":\($0)" } ?? ""
        let json = """
        {"destinations":[{"id":"6F1B2C3D-0000-4000-8000-0000000000E3","name":"R2","preset":"cloudflareR2","endpoint":"https://acc.r2.cloudflarestorage.com",\
        "region":"auto","bucket":"aktar","publicBaseURL":"https://files.example.com","objectPathTemplate":"{short}.{ext}",\
        "forcePathStyle":false,"isDefault":true\(link)\(edgePart)}]}
        """
        return try XCTUnwrap(DestinationsFile.decode(Data(json.utf8))?.destinations.first)
    }

    // MARK: - Signed links

    func testLinksMadeByTheAppMatchVectors() async throws {
        let all = try vectors()
        let edgeKey = try XCTUnwrap(all["edgeKey"] as? String)
        let links = try XCTUnwrap(all["links"] as? [[String: Any]])
        let edge = EdgeSettings(url: "https://files.example.com", mode: .route, accountId: "a", worker: "w", databaseId: "d")
        let maker = EdgeLinkMaker(edge: edge, edgeKey: edgeKey, session: RESTStub.session())
        let recordID = UUID(), destinationID = UUID()
        for link in links {
            let key = try XCTUnwrap(link["key"] as? String)
            let expires = try XCTUnwrap(link["expires"] as? Int)
            let entry = maker.longLink(key: key, expires: expires, recordID: recordID, destinationID: destinationID)
            XCTAssertEqual(entry.url, link["url"] as? String, key)
            XCTAssertEqual(entry.token, link["token"] as? String, key)
            XCTAssertEqual(entry.kind, .signed)
            XCTAssertEqual(entry.key, key)
            XCTAssertEqual(entry.expires, expires)
            XCTAssertEqual(entry.recordId, recordID)
            XCTAssertEqual(entry.destinationId, destinationID)

            // Close revokes exactly that token.
            RESTStub.shared.reset { _ in .json(["ok": true]) }
            try await maker.close(entry, deleteFile: true) { _ in XCTFail("A long link's Close deletes nothing") }
            let request = try XCTUnwrap(RESTStub.shared.requests.first)
            XCTAssertEqual(request.path, "/_aktar/v1/admin/links/revoke")
            XCTAssertEqual(request.header("Authorization"), "Bearer \(edgeKey)")
            XCTAssertEqual(request.json?["token"] as? String, link["token"] as? String)
        }
    }

    // MARK: - The Link picker

    func testEdgeChoiceKeepsASevenDayFallback() throws {
        var destination = try Self.destination(edge: true)
        XCTAssertEqual(LinkChoice.current(destination), .presigned(nil))
        XCTAssertEqual(LinkChoice.choices(hasEdge: true).suffix(2), [.edge(days: 30), .edge(days: 365)])
        XCTAssertFalse(LinkChoice.choices(hasEdge: false).contains(.edge(days: 30)))

        LinkChoice.edge(days: 365).apply(to: &destination)
        XCTAssertEqual(destination.temporaryLink, .week)
        XCTAssertEqual(destination.edge?.linkDays, 365)
        XCTAssertEqual(LinkChoice.current(destination), .edge(days: 365))

        // In destinations.json: linkDays in edge, and 7 days where an older app looks.
        let saved = try XCTUnwrap(DestinationsFile.encode(DestinationsFile.Contents(destinations: [destination])))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let entry = try XCTUnwrap((root["destinations"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["temporaryLink"] as? Int, 604_800)
        XCTAssertEqual((entry["edge"] as? [String: Any])?["linkDays"] as? Int, 365)
        let again = try XCTUnwrap(DestinationsFile.decode(saved)?.destinations.first)
        XCTAssertEqual(LinkChoice.current(again), .edge(days: 365))

        // Back to a presigned choice: linkDays goes.
        LinkChoice.presigned(.hour).apply(to: &destination)
        XCTAssertEqual(destination.temporaryLink, .hour)
        XCTAssertNil(destination.edge?.linkDays)
        LinkChoice.presigned(nil).apply(to: &destination)
        XCTAssertNil(destination.temporaryLink)

        // Without Edge (removed, or an older app's file): 7 days, never an edge object.
        var plain = try Self.destination(edge: false)
        LinkChoice.edge(days: 30).apply(to: &plain)
        XCTAssertNil(plain.edge)
        XCTAssertEqual(plain.temporaryLink, .week)
        XCTAssertEqual(LinkChoice.current(plain), .presigned(.week))

        // A file with linkDays but Edge this version can't read keeps 7 days.
        let older = try Self.destination(edge: false, temporaryLink: 604_800)
        XCTAssertEqual(LinkChoice.current(older), .presigned(.week))
        let stored = try Self.destination(edge: true, temporaryLink: 604_800, linkDays: 30)
        XCTAssertEqual(LinkChoice.current(stored), .edge(days: 30))
    }

    // MARK: - Expiry

    func testExpiries() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(EdgeLongLinks.expiry(days: 30, now: now), 1_800_000_000 + 30 * 86_400)
        XCTAssertEqual(EdgeLongLinks.expiry(days: 365, now: now), 1_800_000_000 + 365 * 86_400)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Istanbul"))
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 12)))
        let end = Date(timeIntervalSince1970: TimeInterval(EdgeLongLinks.expiry(endOf: noon, calendar: calendar)))
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: end)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second], [2027, 3, 14, 23, 59, 59])

        let range = EdgeLongLinks.dateRange(now: noon, calendar: calendar)
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: range.lowerBound), DateComponents(year: 2027, month: 3, day: 15))
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day], from: range.upperBound), DateComponents(year: 2100, month: 12, day: 31))
        XCTAssertLessThanOrEqual(EdgeLongLinks.expiry(endOf: range.upperBound, calendar: calendar), EdgeLongLinks.latestExpiry + 86_400)
    }

    func testLocalAPIChoosesTheLink() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: nil, hasEdge: true, now: now), .presigned(seconds: 3600))
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: 10, hasEdge: true, now: now), .presigned(seconds: 60))
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: 604_800, hasEdge: true, now: now), .presigned(seconds: 604_800))
        // Without Edge: clamped to 7 days, as before.
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: 2_592_000, hasEdge: false, now: now), .presigned(seconds: 604_800))
        // With Edge: a long link.
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: 2_592_000, hasEdge: true, now: now), .long(expires: 1_800_000_000 + 2_592_000))
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: 604_801, hasEdge: true, now: now), .long(expires: 1_800_604_801))
        // Up to the year 2100.
        let latest = Int64(EdgeLongLinks.latestExpiry - 1_800_000_000)
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: latest, hasEdge: true, now: now), .long(expires: EdgeLongLinks.latestExpiry))
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: latest + 1, hasEdge: true, now: now), .tooLate)
        XCTAssertEqual(EdgeLongLinks.apiLink(expiresIn: .max, hasEdge: true, now: now), .tooLate)
    }

    func testEntryExpiry() {
        let entry = EdgeLinkEntry(recordId: UUID(), kind: .signed, key: "k", token: "t", url: "u", expires: 1_800_000_000)
        XCTAssertEqual(entry.expiresAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertFalse(entry.isExpired(now: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertTrue(entry.isExpired(now: Date(timeIntervalSince1970: 1_800_000_001)))
    }
}
