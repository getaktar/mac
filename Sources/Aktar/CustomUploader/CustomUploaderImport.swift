import Foundation

/// Reads other apps' uploader configurations into custom uploaders and
/// storage destinations (docs/custom-uploaders.md, "Imports"): ShareX
/// `.sxcu` (and the custom uploaders in its UploadersConfig.json), ishare
/// `.iscu`, PicGo / PicList `data.json` and uPic's `uPic_hosts.json`.
/// Nothing is saved here: the result goes to the review, where each
/// uploader says which host gets the files and the token.
enum CustomUploaderImport {
    /// A custom uploader found in a file.
    struct Uploader: Identifiable, Equatable {
        let id = UUID()
        var name: String
        var endpoint: String
        var uploader: HTTPUploader
        /// The secret taken out of the configuration; "" when none.
        var token: String
        var secretLocations: [ShareXImport.SecretLocation]
        /// What the review mentions (dropped settings and the like).
        var notes: [String] = []
        /// A service from docs/upload-providers.json (Imgur): its request is
        /// fixed and the review asks for the token when it's empty.
        var uploadProvider: String? = nil

        var host: String { URL(string: endpoint)?.host() ?? endpoint }

        /// The answer's functions, as written, for the consent screen.
        var answerFunctions: [String] {
            var names: [String] = []
            for template in [uploader.url, uploader.thumbnailURL, uploader.deletionURL, uploader.errorMessage].compactMap({ $0 }) {
                for node in (try? UploaderTemplate.parse(template)) ?? [] {
                    if case .call(let name, _) = node, !names.contains(name) { names.append(name) }
                }
            }
            return names
        }

        func config(id: UUID = UUID()) -> DestinationConfig {
            DestinationConfig(
                id: id, name: name, preset: .customHTTP, endpoint: endpoint, region: "", bucket: "",
                publicBaseURL: "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false,
                httpUploader: uploader, uploadProvider: uploadProvider
            )
        }

        /// The provider's request with `token`, as an import of it.
        static func provider(_ provider: UploadProvider, name: String, token: String, notes: [String] = []) -> Uploader {
            var uploader = Uploader(name: name, endpoint: provider.endpoint, uploader: provider.httpUploader, token: token, secretLocations: [], notes: notes)
            uploader.uploadProvider = provider.id
            return uploader
        }

        static func == (a: Uploader, b: Uploader) -> Bool {
            a.name == b.name && a.endpoint == b.endpoint && a.uploader == b.uploader && a.token == b.token
                && a.secretLocations == b.secretLocations && a.notes == b.notes && a.uploadProvider == b.uploadProvider
        }
    }

    enum Failure: LocalizedError, Equatable {
        case unknownFile
        case refused(String)

        var errorDescription: String? {
            switch self {
            case .unknownFile:
                return String(localized: "Aktar can\u{2019}t read this file. It takes ShareX (.sxcu), ishare (.iscu), PicGo or PicList (data.json) and uPic (uPic_hosts.json) files.")
            case .refused(let reason):
                return reason
            }
        }
    }

    static let maxBytes = 5 * 1024 * 1024

    // MARK: - Any file

    /// Reads any of the supported files, told apart by their content.
    static func read(fileAt url: URL) throws -> ShareXConfigImport.Result {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maxBytes else { throw Failure.unknownFile }
        return try parse(data, filename: url.lastPathComponent)
    }

    static func parse(_ data: Data, filename: String = "") throws -> ShareXConfigImport.Result {
        let json = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed, .fragmentsAllowed])
        // uPic: an array of JSON strings.
        if let array = json as? [Any], array.allSatisfy({ $0 is String }), !array.isEmpty {
            return try upic(array as! [String])
        }
        guard let root = json as? [String: Any] else { throw Failure.unknownFile }
        let lower = Dictionary(root.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        if lower["picbed"] != nil || (lower["uploader"] is [String: Any] && lower["requesturl"] == nil) {
            return picgo(root)
        }
        if root["CustomUploadersList"] != nil || root["AmazonS3Settings"] != nil {
            return try ShareXConfigImport.parse(data)
        }
        if lower["destinationtype"] != nil || filename.lowercased().hasSuffix(".sxcu") {
            return sxcuResult(root, data: data)
        }
        if lower["responseurl"] != nil || lower["uploadertype"] != nil || filename.lowercased().hasSuffix(".iscu") {
            return iscu(root)
        }
        throw Failure.unknownFile
    }

    // MARK: - ShareX

    /// A `.sxcu`: a file uploader becomes a custom uploader, a shortener the
    /// short link import as before; a file that's both gives both.
    static func sxcuResult(_ object: [String: Any], data: Data) -> ShareXConfigImport.Result {
        var result = ShareXConfigImport.Result()
        let name = sharexName(object)
        let types = sharexTypes(object)
        if types.contains("urlshortener") {
            do {
                result.shorteners.append(.init(name: name, imported: try ShareXImport.parse(data, allowInsecureHTTP: false)))
            } catch {
                result.skipped.append(.init(name: name, reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        if !types.isDisjoint(with: ["imageuploader", "fileuploader", "textuploader"]) || types.isEmpty {
            do {
                result.uploaders.append(try sharex(object))
            } catch {
                result.skipped.append(.init(name: name, reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        return result
    }

    static func sharexTypes(_ object: [String: Any]) -> Set<String> {
        let raw = (value(object, "DestinationType") as? String ?? "")
        return Set(raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty })
    }

    static func sharexName(_ object: [String: Any]) -> String {
        if let name = value(object, "Name") as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        let url = value(object, "RequestURL") as? String ?? ""
        return URL(string: url)?.host() ?? String(localized: "Custom uploader")
    }

    /// One ShareX file uploader (docs/custom-uploaders.md, "ShareX .sxcu").
    static func sharex(_ object: [String: Any]) throws -> Uploader {
        let version = value(object, "Version") as? String ?? ""
        if version.isEmpty || compareVersions(version, "12.3.1") <= 0 || value(object, "RegexList") != nil
            || (value(object, "ResponseType") as? String).map({ !["", "text"].contains($0.lowercased()) }) == true {
            throw Failure.refused(String(localized: "This uploader was made for an old ShareX version. Open it in ShareX 13 or later and export it again."))
        }
        let legacy = compareVersions(version, "13.7.1") <= 0
        func field(_ key: String) -> String? {
            guard let raw = value(object, key) as? String else { return nil }
            return legacy ? migrateDollarSyntax(raw) : raw
        }
        func fields(_ key: String) throws -> [(String, String)] {
            guard let raw = value(object, key) else { return [] }
            guard let dictionary = raw as? [String: Any] else { throw Failure.refused(String(localized: "This ShareX file can\u{2019}t be read.")) }
            return dictionary.sorted { $0.key < $1.key }.map { key, value in
                let text: String
                switch value {
                case let string as String: text = string
                case let number as NSNumber: text = CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
                default: text = ""
                }
                return (key, legacy ? migrateDollarSyntax(text) : text)
            }
        }

        let method = (value(object, "RequestMethod") as? String ?? value(object, "RequestType") as? String ?? "POST").uppercased()
        guard HTTPUploader.methods.contains(method) else {
            throw Failure.refused(String(localized: "Aktar sends files with POST, PUT or PATCH; this uploader uses \(method)."))
        }
        let body: HTTPUploader.Body
        switch (value(object, "Body") as? String ?? "MultipartFormData").lowercased() {
        case "multipartformdata": body = .multipart
        case "binary": body = .binary
        default: throw Failure.refused(String(localized: "This uploader doesn\u{2019}t send the file as a form or as the raw body, so it can\u{2019}t upload files."))
        }
        guard var endpoint = field("RequestURL")?.trimmingCharacters(in: .whitespacesAndNewlines), !endpoint.isEmpty else {
            throw ShareXImportError.missingRequestURL
        }

        var extractor = SecretExtractor()
        var basicToken: String?
        // Request values: {filename} is kept, a few others become ours, the
        // rest refuse the import.
        func request(_ raw: String, name: String, at location: ShareXImport.SecretLocation?) throws -> String {
            // {base64:user:password} in an Authorization header.
            if let location, case .header = location, let basic = try basicAuth(raw) {
                if let basicToken, basicToken != basic { throw ShareXImportError.multipleSecrets }
                basicToken = basic
                return "Basic {basic}"
            }
            let plain = try requestText(raw)
            guard let location else { return plain }
            return try extractor.take(plain, name: name, at: location)
        }

        // The query of the request URL becomes parameters, as ShareX does.
        var query: [HTTPUploader.Field] = []
        if var components = URLComponents(string: try requestText(endpoint)) {
            for item in components.queryItems ?? [] {
                query.append(.init(name: item.name, value: try request(item.value ?? "", name: item.name, at: .query(item.name))))
            }
            components.query = nil
            endpoint = components.string ?? endpoint
        } else {
            endpoint = try requestText(endpoint)
        }
        for (name, raw) in try fields("Parameters") {
            query.append(.init(name: name, value: try request(raw, name: name, at: .query(name))))
        }
        var uploader = HTTPUploader()
        uploader.source = .sharex
        uploader.method = method
        uploader.body = body
        uploader.query = query
        uploader.headers = try fields("Headers").map { .init(name: $0.0, value: try request($0.1, name: $0.0, at: .header($0.0))) }
        if body == .multipart {
            uploader.formFields = try fields("Arguments").map { .init(name: $0.0, value: try request($0.1, name: $0.0, at: .body($0.0))) }
            guard let file = field("FileFormName"), !file.isEmpty else {
                throw Failure.refused(String(localized: "This uploader has no file form field (FileFormName)."))
            }
            uploader.fileField = try requestText(file)
        }
        if basicToken != nil, extractor.token != nil { throw ShareXImportError.multipleSecrets }
        uploader.url = field("URL") ?? ""
        uploader.thumbnailURL = field("ThumbnailURL").flatMap { $0.isEmpty ? nil : $0 }
        uploader.deletionURL = field("DeletionURL").flatMap { $0.isEmpty ? nil : $0 }
        uploader.errorMessage = field("ErrorMessage").flatMap { $0.isEmpty ? nil : $0 }
        // ShareX opens the deletion link in the browser.
        uploader.deleteMethod = "GET"
        if let problem = uploader.problem() { throw Failure.refused(problem.localizedDescription) }
        if let problem = uploader.endpointProblem(endpoint) { throw Failure.refused(problem) }
        return Uploader(
            name: "ShareX: " + sharexName(object),
            endpoint: endpoint,
            uploader: uploader,
            token: basicToken ?? extractor.token ?? "",
            secretLocations: basicToken != nil ? uploader.headers.filter { $0.value == "Basic {basic}" }.map { .header($0.name) } : extractor.locations
        )
    }

    /// A ShareX request value as Aktar's: ShareX's escapes resolved,
    /// `{filename}` kept, `{input}` (text uploads) dropped, anything else
    /// refused by name.
    static func requestText(_ raw: String) throws -> String {
        let nodes: [UploaderTemplate.Node]
        do {
            nodes = try UploaderTemplate.parse(raw, allowed: ["filename", "input"])
        } catch UploaderTemplate.ParseError.unknownFunction(let name) {
            throw Failure.refused(String(localized: "This uploader uses {\(name)}, which asks or picks something on each upload. Aktar uploads without asking."))
        }
        var out = ""
        for node in nodes {
            switch node {
            case .text(let text): out += text
            case .call(let name, _): if name == "filename" { out += "{filename}" }
            }
        }
        return out
    }

    /// `Basic {base64:user:password}` (or the whole value as the base64
    /// call): the `user:password` inside, or nil.
    static func basicAuth(_ raw: String) throws -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        var rest = Substring(trimmed)
        if rest.lowercased().hasPrefix("basic ") { rest = rest.dropFirst(6) }
        guard rest.lowercased().hasPrefix("{base64:"), rest.hasSuffix("}") else { return nil }
        let nodes = try UploaderTemplate.parse(String(rest), allowed: ["base64"])
        guard nodes.count == 1, case .call(_, let args) = nodes[0], args.count == 1,
              args[0].allSatisfy({ if case .text = $0 { true } else { false } }) else { return nil }
        return args[0].map { if case .text(let t) = $0 { t } else { "" } }.joined()
    }

    /// ShareX's MigrateOldSyntax (files of 13.7.1 and older): each `$`
    /// alternates `{` and `}`, braces that were text are escaped. `\x`
    /// keeps `x` (ShareX drops it: a bug, see the spec).
    static func migrateDollarSyntax(_ raw: String) -> String {
        guard raw.contains("$") || raw.contains("{") || raw.contains("}") else { return raw }
        var out = ""
        var open = false
        var escaped = false
        for character in raw {
            if escaped {
                out += "{}|\\".contains(character) ? "\\\(character)" : String(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "$" {
                out.append(open ? "}" : "{")
                open.toggle()
            } else if "{}".contains(character) {
                out += "\\\(character)"
            } else if character == "|", !open {
                out += "\\|"
            } else {
                out.append(character)
            }
        }
        return out
    }

    /// -1, 0 or 1, comparing dotted numbers.
    static func compareVersions(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(x.count, y.count) {
            let l = index < x.count ? x[index] : 0
            let r = index < y.count ? y[index] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    // MARK: - ishare

    /// An `.iscu` (docs/custom-uploaders.md, "ishare .iscu").
    static func iscu(_ root: [String: Any]) -> ShareXConfigImport.Result {
        var result = ShareXConfigImport.Result()
        let name = (value(root, "name") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Custom uploader")
        let kind = (value(root, "uploaderType") as? String)?.lowercased()
            ?? (value(root, "s3") != nil ? "s3" : value(root, "webdav") != nil ? "webdav" : value(root, "sftp") != nil ? "sftp" : "custom")
        switch kind {
        case "custom", "http":
            do {
                result.uploaders.append(try ishareHTTP(root, name: name))
            } catch {
                result.skipped.append(.init(name: name, reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        case "s3":
            if let s3 = value(root, "s3") as? [String: Any], let destination = ishareS3(s3, name: name) {
                result.destinations.append(destination)
            } else {
                result.skipped.append(.init(name: name, reason: String(localized: "Its S3 settings are incomplete.")))
            }
        case "webdav":
            if let webdav = value(root, "webdav") as? [String: Any], let destination = ishareWebDAV(webdav, name: name) {
                result.destinations.append(destination)
            } else {
                result.skipped.append(.init(name: name, reason: String(localized: "Its WebDAV settings are incomplete.")))
            }
        case "sftp":
            if let sftp = value(root, "sftp") as? [String: Any], let destination = ishareSFTP(sftp, name: name) {
                result.destinations.append(destination)
            } else {
                result.skipped.append(.init(name: name, reason: String(localized: "Its SFTP settings are incomplete.")))
            }
        default:
            result.skipped.append(.init(name: name, reason: String(localized: "Aktar can\u{2019}t upload to \(kind).")))
        }
        return result
    }

    static func ishareHTTP(_ root: [String: Any], name: String) throws -> Uploader {
        guard let endpoint = (value(root, "requestURL") as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !endpoint.isEmpty else {
            throw ShareXImportError.missingRequestURL
        }
        var extractor = SecretExtractor()
        var uploader = HTTPUploader()
        uploader.source = .ishare
        uploader.method = (value(root, "requestMethod") as? String ?? "POST").uppercased()
        guard HTTPUploader.methods.contains(uploader.method) else {
            throw Failure.refused(String(localized: "Aktar sends files with POST, PUT or PATCH; this uploader uses \(uploader.method)."))
        }
        switch (value(root, "requestBodyType") as? String ?? "multipartformdata").lowercased() {
        case "multipartformdata", "multipart", "multipart/form-data", "formdata": uploader.body = .multipart
        case "binary", "raw": uploader.body = .binary
        default: throw Failure.refused(String(localized: "This uploader doesn\u{2019}t send the file as a form or as the raw body, so it can\u{2019}t upload files."))
        }
        // ishare sends header values as written, so braces in them are text.
        let headers = (value(root, "headers") as? [String: Any] ?? [:]).sorted { $0.key < $1.key }
        uploader.headers = try headers.map { key, raw in
            .init(name: key, value: try extractor.take("\(raw)", name: key, at: .header(key)))
        }
        // ishare's servers see the name this way too.
        if !uploader.headers.contains(where: { $0.name.lowercased() == "x-file-name" }) {
            uploader.headers.append(.init(name: "x-file-name", value: "{filename}"))
        }
        let form = (value(root, "formData") as? [String: Any] ?? [:]).sorted { $0.key < $1.key }
        uploader.formFields = try form.map { key, raw in
            .init(name: key, value: try extractor.take("\(raw)", name: key, at: .body(key)))
        }
        uploader.fileField = (value(root, "fileFormName") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "file"
        uploader.url = ishareTemplate(value(root, "responseURL") as? String ?? "")
        uploader.deletionURL = (value(root, "deletionURL") as? String).flatMap { $0.isEmpty ? nil : ishareTemplate($0) }
        uploader.deleteMethod = (value(root, "deleteRequestType") as? String ?? "GET").uppercased() == "DELETE" ? "DELETE" : "GET"
        var notes: [String] = []
        for key in ["linkRewrite", "autoDeleteAfterDays", "viewCount", "imageOptimization", "linkOptions"] where value(root, key) != nil {
            notes.append(String(localized: "ishare\u{2019}s \(key) setting isn\u{2019}t imported."))
        }
        if let problem = uploader.problem() { throw Failure.refused(problem.localizedDescription) }
        if let problem = uploader.endpointProblem(endpoint) { throw Failure.refused(problem) }
        return Uploader(
            name: "ishare: " + name, endpoint: endpoint, uploader: uploader,
            token: extractor.token ?? "", secretLocations: extractor.locations, notes: notes
        )
    }

    /// ishare's `{{a.b[0]}}` as `{json:a.b[0]}`, `{{response}}` and
    /// `{{body}}` as `{response}`; the text around is escaped.
    static func ishareTemplate(_ raw: String) -> String {
        var out = ""
        var rest = Substring(raw)
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            out += UploaderTemplate.escape(String(rest[..<open.lowerBound]))
            let path = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            out += ["response", "body"].contains(path.lowercased()) ? "{response}" : "{json:\(UploaderTemplate.escape(path))}"
            rest = rest[close.upperBound...]
        }
        return out + UploaderTemplate.escape(String(rest))
    }

    static func ishareS3(_ s3: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        let endpoint = (value(s3, "endpoint") as? String ?? "").trimmingCharacters(in: .whitespaces)
        let bucket = value(s3, "bucket") as? String ?? ""
        let keyID = value(s3, "accessKeyId") as? String ?? ""
        guard !endpoint.isEmpty, !bucket.isEmpty, !keyID.isEmpty else { return nil }
        let host = URLComponents(string: endpoint.contains("://") ? endpoint : "https://" + endpoint)?.host?.lowercased() ?? ""
        let preset = ShareXConfigImport.preset(forHost: host)
        var notes: [String] = []
        var publicBase = ""
        if let base = ishareBase(value(s3, "publicURL"), placeholder: "key") {
            publicBase = base
        } else {
            notes.append(String(localized: "Enter the web address files are served from."))
        }
        let (template, dropped) = picTemplate(value(s3, "keyTemplate") as? String ?? "", style: .ishare)
        if let dropped { notes.append(String(localized: "The file name template uses \(dropped), so Aktar\u{2019}s default is used.")) }
        let secret = value(s3, "secretAccessKey") as? String ?? ""
        return ShareXConfigImport.Destination(
            kind: .s3, name: "ishare: " + name, preset: preset, accountID: nil, endpoint: endpoint.contains("://") ? endpoint : "https://" + endpoint,
            region: (value(s3, "region") as? String).flatMap { $0.isEmpty ? nil : $0 } ?? preset.defaultRegion, bucket: bucket,
            publicBaseURL: publicBase, objectPathTemplate: template, forcePathStyle: value(s3, "pathStyle") as? Bool ?? false,
            accessKeyID: keyID, secretKey: secret.isEmpty ? nil : secret, secretIsEncrypted: false, notes: notes
        )
    }

    /// `https://files.example.com/{{key}}` as `https://files.example.com`;
    /// nil when the placeholder isn't at the end or there's another one.
    static func ishareBase(_ raw: Any?, placeholder: String) -> String? {
        guard let url = (raw as? String)?.trimmingCharacters(in: .whitespaces), !url.isEmpty else { return nil }
        let suffix = "{{\(placeholder)}}"
        guard url.lowercased().hasSuffix(suffix) else { return nil }
        var base = String(url.dropLast(suffix.count))
        while base.hasSuffix("/") { base.removeLast() }
        return base.contains("{{") || base.isEmpty ? nil : base
    }

    /// ishare's WebDAV uploader (its WebDAVConfiguration: url, username,
    /// password, authentication, pathTemplate, publicURL with {{path}}).
    static func ishareWebDAV(_ webdav: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        let url = (value(webdav, "url") as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !url.isEmpty else { return nil }
        var notes: [String] = []
        if (value(webdav, "authentication") as? String)?.lowercased() == "digest" {
            notes.append(String(localized: "It uses digest authentication; Aktar signs in with basic authentication."))
        }
        let base = ishareBase(value(webdav, "publicURL"), placeholder: "path")
        if base == nil { notes.append(String(localized: "Enter the web address files are served from.")) }
        let (template, dropped) = picTemplate(value(webdav, "pathTemplate") as? String ?? "{{date}}/{{filename}}", style: .ishare)
        if let dropped { notes.append(String(localized: "The file name template uses \(dropped), so Aktar\u{2019}s default is used.")) }
        let password = value(webdav, "password") as? String ?? ""
        return ShareXConfigImport.Destination(
            kind: .webdav, name: "ishare: " + name, preset: .webdav, accountID: nil, endpoint: url, region: "", bucket: "",
            publicBaseURL: base ?? "", objectPathTemplate: template, forcePathStyle: false,
            accessKeyID: value(webdav, "username") as? String ?? "", secretKey: password.isEmpty ? nil : password,
            secretIsEncrypted: false, notes: notes
        )
    }

    /// ishare's SFTP uploader (its SFTPConfiguration: host, which may be an
    /// sftp:// URL, port, username, password or privateKey (the key itself),
    /// passphrase, directory, pathTemplate, publicURL with {{path}}).
    static func ishareSFTP(_ sftp: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        var host = (value(sftp, "host") as? String ?? "").trimmingCharacters(in: .whitespaces)
        var port = (value(sftp, "port") as? Int) ?? 22
        var user = value(sftp, "username") as? String ?? ""
        var directory = value(sftp, "directory") as? String ?? ""
        if host.lowercased().hasPrefix("sftp://"), let components = URLComponents(string: host) {
            host = components.host ?? ""
            if let p = components.port { port = p }
            if user.isEmpty { user = components.user ?? "" }
            if directory.isEmpty, components.path.count > 1 { directory = components.path }
        }
        guard !host.isEmpty, !user.isEmpty else { return nil }
        var notes: [String] = []
        if value(sftp, "hostKeyFingerprint") is String {
            notes.append(String(localized: "The server\u{2019}s key is checked the first time Aktar connects, not against the file\u{2019}s fingerprint."))
        }
        let base = ishareBase(value(sftp, "publicURL"), placeholder: "path")
        if base == nil { notes.append(String(localized: "Enter the web address files are served from.")) }
        let (template, dropped) = picTemplate(value(sftp, "pathTemplate") as? String ?? "{{date}}/{{filename}}", style: .ishare)
        if let dropped { notes.append(String(localized: "The file name template uses \(dropped), so Aktar\u{2019}s default is used.")) }
        let key = (value(sftp, "privateKey") as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let password = value(sftp, "password") as? String ?? ""
        let passphrase = value(sftp, "passphrase") as? String ?? ""
        let server = port == 22 ? host : (host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)")
        return ShareXConfigImport.Destination(
            kind: .sftp, name: "ishare: " + name, preset: .sftp, accountID: nil, endpoint: server, region: "", bucket: directory,
            publicBaseURL: base ?? "", objectPathTemplate: template, forcePathStyle: false,
            accessKeyID: user, secretKey: key.isEmpty ? (password.isEmpty ? nil : password) : key + "\n",
            secretIsEncrypted: false, notes: notes,
            keyPassphrase: key.isEmpty || passphrase.isEmpty ? nil : passphrase
        )
    }

    // MARK: - PicGo / PicList

    /// `data.json` of PicGo or PicList (docs/custom-uploaders.md, "PicGo /
    /// PicList").
    static func picgo(_ root: [String: Any]) -> ShareXConfigImport.Result {
        var result = ShareXConfigImport.Result()
        var configs: [(type: String, name: String, fields: [String: Any])] = []
        if let uploaders = root["uploader"] as? [String: Any] {
            for (type, value) in uploaders.sorted(by: { $0.key < $1.key }) {
                for item in (value as? [String: Any])?["configList"] as? [Any] ?? [] {
                    guard let fields = item as? [String: Any] else { continue }
                    let name = fields["_configName"] as? String ?? "Default"
                    configs.append((type, name, fields))
                }
            }
        }
        if configs.isEmpty, let picBed = root["picBed"] as? [String: Any] {
            let current = picBed["uploader"] as? String ?? picBed["current"] as? String ?? ""
            if let fields = picBed[current] as? [String: Any] { configs.append((current, "Default", fields)) }
        }
        for (type, configName, fields) in configs {
            let name = "\(type): \(configName)"
            switch type {
            case "aws-s3-plist", "aws-s3":
                if let destination = picS3(fields, name: "PicList: " + configName) {
                    result.destinations.append(destination)
                } else {
                    result.skipped.append(.init(name: name, reason: String(localized: "Its S3 settings are incomplete.")))
                }
            case "webdavplist":
                if let destination = picWebDAV(fields, name: "PicList: " + configName) { result.destinations.append(destination) }
                else { result.skipped.append(.init(name: name, reason: String(localized: "Its WebDAV settings are incomplete."))) }
            case "sftpplist":
                if let destination = picSFTP(fields, name: "PicList: " + configName) { result.destinations.append(destination) }
                else { result.skipped.append(.init(name: name, reason: String(localized: "Its SFTP settings are incomplete."))) }
            case "advancedplist":
                do { result.uploaders.append(try picAdvanced(fields, name: "PicList: " + configName)) }
                catch { result.skipped.append(.init(name: name, reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)) }
            case "github":
                if let destination = picGitHub(fields, name: "PicGo: " + configName) { result.destinations.append(destination) }
                else { result.skipped.append(.init(name: name, reason: String(localized: "Its GitHub settings are incomplete."))) }
            case "imgur":
                if let uploader = picImgur(fields, name: "PicGo: " + configName) { result.uploaders.append(uploader) }
                else { result.skipped.append(.init(name: name, reason: String(localized: "Its Imgur settings are incomplete."))) }
            case "local":
                if let destination = picLocal(fields, name: "PicList: " + configName) { result.destinations.append(destination) }
                else { result.skipped.append(.init(name: name, reason: String(localized: "Its folder settings are incomplete."))) }
            default:
                result.skipped.append(.init(name: name, reason: String(localized: "Aktar can\u{2019}t upload to \(type). For Tencent COS, Aliyun OSS or Qiniu, add it as Other S3-Compatible.")))
            }
        }
        if let format = ((root["buildIn"] as? [String: Any])?["rename"] as? [String: Any])?["format"] as? String,
           ((root["buildIn"] as? [String: Any])?["rename"] as? [String: Any])?["enable"] as? Bool == true {
            let (template, dropped) = picTemplate(format, style: .piclist)
            for index in result.destinations.indices {
                result.destinations[index].objectPathTemplate = joinPath(prefixOf: result.destinations[index].objectPathTemplate, template)
                if let dropped { result.destinations[index].notes.append(String(localized: "The file name template uses \(dropped), so Aktar\u{2019}s default is used.")) }
            }
        }
        return result
    }

    static func picS3(_ fields: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        let endpoint = (fields["endpoint"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let bucket = fields["bucketName"] as? String ?? ""
        let keyID = fields["accessKeyID"] as? String ?? ""
        guard !bucket.isEmpty, !keyID.isEmpty else { return nil }
        let region = (fields["region"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "us-east-1"
        let fullEndpoint = endpoint.isEmpty ? "https://s3.\(region).amazonaws.com" : endpoint.contains("://") ? endpoint : "https://" + endpoint
        let host = URLComponents(string: fullEndpoint)?.host?.lowercased() ?? ""
        let preset = ShareXConfigImport.preset(forHost: host)
        let pathStyle = fields["pathStyleAccess"] as? Bool ?? false
        var notes: [String] = []
        var base = (fields["urlPrefix"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        if base.isEmpty {
            notes.append(String(localized: "Enter the web address files are served from."))
        } else if pathStyle, fields["disableBucketPrefixToURL"] as? Bool != true {
            base += "/" + bucket
        }
        let secret = fields["secretAccessKey"] as? String ?? ""
        return ShareXConfigImport.Destination(
            kind: .s3, name: name, preset: preset, accountID: nil, endpoint: fullEndpoint,
            region: preset == .cloudflareR2 ? "auto" : region, bucket: bucket, publicBaseURL: base,
            objectPathTemplate: joinPath(prefix: fields["uploadPath"] as? String ?? "", "{filename}.{ext}"),
            forcePathStyle: pathStyle, accessKeyID: keyID, secretKey: secret.isEmpty ? nil : secret, secretIsEncrypted: false, notes: notes
        )
    }

    static func picWebDAV(_ fields: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        var host = (fields["host"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let user = fields["username"] as? String ?? ""
        guard !host.isEmpty, !user.isEmpty else { return nil }
        if !host.contains("://") { host = (fields["sslEnabled"] as? Bool == false ? "http://" : "https://") + host }
        while host.hasSuffix("/") { host.removeLast() }
        var path = (fields["path"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if !path.isEmpty { path = "/" + path }
        let password = fields["password"] as? String ?? ""
        var notes: [String] = []
        let base = (fields["customUrl"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if base.isEmpty { notes.append(String(localized: "Enter the web address files are served from.")) }
        return ShareXConfigImport.Destination(
            kind: .webdav, name: name, preset: .webdav, accountID: nil, endpoint: host + path, region: "", bucket: "",
            publicBaseURL: base, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false,
            accessKeyID: user, secretKey: password.isEmpty ? nil : password, secretIsEncrypted: false, notes: notes
        )
    }

    static func picSFTP(_ fields: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        let host = (fields["host"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let user = fields["username"] as? String ?? ""
        guard !host.isEmpty, !user.isEmpty else { return nil }
        let port = (fields["port"] as? Int) ?? Int(fields["port"] as? String ?? "") ?? 22
        let server = port == 22 ? host : (host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)")
        var notes: [String] = []
        let base = (fields["customUrl"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if base.isEmpty { notes.append(String(localized: "Enter the web address files are served from.")) }
        let keyPath = (fields["privateKey"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let password = fields["password"] as? String ?? ""
        let passphrase = fields["passphrase"] as? String ?? ""
        return ShareXConfigImport.Destination(
            kind: .sftp, name: name, preset: .sftp, accountID: nil, endpoint: server, region: "",
            bucket: (fields["uploadPath"] as? String ?? "").trimmingCharacters(in: .whitespaces),
            publicBaseURL: base, objectPathTemplate: "{filename}.{ext}", forcePathStyle: false,
            accessKeyID: user, secretKey: keyPath.isEmpty ? (password.isEmpty ? nil : password) : nil, secretIsEncrypted: false, notes: notes,
            keyFile: keyPath.isEmpty ? nil : keyPath, keyPassphrase: passphrase.isEmpty ? nil : passphrase
        )
    }

    /// PicGo's `github`: `repo` (owner/repo), `branch`, `token`, `path` as
    /// the template's folder, `customUrl` as a custom Public Base URL, else
    /// jsDelivr.
    static func picGitHub(_ fields: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        guard let repo = GitHubLinks.normalizedRepository(fields["repo"] as? String ?? "") else { return nil }
        let branch = (fields["branch"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) } ?? "main"
        let token = (fields["token"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        var base = (fields["customUrl"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        if base.isEmpty { base = GitHubLinks.jsDelivr.baseURL(repository: repo, branch: branch) ?? "" }
        return github(repo: repo, branch: branch, token: token, base: base, template: joinPath(prefix: fields["path"] as? String ?? "", "{filename}.{ext}"), name: name, notes: [])
    }

    static func github(repo: String, branch: String, token: String, base: String, template: String, name: String, notes: [String]) -> ShareXConfigImport.Destination {
        var destination = ShareXConfigImport.Destination(
            kind: .github, name: name, preset: .github, accountID: nil, endpoint: GitHubLinks.apiBase, region: "",
            bucket: repo, publicBaseURL: base, objectPathTemplate: template, forcePathStyle: false,
            accessKeyID: "", secretKey: token.isEmpty ? nil : token, secretIsEncrypted: false, notes: notes
        )
        destination.githubBranch = branch
        return destination
    }

    /// PicGo's `imgur`: its `clientId`; a `proxy` isn't imported.
    static func picImgur(_ fields: [String: Any], name: String) -> Uploader? {
        guard let provider = UploadProviders.imgur else { return nil }
        let clientID = (fields["clientId"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        var notes: [String] = []
        if let proxy = fields["proxy"] as? String, !proxy.trimmingCharacters(in: .whitespaces).isEmpty {
            notes.append(String(localized: "The proxy (\(proxy)) isn\u{2019}t imported."))
        }
        if clientID.isEmpty { notes.append(String(localized: "Enter your Imgur Client ID.")) }
        return .provider(provider, name: name, token: clientID, notes: notes)
    }

    /// PicList's `local`: the folder (`path`), with links from its URL
    /// prefix (`customUrl`, or `webPath` in some versions). The folder is
    /// chosen again on this Mac.
    static func picLocal(_ fields: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        let path = (fields["path"] as? String ?? fields["localPath"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        var base = (fields["customUrl"] as? String ?? fields["webPath"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        while base.hasSuffix("/") { base.removeLast() }
        if !base.isEmpty, !base.contains("://") { base = "https://" + base }
        return ShareXConfigImport.Destination(
            kind: .local, name: name, preset: .localFolder, accountID: nil, endpoint: path, region: "", bucket: "",
            publicBaseURL: PublicURLResolver.isValidBaseURL(base) ? base : "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false,
            accessKeyID: "", secretKey: "", secretIsEncrypted: false,
            notes: [String(localized: "PicList copied files to \(path). Choose the folder on this Mac.")]
        )
    }

    static func picAdvanced(_ fields: [String: Any], name: String) throws -> Uploader {
        guard let endpoint = (fields["endpoint"] as? String)?.trimmingCharacters(in: .whitespaces), !endpoint.isEmpty else {
            throw ShareXImportError.missingRequestURL
        }
        var extractor = SecretExtractor()
        var uploader = HTTPUploader()
        uploader.source = .picgo
        uploader.method = (fields["method"] as? String ?? "POST").uppercased()
        guard HTTPUploader.methods.contains(uploader.method) else {
            throw Failure.refused(String(localized: "Aktar sends files with POST, PUT or PATCH; this uploader uses \(uploader.method)."))
        }
        uploader.fileField = (fields["formDataKey"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "file"
        func pairs(_ raw: Any?) -> [(String, String)] {
            var object = raw as? [String: Any]
            if object == nil, let text = raw as? String, let data = text.data(using: .utf8) {
                object = (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
            }
            return (object ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, "\($0.value)") }
        }
        uploader.headers = try pairs(fields["headers"]).map { .init(name: $0.0, value: try extractor.take($0.1, name: $0.0, at: .header($0.0))) }
        uploader.formFields = try pairs(fields["body"]).map { .init(name: $0.0, value: try extractor.take($0.1, name: $0.0, at: .body($0.0))) }
        let path = (fields["resDataPath"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let prefix = UploaderTemplate.escape((fields["customPrefix"] as? String ?? "").trimmingCharacters(in: .whitespaces))
        uploader.url = path.isEmpty ? prefix + "{response}" : prefix + "{json:\(UploaderTemplate.escape(path))}"
        if let problem = uploader.problem() { throw Failure.refused(problem.localizedDescription) }
        if let problem = uploader.endpointProblem(endpoint) { throw Failure.refused(problem) }
        return Uploader(name: name, endpoint: endpoint, uploader: uploader, token: extractor.token ?? "", secretLocations: extractor.locations)
    }

    // MARK: - uPic

    /// `uPic_hosts.json`: an array of JSON strings, each a host whose
    /// `data` is a JSON string again (docs/custom-uploaders.md, "uPic").
    static func upic(_ hosts: [String]) throws -> ShareXConfigImport.Result {
        var result = ShareXConfigImport.Result()
        var readAny = false
        for raw in hosts {
            guard let host = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { continue }
            readAny = true
            let name = (host["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "uPic"
            let type: String = {
                if let number = host["type"] as? Int { return number == -1 ? "custom" : number == 9 ? "s3" : "#\(number)" }
                return (host["type"] as? String ?? "").lowercased()
            }()
            var data: [String: Any] = [:]
            if let text = host["data"] as? String, let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                data = object
            } else if let object = host["data"] as? [String: Any] {
                data = object
            }
            switch type {
            case "custom":
                do { result.uploaders.append(try upicCustom(data, name: "uPic: " + name)) }
                catch { result.skipped.append(.init(name: name, reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)) }
            case "s3":
                if let destination = upicS3(data, name: "uPic: " + name) { result.destinations.append(destination) }
                else { result.skipped.append(.init(name: name, reason: String(localized: "Its S3 settings are incomplete."))) }
            case "github":
                if let destination = upicGitHub(data, name: "uPic: " + name) { result.destinations.append(destination) }
                else { result.skipped.append(.init(name: name, reason: String(localized: "Its GitHub settings are incomplete."))) }
            case "imgur":
                if let provider = UploadProviders.imgur {
                    let clientID = (data["clientId"] as? String ?? data["clientID"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                    result.uploaders.append(.provider(provider, name: "uPic: " + name, token: clientID, notes: clientID.isEmpty ? [String(localized: "Enter your Imgur Client ID.")] : []))
                }
            default:
                result.skipped.append(.init(name: name, reason: String(localized: "Aktar can\u{2019}t upload to \(type).")))
            }
        }
        guard readAny else { throw Failure.unknownFile }
        return result
    }

    static func upicKeyValues(_ raw: Any?) -> [(String, String)] {
        guard let text = raw as? String, let data = text.data(using: .utf8),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return array.compactMap { item in
            guard let key = item["key"] as? String, !key.isEmpty else { return nil }
            return (key, "\(item["value"] ?? "")")
        }
    }

    static func upicCustom(_ data: [String: Any], name: String) throws -> Uploader {
        guard let endpoint = (data["url"] as? String)?.trimmingCharacters(in: .whitespaces), !endpoint.isEmpty else {
            throw ShareXImportError.missingRequestURL
        }
        var headers = upicKeyValues(data["headers"])
        // uPic sends a form only when a Content-Type header says so.
        let contentType = headers.first { $0.0.lowercased() == "content-type" }?.1.lowercased() ?? ""
        guard contentType.contains("form-data") || contentType.contains("x-www-form-urlencoded") else {
            throw Failure.refused(String(localized: "This uploader sends the file as base64 inside JSON, which Aktar doesn\u{2019}t do."))
        }
        headers.removeAll { $0.0.lowercased() == "content-type" }
        var extractor = SecretExtractor()
        var uploader = HTTPUploader()
        uploader.source = .upic
        uploader.method = (data["method"] as? String ?? "POST").uppercased()
        guard HTTPUploader.methods.contains(uploader.method) else {
            throw Failure.refused(String(localized: "Aktar sends files with POST, PUT or PATCH; this uploader uses \(uploader.method)."))
        }
        uploader.fileField = (data["field"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "file"
        uploader.headers = try headers.map { .init(name: $0.0, value: try extractor.take(upicTokens($0.1), name: $0.0, at: .header($0.0))) }
        uploader.formFields = try upicKeyValues(data["bodys"]).map { .init(name: $0.0, value: try extractor.take(upicTokens($0.1), name: $0.0, at: .body($0.0))) }
        // resultPath: ["data","url"], single quotes allowed.
        var path: [String] = []
        if let text = (data["resultPath"] as? String)?.replacingOccurrences(of: "'", with: "\""),
           let array = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any] {
            path = array.map { "\($0)" }
        }
        let jsonPath = path.map { Int($0) != nil ? "[\($0)]" : "." + $0 }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let value = jsonPath.isEmpty ? "{response}" : "{json:\(UploaderTemplate.escape(jsonPath))}"
        let domain = (data["domain"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let suffix = UploaderTemplate.escape(data["suffix"] as? String ?? "")
        uploader.url = (domain.isEmpty ? "" : UploaderTemplate.escape(domain.hasSuffix("/") ? domain : domain + "/")) + value + suffix
        if let problem = uploader.problem() { throw Failure.refused(problem.localizedDescription) }
        if let problem = uploader.endpointProblem(endpoint) { throw Failure.refused(problem) }
        return Uploader(name: name, endpoint: endpoint, uploader: uploader, token: extractor.token ?? "", secretLocations: extractor.locations)
    }

    /// uPic's `{filename}` and `{suffix}` in request values.
    static func upicTokens(_ raw: String) -> String {
        raw.replacingOccurrences(of: "{.suffix}", with: ".{ext}").replacingOccurrences(of: "{suffix}", with: "{ext}")
    }

    /// uPic's `github`: `owner`, `repo`, `branch`, `token`, `saveKeyPath`
    /// as for S3, and its domain choice (CDN, raw or a custom `domain`) as
    /// the link style.
    static func upicGitHub(_ data: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        let owner = (data["owner"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let repoName = (data["repo"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard let repo = GitHubLinks.normalizedRepository(repoName.contains("/") ? repoName : owner + "/" + repoName) else { return nil }
        let branch = (data["branch"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? "main"
        let token = (data["token"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        var domain = (data["domain"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        while domain.hasSuffix("/") { domain.removeLast() }
        if !domain.isEmpty, !domain.contains("://") { domain = "https://" + domain }
        let style: GitHubLinks = {
            switch data["domainType"] {
            case let text as String:
                switch text.lowercased() {
                case "raw": return .raw
                case "custom", "domain": return .custom
                default: return .jsDelivr
                }
            case let number as Int: return number == 1 ? .raw : number == 2 ? .custom : .jsDelivr
            default: return domain.isEmpty ? .jsDelivr : .custom
            }
        }()
        var notes: [String] = []
        let base = style == .custom ? domain : style.baseURL(repository: repo, branch: branch) ?? ""
        if base.isEmpty { notes.append(String(localized: "Enter the web address files are served from.")) }
        let (template, dropped) = picTemplate(data["saveKeyPath"] as? String ?? "", style: .upic)
        if let dropped { notes.append(String(localized: "The file name template uses \(dropped), so Aktar\u{2019}s default is used.")) }
        return github(repo: repo, branch: branch, token: token, base: base, template: template, name: name, notes: notes)
    }

    static func upicS3(_ data: [String: Any], name: String) -> ShareXConfigImport.Destination? {
        let bucket = data["bucket"] as? String ?? ""
        let keyID = data["accessKey"] as? String ?? ""
        guard !bucket.isEmpty, !keyID.isEmpty else { return nil }
        let region = (data["region"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "us-east-1"
        var endpoint = (data["endpoint"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if endpoint.isEmpty { endpoint = "https://s3.\(region).amazonaws.com" }
        if !endpoint.contains("://") { endpoint = "https://" + endpoint }
        while endpoint.hasSuffix("/") { endpoint.removeLast() }
        let host = URLComponents(string: endpoint)?.host?.lowercased() ?? ""
        let preset = ShareXConfigImport.preset(forHost: host)
        var base = (data["domain"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        if base.isEmpty, data["customize"] as? Bool == true { base = endpoint + "/" + bucket }
        var notes: [String] = []
        if base.isEmpty { notes.append(String(localized: "Enter the web address files are served from.")) }
        if !base.isEmpty, !base.contains("://") { base = "https://" + base }
        let (template, dropped) = picTemplate(data["saveKeyPath"] as? String ?? "", style: .upic)
        if let dropped { notes.append(String(localized: "The file name template uses \(dropped), so Aktar\u{2019}s default is used.")) }
        let secret = data["secretKey"] as? String ?? ""
        return ShareXConfigImport.Destination(
            kind: .s3, name: name, preset: preset, accountID: nil, endpoint: endpoint,
            region: preset == .cloudflareR2 ? "auto" : region, bucket: bucket, publicBaseURL: base,
            objectPathTemplate: template, forcePathStyle: data["customize"] as? Bool ?? false,
            accessKeyID: keyID, secretKey: secret.isEmpty ? nil : secret, secretIsEncrypted: false, notes: notes
        )
    }

    // MARK: - Path templates

    enum TemplateStyle { case ishare, piclist, upic }

    /// Another app's file name template in Aktar's tokens, and the first
    /// token Aktar has no match for (then the default is used).
    static func picTemplate(_ raw: String, style: TemplateStyle) -> (String, String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return ("{filename}.{ext}", nil) }
        let map: [String: String]
        let pattern: String
        switch style {
        case .ishare:
            pattern = #"\{\{\s*([A-Za-z]+)\s*\}\}"#
            // ishare's {{filename}} has the extension, {{name}} doesn't
            // (its S3KeyTemplate); {{date}} is yyyy/MM/dd.
            map = ["uuid": "{uuid}", "ext": "{ext}", "filename": "{filename}.{ext}", "name": "{filename}",
                   "date": "{year}/{month}/{day}", "year": "{year}", "month": "{month}", "day": "{day}", "random": "{random}"]
        case .piclist:
            pattern = #"\{([A-Za-z0-9-]+)\}"#
            map = ["y": "{year}", "Y": "{year}", "m": "{month}", "d": "{day}", "filename": "{filename}", "uuid": "{uuid}", "sha256": "{sha256}", "md5": "{md5}"]
        case .upic:
            pattern = #"\{(\.?[A-Za-z_]+)\}"#
            map = ["year": "{year}", "month": "{month}", "day": "{day}", "filename": "{filename}", "random": "{random}", ".suffix": ".{ext}", "suffix": "{ext}"]
        }
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (DestinationConfig.defaultObjectPathTemplate, raw) }
        var out = ""
        var last = trimmed.startIndex
        for match in regex.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) {
            guard let whole = Range(match.range, in: trimmed), let name = Range(match.range(at: 1), in: trimmed) else { continue }
            out += trimmed[last..<whole.lowerBound]
            var key = String(trimmed[name])
            if style == .ishare { key = key.lowercased() }
            if style == .piclist, key.hasPrefix("str-") { key = "random" }
            let replacement = style == .piclist && key == "random" ? "{random}" : map[key]
            guard let replacement else { return (DestinationConfig.defaultObjectPathTemplate, String(trimmed[whole])) }
            out += replacement
            last = whole.upperBound
        }
        out += trimmed[last...]
        while out.hasPrefix("/") { out.removeFirst() }
        // PicList adds the extension itself; uPic and ishare write it.
        if style == .piclist, !out.contains("{ext}") { out += ".{ext}" }
        if out.contains("{") == false { return (DestinationConfig.defaultObjectPathTemplate, trimmed) }
        return (out, nil)
    }

    static func joinPath(prefix: String, _ template: String) -> String {
        let clean = prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return clean.isEmpty ? template : clean + "/" + template
    }

    /// The folder part of a template joined with another file part.
    static func joinPath(prefixOf template: String, _ file: String) -> String {
        let folder = (template as NSString).deletingLastPathComponent
        return joinPath(prefix: folder, file)
    }

    /// A key of a dictionary, without regard to case.
    static func value(_ object: [String: Any], _ key: String) -> Any? {
        if let exact = object[key] { return exact }
        let lower = key.lowercased()
        return object.first { $0.key.lowercased() == lower }?.value
    }
}
