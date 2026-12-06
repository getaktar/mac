import XCTest

/// The imports of docs/more-destinations.md, "Imports": ShareX's Imgur and
/// shared folder accounts, PicGo / PicList's github, imgur and local, and
/// uPic's github and imgur. FTP, FTPS and ownCloud shares are in
/// ShareXSFTPImportTests.
final class MoreImportsTests: XCTestCase {
    private func sharex(_ object: [String: Any]) throws -> ShareXConfigImport.Result {
        try ShareXConfigImport.parse(JSONSerialization.data(withJSONObject: object))
    }

    func testShareXImgurAsTheProviderWithoutAClientID() throws {
        let result = try sharex(["ImgurAccountType": "User", "ImgurDirectLink": false, "ImgurThumbnailType": "Small_Square", "ImgurUploadSelectedAlbum": true])
        let imgur = try XCTUnwrap(result.uploaders.first)
        XCTAssertEqual(imgur.uploadProvider, "imgur")
        XCTAssertEqual(imgur.token, "")
        XCTAssertEqual(imgur.endpoint, "https://api.imgur.com/3/image")
        XCTAssertEqual(imgur.config().uploadProvider, "imgur")
        XCTAssertEqual(imgur.config().httpUploader?.fileField, "image")
        XCTAssertEqual(imgur.notes.count, 5)
        XCTAssertTrue(imgur.notes.contains(String(localized: "Enter your Imgur Client ID.")))

        let anonymous = try sharex(["ImgurAccountType": 0])
        XCTAssertEqual(anonymous.uploaders.first?.notes, [String(localized: "Enter your Imgur Client ID.")])
    }

    func testShareXSharedFolder() throws {
        let result = try sharex(["LocalhostAccountList": [[
            "Name": "Web", "LocalhostRoot": "C:\\inetpub\\wwwroot", "SubFolderPath": "files/%y",
            "HttpHomePath": "https://example.com", "HttpHomePathAutoAddSubFolderPath": true,
        ]]])
        let folder = try XCTUnwrap(result.destinations.first)
        XCTAssertEqual(folder.kind, .local)
        XCTAssertEqual(folder.preset, .localFolder)
        XCTAssertEqual(folder.endpoint, "C:\\inetpub\\wwwroot\\files")
        XCTAssertEqual(folder.publicBaseURL, "https://example.com/files")
        XCTAssertEqual(folder.objectPathTemplate, "{year}/{filename}.{ext}")
        XCTAssertNil(folder.folderBookmark, "the folder is chosen again on this Mac")
        XCTAssertTrue(folder.notes.last?.contains("C:\\inetpub\\wwwroot\\files") ?? false)
    }

    func testShareXSkippedReason() throws {
        let result = try sharex(["DropboxOAuth2Info": ["token": "x"], "GistOAuth2Info": ["token": "y"], "AmazonS3Settings": [:]])
        XCTAssertEqual(Set(result.skipped.map(\.name)), ["Dropbox", "GitHub Gist"])
        XCTAssertTrue(result.skipped.allSatisfy { $0.reason == String(localized: "Aktar can\u{2019}t upload there.") })
    }

    func testPicGoGitHubImgurAndLocal() throws {
        let json = #"""
        {
          "uploader": {
            "github": {"configList": [
              {"_configName": "Blog", "repo": "octo/blog", "branch": "main", "token": "ghp_1", "path": "img/", "customUrl": ""},
              {"_configName": "Pages", "repo": "https://github.com/octo/site.git", "branch": "gh-pages", "token": "ghp_2", "path": "", "customUrl": "https://octo.github.io/site/"}
            ]},
            "imgur": {"configList": [{"_configName": "Default", "clientId": "cid-1", "proxy": "http://127.0.0.1:7890"}]},
            "local": {"configList": [{"_configName": "Sites", "path": "/Users/me/Sites/img", "customUrl": "img.example.com"}]}
          }
        }
        """#
        let result = try CustomUploaderImport.parse(Data(json.utf8), filename: "data.json")
        let blog = try XCTUnwrap(result.destinations.first { $0.name.hasSuffix("Blog") })
        XCTAssertEqual(blog.kind, .github)
        XCTAssertEqual(blog.bucket, "octo/blog")
        XCTAssertEqual(blog.githubBranch, "main")
        XCTAssertEqual(blog.secretKey, "ghp_1")
        XCTAssertEqual(blog.accessKeyID, "")
        XCTAssertEqual(blog.objectPathTemplate, "img/{filename}.{ext}")
        XCTAssertEqual(blog.publicBaseURL, "https://cdn.jsdelivr.net/gh/octo/blog@main")
        XCTAssertEqual(blog.config().githubBranch, "main")
        XCTAssertEqual(blog.config().preset, .github)
        let pages = try XCTUnwrap(result.destinations.first { $0.name.hasSuffix("Pages") })
        XCTAssertEqual(pages.bucket, "octo/site")
        XCTAssertEqual(pages.publicBaseURL, "https://octo.github.io/site")

        let imgur = try XCTUnwrap(result.uploaders.first)
        XCTAssertEqual(imgur.uploadProvider, "imgur")
        XCTAssertEqual(imgur.token, "cid-1")
        XCTAssertEqual(imgur.notes.count, 1, "the proxy is named")

        let local = try XCTUnwrap(result.destinations.first { $0.kind == .local })
        XCTAssertEqual(local.endpoint, "/Users/me/Sites/img")
        XCTAssertEqual(local.publicBaseURL, "https://img.example.com")
        XCTAssertTrue(result.skipped.isEmpty)
    }

    func testUPicGitHubAndImgur() throws {
        func host(_ name: String, _ type: String, _ data: [String: Any]) throws -> String {
            let inner = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
            return String(decoding: try JSONSerialization.data(withJSONObject: ["id": name, "name": name, "type": type, "data": inner]), as: UTF8.self)
        }
        let file = try JSONSerialization.data(withJSONObject: [
            try host("CDN", "github", ["owner": "octo", "repo": "pics", "branch": "main", "token": "t1", "domainType": "cdn", "saveKeyPath": "{year}/{month}/{filename}{.suffix}"]),
            try host("Raw", "github", ["owner": "octo", "repo": "pics", "branch": "dev", "token": "t2", "domainType": "raw"]),
            try host("Mine", "github", ["owner": "octo", "repo": "pics", "branch": "main", "token": "t3", "domainType": "custom", "domain": "pics.example.com"]),
            try host("Imgur", "imgur", ["clientId": "cid"]),
        ])
        let result = try CustomUploaderImport.parse(file, filename: "uPic_hosts.json")
        XCTAssertEqual(result.destinations.map(\.publicBaseURL), [
            "https://cdn.jsdelivr.net/gh/octo/pics@main",
            "https://raw.githubusercontent.com/octo/pics/dev",
            "https://pics.example.com",
        ])
        XCTAssertEqual(result.destinations.first?.objectPathTemplate, "{year}/{month}/{filename}.{ext}")
        XCTAssertEqual(result.destinations.map(\.secretKey), ["t1", "t2", "t3"])
        XCTAssertEqual(result.uploaders.first?.token, "cid")
        XCTAssertEqual(result.uploaders.first?.uploadProvider, "imgur")
        XCTAssertTrue(result.skipped.isEmpty)
    }
}
