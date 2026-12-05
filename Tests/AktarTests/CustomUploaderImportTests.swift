import XCTest

/// Reading other apps' uploader files (docs/custom-uploaders.md, "Imports").
final class CustomUploaderImportTests: XCTestCase {
    private func parse(_ json: String, _ filename: String = "") throws -> ShareXConfigImport.Result {
        try CustomUploaderImport.parse(Data(json.utf8), filename: filename)
    }

    func testCatboxSXCU() throws {
        let result = try parse(#"{"Version":"12.4.1","DestinationType":"ImageUploader, TextUploader, FileUploader","RequestMethod":"POST","RequestURL":"https://catbox.moe/user/api.php","Body":"MultipartFormData","Arguments":{"reqtype":"fileupload"},"FileFormName":"fileToUpload"}"#, "catbox.moe.sxcu")
        // 12.4.1: the $ syntax, converted; this file has no answer templates.
        XCTAssertEqual(result.uploaders.first?.uploader.fileField, "fileToUpload")
        XCTAssertEqual(result.uploaders.first?.name, "ShareX: catbox.moe")
        // 12.3.1 and older is refused.
        let old = try parse(#"{"Version":"12.3.1","DestinationType":"FileUploader","RequestURL":"https://catbox.moe/user/api.php","FileFormName":"f"}"#)
        XCTAssertTrue(old.uploaders.isEmpty)
        XCTAssertEqual(old.skipped.count, 1)

        let modern = try parse(#"{"Version":"16.1.0","Name":"catbox","DestinationType":"ImageUploader, FileUploader","RequestMethod":"POST","RequestURL":"https://catbox.moe/user/api.php","Body":"MultipartFormData","Arguments":{"reqtype":"fileupload","userhash":"abc123"},"FileFormName":"fileToUpload"}"#)
        let uploader = try XCTUnwrap(modern.uploaders.first)
        XCTAssertEqual(uploader.endpoint, "https://catbox.moe/user/api.php")
        XCTAssertEqual(uploader.uploader.fileField, "fileToUpload")
        XCTAssertEqual(uploader.uploader.formFields.map(\.value), ["fileupload", "abc123"])
        XCTAssertEqual(uploader.uploader.url, "")
        XCTAssertEqual(uploader.token, "")
        XCTAssertEqual(uploader.uploader.source, .sharex)
        XCTAssertEqual(uploader.host, "catbox.moe")
    }

    func testShareXSecretsAndAnswer() throws {
        let result = try parse(#"{"Version":"15.0.0","Name":"Zipline","DestinationType":"ImageUploader","RequestURL":"https://z.example.com/api/upload?key=s3cr3t","Headers":{"Authorization":"Bearer s3cr3t","Format":"random"},"Body":"MultipartFormData","FileFormName":"file","URL":"{json:files[0]}","DeletionURL":"{json:delete}","ErrorMessage":"{json:error}"}"#)
        let uploader = try XCTUnwrap(result.uploaders.first)
        XCTAssertEqual(uploader.token, "s3cr3t")
        XCTAssertEqual(uploader.endpoint, "https://z.example.com/api/upload")
        XCTAssertEqual(uploader.uploader.query.first?.value, "{token}")
        XCTAssertEqual(uploader.uploader.headers.first { $0.name == "Authorization" }?.value, "Bearer {token}")
        XCTAssertEqual(uploader.uploader.headers.first { $0.name == "Format" }?.value, "random")
        XCTAssertEqual(uploader.uploader.url, "{json:files[0]}")
        XCTAssertEqual(uploader.uploader.deletionURL, "{json:delete}")
        XCTAssertEqual(uploader.answerFunctions, ["json"])
        XCTAssertEqual(Set(uploader.secretLocations), [.query("key"), .header("Authorization")])

        // Two different secrets.
        let two = try parse(#"{"Version":"15.0.0","DestinationType":"FileUploader","RequestURL":"https://a.example.com/u","Headers":{"Authorization":"Bearer one","X-Api-Key":"two"},"FileFormName":"f"}"#)
        XCTAssertTrue(two.uploaders.isEmpty)
        XCTAssertEqual(two.skipped.count, 1)
    }

    func testShareXBasicAuthAndRefusals() throws {
        let basic = try parse(#"{"Version":"15.0.0","DestinationType":"FileUploader","RequestURL":"https://a.example.com/u","Headers":{"Authorization":"Basic {base64:me:pw}"},"FileFormName":"f"}"#)
        let uploader = try XCTUnwrap(basic.uploaders.first)
        XCTAssertEqual(uploader.token, "me:pw")
        XCTAssertEqual(uploader.uploader.headers.first?.value, "Basic {basic}")

        for json in [
            #"{"Version":"15.0.0","DestinationType":"FileUploader","RequestURL":"https://a.example.com/{prompt:Name}","FileFormName":"f"}"#,
            #"{"Version":"15.0.0","DestinationType":"FileUploader","RequestMethod":"GET","RequestURL":"https://a.example.com/u","FileFormName":"f"}"#,
            #"{"Version":"15.0.0","DestinationType":"FileUploader","RequestURL":"http://a.example.com/u","FileFormName":"f"}"#,
            #"{"Version":"15.0.0","DestinationType":"FileUploader","Body":"JSON","RequestURL":"https://a.example.com/u"}"#,
            #"{"Version":"15.0.0","DestinationType":"FileUploader","RequestURL":"https://a.example.com/u"}"#,
        ] {
            let result = try parse(json)
            XCTAssertTrue(result.uploaders.isEmpty, json)
            XCTAssertEqual(result.skipped.count, 1, json)
        }
    }

    func testShareXDollarSyntax() throws {
        XCTAssertEqual(CustomUploaderImport.migrateDollarSyntax("$json:data.link$"), "{json:data.link}")
        XCTAssertEqual(CustomUploaderImport.migrateDollarSyntax("a{b}$regex:x|1$"), "a\\{b\\}{regex:x|1}")
        let result = try parse(#"{"Version":"13.5.0","DestinationType":"ImageUploader","RequestURL":"https://i.example.com/up","FileFormName":"image","URL":"$json:data.link$"}"#)
        XCTAssertEqual(result.uploaders.first?.uploader.url, "{json:data.link}")
    }

    func testShareXFileThatIsAlsoAShortener() throws {
        let result = try parse(#"{"Version":"15.0.0","Name":"Both","DestinationType":"ImageUploader, URLShortener","RequestURL":"https://a.example.com/u","FileFormName":"f","Arguments":{"url":"{input}"},"URL":"{json:link}"}"#)
        XCTAssertEqual(result.uploaders.count, 1)
        XCTAssertEqual(result.uploaders.first?.uploader.formFields.first?.value, "")
    }

    func testIshareChibisafeAndZipline() throws {
        let chibisafe = try parse(#"{"name":"chibisafe","requestURL":"https://chibisafe.moe/api/upload","headers":{"x-api-key":"API_KEY"},"fileFormName":"file[]","responseURL":"{{url}}","deletionURL":"{{deleteUrl}}","deleteRequestType":"DELETE"}"#, "chibisafe.iscu")
        let uploader = try XCTUnwrap(chibisafe.uploaders.first)
        XCTAssertEqual(uploader.name, "ishare: chibisafe")
        XCTAssertEqual(uploader.token, "API_KEY")
        XCTAssertEqual(uploader.uploader.headers.first { $0.name == "x-api-key" }?.value, "{token}")
        XCTAssertTrue(uploader.uploader.headers.contains { $0.name == "x-file-name" && $0.value == "{filename}" })
        XCTAssertEqual(uploader.uploader.fileField, "file[]")
        XCTAssertEqual(uploader.uploader.url, "{json:url}")
        XCTAssertEqual(uploader.uploader.deletionURL, "{json:deleteUrl}")
        XCTAssertEqual(uploader.uploader.deleteMethod, "DELETE")
        XCTAssertEqual(uploader.uploader.source, .ishare)

        // JSON5: a trailing comma.
        let zipline = try parse("""
        {
            "name": "zipline",
            "requestURL": "https://your-zipline-host.com/api/upload",
            "headers": { "Authorization": "API_KEY", },
            "responseURL": "{{files[0].url}}",
            "fileFormName": "file",
            "viewCount": { "url": "https://your-zipline-host.com/api/user/files/{{files[0].id}}", "path": "views" }
        }
        """, "zipline.iscu")
        let z = try XCTUnwrap(zipline.uploaders.first)
        XCTAssertEqual(z.uploader.url, "{json:files[0].url}")
        XCTAssertEqual(z.token, "API_KEY")
        XCTAssertEqual(z.notes.count, 1)
    }

    func testIshareS3AndOtherKinds() throws {
        let s3 = try parse(#"{"name":"s3","uploaderType":"s3","s3":{"endpoint":"https://s3.us-east-1.amazonaws.com","region":"us-east-1","bucket":"pics","accessKeyId":"AKIA","secretAccessKey":"SECRET","pathStyle":false,"keyTemplate":"{{date}}/{{uuid}}.{{ext}}","publicURL":"https://pics.s3.us-east-1.amazonaws.com/{{key}}"}}"#)
        let destination = try XCTUnwrap(s3.destinations.first)
        XCTAssertEqual(destination.bucket, "pics")
        XCTAssertEqual(destination.publicBaseURL, "https://pics.s3.us-east-1.amazonaws.com")
        XCTAssertEqual(destination.secretKey, "SECRET")
        XCTAssertEqual(destination.objectPathTemplate, "{year}/{month}/{day}/{uuid}.{ext}")
        let unknown = try parse(#"{"name":"s3","uploaderType":"s3","s3":{"endpoint":"https://s3.amazonaws.com","bucket":"b","accessKeyId":"A","keyTemplate":"{{timestamp}}.{{ext}}"}}"#)
        XCTAssertEqual(unknown.destinations.first?.objectPathTemplate, DestinationConfig.defaultObjectPathTemplate)

        // ishare's own examples (castdrian/ishare examples/webdav.iscu, sftp.iscu).
        let webdav = try parse(#"{"name":"Nextcloud","uploaderType":"webdav","webdav":{"url":"https://cloud.example.com/remote.php/dav/files/USERNAME/ishare","username":"USERNAME","password":"APP_PASSWORD","authentication":"basic","pathTemplate":"{{date}}/{{uuid}}.{{ext}}","createDirectories":true,"publicURL":"https://files.example.com/ishare/{{path}}"}}"#, "webdav.iscu")
        let dav = try XCTUnwrap(webdav.destinations.first)
        XCTAssertEqual(dav.kind, .webdav)
        XCTAssertEqual(dav.endpoint, "https://cloud.example.com/remote.php/dav/files/USERNAME/ishare")
        XCTAssertEqual(dav.publicBaseURL, "https://files.example.com/ishare")
        XCTAssertEqual(dav.objectPathTemplate, "{year}/{month}/{day}/{uuid}.{ext}")
        XCTAssertEqual(dav.secretKey, "APP_PASSWORD")

        let sftp = try parse(#"{"name":"My server (SFTP)","uploaderType":"sftp","sftp":{"host":"files.example.com","port":2222,"username":"deploy","privateKey":"-----BEGIN OPENSSH PRIVATE KEY-----\nKEY\n-----END OPENSSH PRIVATE KEY-----","directory":"/var/www/i.example.com","pathTemplate":"{{year}}/{{month}}/{{random}}.{{ext}}","publicURL":"https://i.example.com/{{path}}","hostKeyFingerprint":"SHA256:x"}}"#, "sftp.iscu")
        let server = try XCTUnwrap(sftp.destinations.first)
        XCTAssertEqual(server.kind, .sftp)
        XCTAssertEqual(server.endpoint, "files.example.com:2222")
        XCTAssertEqual(server.bucket, "/var/www/i.example.com")
        XCTAssertEqual(server.objectPathTemplate, "{year}/{month}/{random}.{ext}")
        XCTAssertTrue(server.secretKey?.hasPrefix("-----BEGIN OPENSSH") == true)
        XCTAssertEqual(server.notes.count, 1)

        let url = try parse(#"{"name":"u","uploaderType":"sftp","sftp":{"host":"sftp://me@h.example.com:2200/srv","username":""}}"#)
        XCTAssertEqual(url.destinations.first?.endpoint, "h.example.com:2200")
        XCTAssertEqual(url.destinations.first?.accessKeyID, "me")
        XCTAssertEqual(url.destinations.first?.bucket, "/srv")

        let dropbox = try parse(#"{"name":"box","uploaderType":"dropbox"}"#, "box.iscu")
        XCTAssertEqual(dropbox.skipped.count, 1)
    }

    func testPicListDataJSON() throws {
        let json = #"""
        {
          "picBed": {"uploader": "aws-s3-plist", "current": "aws-s3-plist"},
          "uploader": {
            "aws-s3-plist": {"configList": [{"_configName": "R2", "accessKeyID": "k", "secretAccessKey": "s", "bucketName": "img", "uploadPath": "pics/", "region": "auto", "endpoint": "https://abc.r2.cloudflarestorage.com", "urlPrefix": "https://img.example.com/", "pathStyleAccess": true, "disableBucketPrefixToURL": true}]},
            "advancedplist": {"configList": [{"_configName": "Lsky", "endpoint": "https://lsky.example.com/api/v1/upload", "method": "POST", "formDataKey": "file", "headers": "{\"Authorization\": \"Bearer t0k\"}", "body": "{}", "resDataPath": "data.links.url", "customPrefix": ""}]},
            "smms": {"configList": [{"_configName": "Default", "token": "x"}]},
            "webdavplist": {"configList": [{"_configName": "Nas", "host": "dav.example.com", "username": "me", "password": "pw", "path": "/up", "customUrl": "https://files.example.com"}]}
          },
          "buildIn": {"rename": {"enable": true, "format": "{y}/{m}/{uuid}"}}
        }
        """#
        let result = try parse(json, "data.json")
        XCTAssertEqual(result.destinations.count, 2)
        let r2 = try XCTUnwrap(result.destinations.first { $0.kind == .s3 })
        XCTAssertEqual(r2.preset, .cloudflareR2)
        XCTAssertEqual(r2.publicBaseURL, "https://img.example.com")
        XCTAssertEqual(r2.objectPathTemplate, "pics/{year}/{month}/{uuid}.{ext}")
        let dav = try XCTUnwrap(result.destinations.first { $0.kind == .webdav })
        XCTAssertEqual(dav.endpoint, "https://dav.example.com/up")
        let lsky = try XCTUnwrap(result.uploaders.first)
        XCTAssertEqual(lsky.token, "t0k")
        XCTAssertEqual(lsky.uploader.url, "{json:data.links.url}")
        XCTAssertEqual(lsky.uploader.source, .picgo)
        XCTAssertEqual(result.skipped.map(\.name), ["smms: Default"])
    }

    func testUPicHosts() throws {
        let custom = #"{"url":"https://u.example.com/upload","method":"POST","field":"file","headers":"[{\"key\":\"Content-Type\",\"value\":\"multipart/form-data\"},{\"key\":\"token\",\"value\":\"abc\"}]","bodys":"[{\"key\":\"name\",\"value\":\"{filename}{.suffix}\"}]","resultPath":"['data','url']","domain":"","suffix":""}"#
        let host = try JSONSerialization.data(withJSONObject: ["id": "1", "name": "Mine", "type": "custom", "data": custom])
        let s3Data = #"{"bucket":"b","accessKey":"k","secretKey":"s","region":"eu-west-1","domain":"https://cdn.example.com","saveKeyPath":"{year}/{filename}{.suffix}"}"#
        let s3 = try JSONSerialization.data(withJSONObject: ["id": "2", "name": "S3", "type": "s3", "data": s3Data])
        let base64 = #"{"url":"https://b.example.com/upload","method":"POST","field":"file","headers":"[]"}"#
        let json = try JSONSerialization.data(withJSONObject: ["id": "3", "name": "Base64", "type": "custom", "data": base64])
        let file = try JSONSerialization.data(withJSONObject: [String(decoding: host, as: UTF8.self), String(decoding: s3, as: UTF8.self), String(decoding: json, as: UTF8.self)])
        let result = try CustomUploaderImport.parse(file, filename: "uPic_hosts.json")
        let uploader = try XCTUnwrap(result.uploaders.first)
        XCTAssertEqual(uploader.token, "abc")
        XCTAssertEqual(uploader.uploader.headers.map(\.name), ["token"])
        XCTAssertEqual(uploader.uploader.formFields.first?.value, "{filename}.{ext}")
        XCTAssertEqual(uploader.uploader.url, "{json:data.url}")
        let destination = try XCTUnwrap(result.destinations.first)
        XCTAssertEqual(destination.objectPathTemplate, "{year}/{filename}.{ext}")
        XCTAssertEqual(destination.publicBaseURL, "https://cdn.example.com")
        XCTAssertEqual(result.skipped.map(\.name), ["Base64"])
    }

    func testUnknownFile() {
        XCTAssertThrowsError(try parse(#"{"hello":"world"}"#))
        XCTAssertThrowsError(try parse("not json"))
    }

    func testShareXConfigListImportsFileUploaders() throws {
        let json = #"{"CustomUploadersList":[{"Version":"15.0.0","Name":"Mine","DestinationType":"ImageUploader","RequestURL":"https://m.example.com/up","FileFormName":"f","URL":"{json:url}"}]}"#
        let result = try ShareXConfigImport.parse(Data(json.utf8))
        XCTAssertEqual(result.uploaders.first?.name, "ShareX: Mine")
    }

    func testUploaderConfig() throws {
        let result = try parse(#"{"Version":"15.0.0","Name":"X","DestinationType":"FileUploader","RequestURL":"https://x.example.com/u","FileFormName":"f"}"#)
        let config = try XCTUnwrap(result.uploaders.first).config()
        XCTAssertEqual(config.kind, .http)
        XCTAssertEqual(config.storageLocation, "x.example.com")
    }
}
