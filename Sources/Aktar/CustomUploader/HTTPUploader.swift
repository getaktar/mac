import Foundation

/// How a custom uploader sends a file and reads the link back
/// (docs/custom-uploaders.md, "The destination"). Kept in the destination
/// as `httpUploader`; the token is the destination's credential and
/// request values refer to it as `{token}`.
struct HTTPUploader: Codable, Hashable, Sendable {
    enum Body: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
        case multipart
        case binary

        var id: String { rawValue }
    }

    enum Source: String, Codable, Hashable, Sendable {
        case manual, sharex, ishare, picgo, upic
    }

    static let methods = ["POST", "PUT", "PATCH"]
    static let deleteMethods = ["GET", "DELETE", "POST"]

    var method: String = "POST"
    var query: [Field] = []
    var headers: [Field] = []
    var body: Body = .multipart
    var fileField: String = "file"
    var formFields: [Field] = []
    /// The link; empty means the whole answer, as in ShareX.
    var url: String = ""
    var thumbnailURL: String?
    var deletionURL: String?
    var deleteMethod: String = "GET"
    var errorMessage: String?
    var source: Source?
    /// `http://` to a host other than this Mac, chosen with a warning
    /// (docs/custom-uploaders.md, "Security").
    var insecureHTTP: Bool = false

    /// A name and a value, in the order the user (or the imported file)
    /// gave them: some servers read form fields in order.
    struct Field: Codable, Hashable, Sendable, Identifiable {
        var id = UUID()
        var name: String
        var value: String

        init(name: String, value: String) {
            self.name = name
            self.value = value
        }

        // The id is only for lists in the form.
        enum CodingKeys: String, CodingKey { case name, value }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        }

        static func == (a: Field, b: Field) -> Bool { a.name == b.name && a.value == b.value }
        func hash(into hasher: inout Hasher) {
            hasher.combine(name)
            hasher.combine(value)
        }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        method = (try? container.decode(String.self, forKey: .method)).map { $0.uppercased() } ?? "POST"
        query = (try? container.decode([Field].self, forKey: .query)) ?? []
        headers = (try? container.decode([Field].self, forKey: .headers)) ?? []
        body = (try? container.decode(Body.self, forKey: .body)) ?? .multipart
        fileField = (try? container.decode(String.self, forKey: .fileField)) ?? "file"
        formFields = (try? container.decode([Field].self, forKey: .formFields)) ?? []
        url = (try? container.decode(String.self, forKey: .url)) ?? ""
        thumbnailURL = try? container.decodeIfPresent(String.self, forKey: .thumbnailURL)
        deletionURL = try? container.decodeIfPresent(String.self, forKey: .deletionURL)
        deleteMethod = (try? container.decode(String.self, forKey: .deleteMethod)).map { $0.uppercased() } ?? "GET"
        errorMessage = try? container.decodeIfPresent(String.self, forKey: .errorMessage)
        source = try? container.decodeIfPresent(Source.self, forKey: .source)
        insecureHTTP = (try? container.decode(Bool.self, forKey: .insecureHTTP)) ?? false
    }

    // MARK: - Request values

    /// The tokens a request value may hold (docs/custom-uploaders.md,
    /// "Request values"); other braces are text.
    static let requestTokens = ["{token}", "{basic}", "{filename}", "{basename}", "{ext}", "{mime}"]

    struct FileInfo: Sendable {
        var filename: String
        var mime: String
    }

    /// `value` with the request tokens filled in. `encode` percent-encodes
    /// the file name parts (the endpoint and the query).
    static func fill(_ value: String, token: String, file: FileInfo?, encode: Bool = false) -> String {
        guard value.contains("{") else { return value }
        let name = file?.filename ?? ""
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        func e(_ s: String) -> String {
            encode ? (s.addingPercentEncoding(withAllowedCharacters: .urlUnreservedAllowed) ?? s) : s
        }
        var out = ""
        var rest = Substring(value)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let tail = rest[open...]
            if let match = requestTokens.first(where: { tail.lowercased().hasPrefix($0) }) {
                switch match {
                case "{token}": out += token
                case "{basic}": out += Data(token.utf8).base64EncodedString()
                case "{filename}": out += e(name)
                case "{basename}": out += e(base)
                case "{ext}": out += e(ext)
                case "{mime}": out += file?.mime ?? ""
                default: break
                }
                rest = tail.dropFirst(match.count)
            } else {
                out += "{"
                rest = tail.dropFirst()
            }
        }
        out += rest
        return out
    }

    // MARK: - Checks

    /// Why `endpoint` can't be used as the Request URL, or nil.
    func endpointProblem(_ endpoint: String) -> String? {
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: Self.fill(trimmed, token: "", file: FileInfo(filename: "a.png", mime: "image/png"), encode: true)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host() != nil else {
            return String(localized: "Enter the address uploads are sent to, starting with https://.")
        }
        if scheme == "http", !insecureHTTP, !HTTPUploaderBackend.isLocal(url) {
            return String(localized: "This address isn\u{2019}t https. Turn on Allow Insecure HTTP to use it anyway.")
        }
        return nil
    }

    enum Problem: LocalizedError, Equatable {
        case method
        case fileField
        case template(field: String, UploaderTemplate.ParseError)

        var errorDescription: String? {
            switch self {
            case .method: return String(localized: "The method must be POST, PUT or PATCH.")
            case .fileField: return String(localized: "Enter the file field\u{2019}s name.")
            case .template(let field, let error): return "\(field): \(error.localizedDescription)"
            }
        }
    }

    /// What's wrong with the definition, checked when it's saved or
    /// imported so nothing fails for the first time on an upload.
    func problem() -> Problem? {
        guard Self.methods.contains(method) else { return .method }
        if body == .multipart, fileField.trimmingCharacters(in: .whitespaces).isEmpty { return .fileField }
        let templates: [(String, String?)] = [
            (String(localized: "Link"), url),
            (String(localized: "Thumbnail Link"), thumbnailURL),
            (String(localized: "Deletion Link"), deletionURL),
            (String(localized: "Error Message"), errorMessage),
        ]
        for (field, template) in templates {
            guard let template, !template.isEmpty else { continue }
            do { try UploaderTemplate.validate(template) } catch let error as UploaderTemplate.ParseError {
                return .template(field: field, error)
            } catch {}
        }
        return nil
    }
}

extension CharacterSet {
    /// RFC 3986 unreserved characters.
    static let urlUnreservedAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
