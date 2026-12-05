import XCTest

/// Custom uploader answer templates (docs/custom-uploaders.md, "The answer").
final class UploaderTemplateTests: XCTestCase {
    private func answer(_ body: String, headers: [String: String] = [:], url: String? = nil) -> UploaderTemplate.Answer {
        .init(body: Data(body.utf8), headers: headers, url: url.flatMap(URL.init(string:)), filename: "shot 1.png")
    }

    func testJSONPaths() throws {
        let a = answer(#"{"data":{"url":"https://files.example.com/a.png","n":3,"ok":true},"files":[{"url":"https://x.example.com/1"}],"we ird":"w"}"#)
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:data.url}", answer: a), "https://files.example.com/a.png")
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:$.data.url}", answer: a), "https://files.example.com/a.png")
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:files[0].url}", answer: a), "https://x.example.com/1")
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:$.files[0].url}", answer: a), "https://x.example.com/1")
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:['we ird']}", answer: a), "w")
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:data.n}/{json:data.ok}", answer: a), "3/true")
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:missing.path}", answer: a), "")
    }

    func testTextAroundAndNesting() throws {
        let a = answer(#"{"id":"Ab3","inner":"{\"u\":\"https://i.example.com/z\"}"}"#)
        XCTAssertEqual(try UploaderTemplate.evaluate("https://f.example.com/{json:id}.png", answer: a), "https://f.example.com/Ab3.png")
        XCTAssertEqual(try UploaderTemplate.evaluate("{json:{json:inner}|u}", answer: a), "https://i.example.com/z")
    }

    func testResponseHeaderURLAndFilename() throws {
        let a = answer("  https://catbox.example.com/x.png\n", headers: ["Location": "https://l.example.com/1"], url: "https://up.example.com/done")
        XCTAssertEqual(try UploaderTemplate.evaluate("{response}", answer: a), "https://catbox.example.com/x.png")
        XCTAssertEqual(try UploaderTemplate.evaluate("{header:location}", answer: a), "https://l.example.com/1")
        XCTAssertEqual(try UploaderTemplate.evaluate("{responseurl}", answer: a), "https://up.example.com/done")
        XCTAssertEqual(try UploaderTemplate.evaluate("{filename}", answer: a), "shot 1.png")
    }

    func testRegex() throws {
        let a = answer("<a href=\"https://r.example.com/k9\">done</a> id=77")
        XCTAssertEqual(try UploaderTemplate.evaluate(#"{regex:href="([^"]+)"|1}"#, answer: a), "https://r.example.com/k9")
        XCTAssertEqual(try UploaderTemplate.evaluate(#"{regex:id=(?<num>\\d+)|num}"#, answer: a), "77")
        XCTAssertEqual(try UploaderTemplate.evaluate(#"{regex:id=\\d+}"#, answer: a), "id=77")
        XCTAssertEqual(try UploaderTemplate.evaluate(#"{regex:abc-42|(\\d+)|1}"#, answer: a), "42")
    }

    func testXML() throws {
        let a = answer("<rsp><image><url>https://x.example.com/p.jpg</url></image></rsp>")
        XCTAssertEqual(try UploaderTemplate.evaluate("{xml:/rsp/image/url}", answer: a), "https://x.example.com/p.jpg")
        XCTAssertEqual(try UploaderTemplate.evaluate("{xml://url}", answer: a), "https://x.example.com/p.jpg")
        XCTAssertThrowsError(try UploaderTemplate.evaluate("{xml:/a}", answer: answer("not xml <")))
    }

    func testEscapesAndStrayCharacters() throws {
        let a = answer(#"{"u":"x"}"#)
        XCTAssertEqual(try UploaderTemplate.evaluate(#"\{literal\} a|b {json:u}"#, answer: a), "{literal} a|b x")
        XCTAssertEqual(UploaderTemplate.escape("a{b}|c\\"), #"a\{b\}\|c\\"#)
        XCTAssertEqual(try UploaderTemplate.evaluate(UploaderTemplate.escape("{x}|\\"), answer: a), "{x}|\\")
    }

    func testRefusals() {
        XCTAssertThrowsError(try UploaderTemplate.parse("{json:a")) { XCTAssertEqual($0 as? UploaderTemplate.ParseError, .unclosed) }
        XCTAssertThrowsError(try UploaderTemplate.parse("{}")) { XCTAssertEqual($0 as? UploaderTemplate.ParseError, .emptyName) }
        XCTAssertThrowsError(try UploaderTemplate.parse("{random:a|b}")) { XCTAssertEqual($0 as? UploaderTemplate.ParseError, .unknownFunction("random")) }
        XCTAssertThrowsError(try UploaderTemplate.parse("{inputbox}")) { XCTAssertEqual($0 as? UploaderTemplate.ParseError, .unknownFunction("inputbox")) }
        XCTAssertThrowsError(try UploaderTemplate.parse("{json}")) { XCTAssertEqual($0 as? UploaderTemplate.ParseError, .arguments("json")) }
        XCTAssertThrowsError(try UploaderTemplate.parse("{response:x}")) { XCTAssertEqual($0 as? UploaderTemplate.ParseError, .arguments("response")) }
        XCTAssertNoThrow(try UploaderTemplate.parse("{JSON:Data.Url}"))
    }

    func testNotJSON() {
        XCTAssertThrowsError(try UploaderTemplate.evaluate("{json:a}", answer: answer("<html>"))) {
            XCTAssertEqual($0 as? UploaderTemplate.EvalError, .notJSON)
        }
    }
}
