import XCTest
@testable import Aktar

final class TrashTests: XCTestCase {
    private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    func testKeys() {
        let deleted = date("2026-12-04T23:30:00Z")
        XCTAssertEqual(Trash.key(for: "2026/12/x7Kp2.png", deletedAt: deleted), ".aktar-trash/2026-12-04/2026/12/x7Kp2.png")
        let entry = Trash.entry(forTrashKey: ".aktar-trash/2026-12-04/tmp/7d/a b.png")
        XCTAssertEqual(entry?.originalKey, "tmp/7d/a b.png")
        XCTAssertEqual(entry?.name, "a b.png")
        XCTAssertEqual(entry?.folder, "tmp/7d")
        XCTAssertEqual(entry?.deletedOn, date("2026-12-04T00:00:00Z"))
        XCTAssertEqual(Trash.entry(forTrashKey: ".aktar-trash/2026-12-04/x.png")?.folder, "")
        XCTAssertNil(Trash.entry(forTrashKey: ".aktar-trash/notes/x.png"))
        XCTAssertNil(Trash.entry(forTrashKey: ".aktar-trash/2026-02-30/x.png"))
        XCTAssertNil(Trash.entry(forTrashKey: "2026/12/x.png"))
        XCTAssertEqual(Trash.key(for: "a.png.html", besides: ".aktar-trash/2026-12-04/a.png"), ".aktar-trash/2026-12-04/a.png.html")
    }

    func testDaysLeftAndSweep() {
        let now = date("2026-12-04T10:00:00Z")
        XCTAssertEqual(Trash.daysLeft(deletedOn: date("2026-12-04T00:00:00Z"), now: now), 30)
        XCTAssertEqual(Trash.daysLeft(deletedOn: date("2026-11-24T00:00:00Z"), now: now), 20)
        XCTAssertEqual(Trash.daysLeft(deletedOn: date("2026-10-01T00:00:00Z"), now: now), 0)
        let folders = [".aktar-trash/2026-11-03/", ".aktar-trash/2026-11-04/", ".aktar-trash/2026-12-01/", ".aktar-trash/keep/"]
        XCTAssertEqual(Trash.expiredFolders(folders, now: now), [".aktar-trash/2026-11-03/"])
    }

    func testRestoreNames() {
        XCTAssertEqual(Trash.candidate("2026/12/a.png", number: 2), "2026/12/a-2.png")
        XCTAssertEqual(Trash.candidate("a.tar.gz", number: 3), "a.tar-3.gz")
        XCTAssertEqual(Trash.candidate("notes/README", number: 2), "notes/README-2")
        XCTAssertEqual(Trash.candidate(".env", number: 2), ".env-2")
    }

    func testListingHidesPagesOfListedFiles() {
        let objects = [
            BucketObject(key: ".aktar-trash/2026-12-01/a.png", size: 10, lastModified: nil),
            BucketObject(key: ".aktar-trash/2026-12-01/a.png.html", size: 1, lastModified: nil),
            BucketObject(key: ".aktar-trash/2026-12-01/a.png.html.closed", size: 1, lastModified: nil),
            BucketObject(key: ".aktar-trash/2026-12-03/b.txt", size: 5, lastModified: nil),
            BucketObject(key: ".aktar-trash/2026-12-03/page.html", size: 2, lastModified: nil),
            BucketObject(key: ".aktar-trash/odd/c.txt", size: 2, lastModified: nil),
        ]
        XCTAssertEqual(Trash.listed(objects).map(\.entry.originalKey), ["b.txt", "page.html", "a.png"])
        XCTAssertTrue(Trash.isCompanion(".aktar-trash/x/a.png.gallery.html", of: ".aktar-trash/x/a.png"))
    }

    func testLifecycleRule() {
        let other = LifecycleXML.rules(in: "<LifecycleConfiguration><Rule><ID>keep</ID><Filter><Prefix>logs/</Prefix></Filter><Status>Enabled</Status><Expiration><Days>3</Days></Expiration></Rule></LifecycleConfiguration>")
        let xml = LifecycleXML.mergedWithTrash(other)!
        XCTAssertTrue(xml.contains("<ID>keep</ID>"))
        let rules = LifecycleXML.rules(in: xml)
        XCTAssertTrue(LifecycleXML.trashRuleInPlace(rules))
        XCTAssertNil(LifecycleXML.mergedWithTrash(rules))
        // The expiry rules keep it, and removing them leaves it.
        let withExpiry = LifecycleXML.rules(in: LifecycleXML.merged(rules)!)
        XCTAssertTrue(LifecycleXML.trashRuleInPlace(withExpiry))
        XCTAssertTrue(LifecycleXML.trashRuleInPlace(LifecycleXML.rules(in: LifecycleXML.removingAktarRules(withExpiry)!)))
    }
}
