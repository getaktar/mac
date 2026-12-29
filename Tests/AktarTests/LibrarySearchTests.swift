import XCTest

/// The search syntax (docs/library.md, part 2).
final class LibrarySearchTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }

    private func terms(_ text: String) -> [LibraryQuery.Clause] {
        LibraryQuery.parse(text, calendar: calendar).clauses
    }

    func testEmpty() {
        XCTAssertTrue(LibraryQuery.parse("").isEmpty)
        XCTAssertTrue(LibraryQuery.parse("   ").isEmpty)
    }

    func testWordsAreFoldedAndAnded() {
        XCTAssertEqual(terms("Invoice  ÇALIŞMA"), [.init(term: .word("invoice"), negated: false), .init(term: .word("calisma"), negated: false)])
    }

    func testQuotedPhraseIsOneWord() {
        XCTAssertEqual(terms("\"Build Failed\" now"), [.init(term: .word("build failed"), negated: false), .init(term: .word("now"), negated: false)])
        XCTAssertEqual(terms("-\"build failed\""), [.init(term: .word("build failed"), negated: true)])
        // An unclosed quote runs to the end.
        XCTAssertEqual(terms("\"build fail"), [.init(term: .word("build fail"), negated: false)])
        // A phrase is never a filter.
        XCTAssertEqual(terms("\"tag:bug\""), [.init(term: .word("tag:bug"), negated: false)])
    }

    func testFilters() throws {
        XCTAssertEqual(terms("tag:Bug"), [.init(term: .tag("bug"), negated: false)])
        XCTAssertEqual(terms("tag:\"Bug Report\""), [.init(term: .tag("bug report"), negated: false)])
        XCTAssertEqual(terms("-tag:bug"), [.init(term: .tag("bug"), negated: true)])
        XCTAssertEqual(terms("in:\"Q4 launch\""), [.init(term: .collection("q4 launch"), negated: false)])
        XCTAssertEqual(terms("is:starred has:note has:tag -has:tag has:text"), [
            .init(term: .starred, negated: false), .init(term: .hasNote, negated: false), .init(term: .hasTag, negated: false),
            .init(term: .hasTag, negated: true), .init(term: .hasText, negated: false),
        ])
        XCTAssertEqual(terms("type:PDF"), [.init(term: .type(.pdf), negated: false)])
        XCTAssertEqual(terms("dest:\"Work S3\""), [.init(term: .destination("work s3"), negated: false)])
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        XCTAssertEqual(terms("after:2026-11-01"), [.init(term: .after(day), negated: false)])
        XCTAssertEqual(terms("-word"), [.init(term: .word("word"), negated: true)])
    }

    func testUnknownNameValueIsAPlainWord() {
        XCTAssertEqual(terms("https://cdn.example.com/a.png"), [.init(term: .word("https://cdn.example.com/a.png"), negated: false)])
        XCTAssertEqual(terms("is:huge"), [.init(term: .word("is:huge"), negated: false)])
        XCTAssertEqual(terms("type:spreadsheet"), [.init(term: .word("type:spreadsheet"), negated: false)])
        XCTAssertEqual(terms("after:yesterday"), [.init(term: .word("after:yesterday"), negated: false)])
        XCTAssertEqual(terms("after:2026-02-30"), [.init(term: .word("after:2026-02-30"), negated: false)])
        XCTAssertEqual(terms("foo:\"a b\""), [.init(term: .word("foo:a b"), negated: false)])
    }

    func testOnlyFilters() {
        let query = LibraryQuery.parse("is:starred tag:bug")
        XCTAssertTrue(query.positiveWords.isEmpty)
        XCTAssertFalse(query.usesImageText)
    }

    // MARK: - Matching

    private func item(name: String = "Screenshot 2026.png", note: String? = nil, tags: [String] = [], collections: [String] = [],
                      starred: Bool = false, mime: String = "image/png", destination: String = "Work S3", created: Date = .now) -> LibrarySearchItem {
        LibrarySearchItem(id: UUID(), filename: name, url: "https://cdn.example.com/\(name)", objectKey: name, mimeType: mime,
                          destinationName: destination, createdAt: created, isStarred: starred, note: note,
                          tagNames: tags.map(LibraryFolding.fold), collectionNames: collections.map(LibraryFolding.fold))
    }

    private func matches(_ item: LibrarySearchItem, _ text: String, _ matches: LibraryTextMatches = .none) -> Bool {
        LibrarySearch.matches(item, query: LibraryQuery.parse(text, calendar: calendar), text: matches)
    }

    func testBytesOfAText() {
        XCTAssertTrue("https://cdn.example.com/a.png".containsBytes(of: "example.com/a"))
        XCTAssertTrue("abc".containsBytes(of: "abc"))
        XCTAssertTrue("abc".containsBytes(of: ""))
        XCTAssertTrue("".containsBytes(of: ""))
        XCTAssertFalse("".containsBytes(of: "a"))
        XCTAssertFalse("ab".containsBytes(of: "abc"))
        XCTAssertTrue("fatura \u{e7}ok".containsBytes(of: "\u{e7}o"))
        XCTAssertFalse("a\nb".containsBytes(of: "ab"))
    }

    /// A word is never found across two fields.
    func testFieldsAreSeparate() {
        let text = LibrarySearchText(filename: "report", url: "https://x/1", objectKey: "2026/1", note: "Final  Version")
        XCTAssertTrue(text.contains("report"))
        XCTAssertTrue(text.contains("final version"))
        XCTAssertFalse(text.contains("reporthttps"))
        XCTAssertFalse(text.contains("report https"))
        XCTAssertFalse(LibrarySearchText(filename: "a", url: "b", objectKey: "c", note: nil).contains("version"))
    }

    func testWordsMatchNotesTagsAndCollections() {
        let upload = item(note: "Fatura için", tags: ["Bug Report"], collections: ["Q4 Launch"])
        XCTAssertTrue(matches(upload, "screenshot"))
        XCTAssertTrue(matches(upload, "fatura icin"))
        XCTAssertTrue(matches(upload, "report"))
        XCTAssertTrue(matches(upload, "launch screenshot"))
        XCTAssertFalse(matches(upload, "launch missing"))
        XCTAssertFalse(matches(upload, "-screenshot"))
    }

    func testFilterMatching() {
        let day = calendar.date(from: DateComponents(year: 2026, month: 11, day: 15))!
        let upload = item(tags: ["Bug"], starred: true, mime: "application/pdf", created: day)
        XCTAssertTrue(matches(upload, "tag:bug is:starred type:pdf dest:work"))
        XCTAssertFalse(matches(upload, "tag:bu"), "a tag matches by its whole name")
        XCTAssertFalse(matches(upload, "-tag:bug"))
        XCTAssertTrue(matches(upload, "has:tag"))
        XCTAssertFalse(matches(upload, "has:note"))
        XCTAssertTrue(matches(upload, "after:2026-11-15 before:2026-11-16"))
        XCTAssertFalse(matches(upload, "before:2026-11-15"))
        XCTAssertFalse(matches(upload, "dest:s3"), "destination is a prefix match")
        XCTAssertTrue(matches(item(mime: "application/zip"), "type:archive"))
        XCTAssertTrue(matches(item(mime: "text/markdown; charset=utf-8"), "type:text"))
    }

    func testImageTextIsMergedIn() {
        let upload = item()
        var text = LibraryTextMatches()
        text.byWord["4471"] = [upload.id]
        text.withText = [upload.id]
        XCTAssertTrue(matches(upload, "invoice", LibraryTextMatches(byWord: ["invoice": [upload.id]])))
        XCTAssertTrue(matches(upload, "4471 has:text", text))
        XCTAssertFalse(matches(upload, "-4471", text))
        let query = LibraryQuery.parse("4471")
        XCTAssertTrue(LibrarySearch.matchedByTextOnly(upload, query: query, text: text))
        XCTAssertFalse(LibrarySearch.matchedByTextOnly(upload, query: LibraryQuery.parse("screenshot"), text: text))
    }

    func testUnknownTagAndCompletion() {
        XCTAssertEqual(LibrarySearch.unknownTag(in: LibraryQuery.parse("tag:nope"), known: ["bug"]), "nope")
        XCTAssertNil(LibrarySearch.unknownTag(in: LibraryQuery.parse("tag:Bug"), known: ["bug"]))
        XCTAssertEqual(LibrarySearch.completionContext("invoice tag:bu")?.term, "tag")
        XCTAssertEqual(LibrarySearch.completionContext("in:\"Q4")?.typed, "Q4")
        XCTAssertNil(LibrarySearch.completionContext("invoice"))
        XCTAssertEqual(LibrarySearch.complete("invoice tag:bu", term: "tag", name: "Bug Report"), "invoice tag:\"Bug Report\" ")
    }

    func testSnippetBoldsTheMatch() throws {
        let snippet = try XCTUnwrap(LibrarySearch.snippet(text: "Header\nTotal due: Çalışma ücreti 4471 TL\nFooter", words: ["calisma"]))
        let plain = String(snippet.characters)
        XCTAssertTrue(plain.contains("Çalışma"))
        let bold = snippet.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.map { String(snippet[$0.range].characters) }
        XCTAssertEqual(bold, ["Çalışma"])
        let long = String(repeating: "a ", count: 100) + "needle" + String(repeating: " b", count: 100)
        let cut = String(try XCTUnwrap(LibrarySearch.snippet(text: long, words: ["needle"])).characters)
        XCTAssertLessThanOrEqual(cut.count, 82)
        XCTAssertTrue(cut.contains("needle"))
    }
}
