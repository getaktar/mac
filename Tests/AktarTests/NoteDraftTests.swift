import XCTest

/// New Note (docs/share-pages.md, part 9): file names and the kept draft.
final class NoteDraftTests: XCTestCase {
    func testNamesTheFile() {
        // The same table as the other apps' tests.
        let cases: [(name: String, text: String, plain: Bool, expected: String)] = [
            ("", "# Release notes\n\nHello", false, "Release notes.md"),
            ("", "\n\n- [ ] Buy milk", false, "[ ] Buy milk.md"),
            ("", "Plain words here.", true, "Plain words here.txt"),
            ("", "", false, "note.md"),
            ("", "```\n", false, "note.md"),
            ("Plan", "x", false, "Plan.md"),
            ("Plan v1.2", "x", false, "Plan v1.2.md"),
            ("deploy.sh", "x", false, "deploy.sh"),
            ("Notes.MD", "x", true, "Notes.MD"),
            ("a/b:c", "x", false, "a b c.md"),
            (".md", "x", false, "md.md"),
            ("", String(repeating: "word ", count: 40), false, String(repeating: "word ", count: 12).trimmingCharacters(in: .whitespaces) + ".md"),
        ]
        for item in cases {
            let draft = NoteDraft(name: item.name, text: item.text, format: item.plain ? .plain : .markdown)
            XCTAssertEqual(draft.filename, item.expected, "\(item.name) / \(item.text.prefix(20))")
        }
    }

    func testKnowsWhatIsShared() {
        var draft = NoteDraft()
        XCTAssertFalse(draft.hasUnsharedChanges)
        draft.text = " \n"
        XCTAssertFalse(draft.hasUnsharedChanges, "nothing but spaces")
        draft.text = "a"
        XCTAssertTrue(draft.hasUnsharedChanges)
        draft.sharedText = "a"
        XCTAssertFalse(draft.hasUnsharedChanges)
    }

    func testKeepsTheDraft() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let draft = NoteDraft(name: "Plan", text: "# Ğ", format: .plain, recordID: UUID(), sharedText: "x")
        draft.save(to: url)
        XCTAssertEqual(NoteDraft.load(from: url), draft)
        NoteDraft().save(to: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "an empty draft leaves no file")
        XCTAssertEqual(NoteDraft.load(from: url), NoteDraft())
    }
}
