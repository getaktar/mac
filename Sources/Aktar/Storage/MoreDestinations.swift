import Foundation

// The settings of the destinations in docs/more-destinations.md that don't
// fit the S3-shaped fields: FTPS's TLS mode, Nextcloud's server and links,
// Immich's links, and what an upload keeps of the server's answer.

/// FTPS: TLS after `AUTH TLS` on the normal port (21), or from the first
/// byte (port 990).
enum FTPSMode: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case explicit
    case implicit

    var id: String { rawValue }
}

/// Immich: the link to an upload opens Immich's share page, or the file.
enum ImmichLinks: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case page
    case original

    var id: String { rawValue }
}

/// A Nextcloud destination (docs/more-destinations.md, "Nextcloud"): files
/// go over WebDAV into `folder`, links come from the OCS share API.
struct NextcloudSettings: Codable, Hashable, Sendable {
    enum Links: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
        /// The share page, `https://host/s/<token>`.
        case page
        /// The share page's `/download`.
        case download
        /// The destination's Public Base URL + key, exactly as WebDAV.
        case publicBaseURL

        var id: String { rawValue }
    }

    static let defaultFolder = "Aktar"

    /// `https://cloud.example.com`, maybe with a path.
    var server: String
    /// From `/ocs/v2.php/cloud/user`; may differ from the login.
    var userId: String
    /// Relative to the user's root.
    var folder: String
    var links: Links

    init(server: String, userId: String, folder: String = NextcloudSettings.defaultFolder, links: Links = .page) {
        self.server = server
        self.userId = userId
        self.folder = folder
        self.links = links
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        server = try container.decode(String.self, forKey: .server)
        userId = (try? container.decode(String.self, forKey: .userId)) ?? ""
        folder = (try? container.decode(String.self, forKey: .folder)) ?? Self.defaultFolder
        links = (try? container.decode(Links.self, forKey: .links)) ?? .page
    }

    /// The server without a trailing slash, `https://` added to a bare host.
    var serverBase: String {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty, !base.contains("://") { base = "https://" + base }
        while base.hasSuffix("/") { base.removeLast() }
        return base
    }

    /// The folder without slashes around it.
    var trimmedFolder: String {
        folder.trimmingCharacters(in: CharacterSet(charactersIn: "/ ").union(.whitespacesAndNewlines))
    }

    /// `<server>/remote.php/dav/files/<userId>`, the user's own root.
    var webDAVRoot: String {
        serverBase + "/remote.php/dav/files/" + WebDAVBackend.encodeKey(userId)
    }

    /// `<server>/remote.php/dav/files/<userId>/<folder>`, the destination's
    /// `endpoint`.
    var webDAVEndpoint: String {
        let folder = trimmedFolder
        return webDAVRoot + (folder.isEmpty ? "" : "/" + WebDAVBackend.encodeKey(folder))
    }

    /// The path the share API takes for `key`: `/<folder>/<key>`.
    func sharePath(for key: String) -> String {
        let folder = trimmedFolder
        return "/" + (folder.isEmpty ? key : folder + "/" + key)
    }
}

/// What an upload keeps of the server's answer, beyond its key and link
/// (docs/more-destinations.md, "Shared changes"). Returned to paired local
/// API clients like `deletionURL`, never put in notifications.
struct UploadRemote: Codable, Hashable, Sendable {
    /// GitHub blob sha, Immich asset id, pCloud file id.
    var id: String?
    /// Nextcloud share id, Immich shared link id, pCloud link id.
    var linkId: String?
    /// Immich: false when the server already had the asset.
    var created: Bool?

    var isEmpty: Bool { id == nil && linkId == nil && created == nil }
}

/// GitHub's link styles (docs/more-destinations.md, "GitHub repository"):
/// the Public Base URL they fill in, and which one a URL is.
enum GitHubLinks: String, CaseIterable, Identifiable, Sendable {
    case jsDelivr
    case raw
    case custom

    var id: String { rawValue }

    static let defaultTemplate = "images/{year}/{month}/{filename}.{ext}"
    static let apiBase = "https://api.github.com"

    /// The Public Base URL for `owner/repo` on `branch`; nil for `custom`.
    func baseURL(repository: String, branch: String) -> String? {
        let repo = GitHubLinks.normalizedRepository(repository) ?? repository
        switch self {
        case .jsDelivr: return "https://cdn.jsdelivr.net/gh/\(repo)@\(branch)"
        case .raw: return "https://raw.githubusercontent.com/\(repo)/\(branch)"
        case .custom: return nil
        }
    }

    /// Which style a Public Base URL is.
    static func style(of baseURL: String) -> GitHubLinks {
        let lower = baseURL.lowercased()
        if lower.contains("cdn.jsdelivr.net/gh/") { return .jsDelivr }
        if lower.contains("raw.githubusercontent.com/") { return .raw }
        return .custom
    }

    /// `owner/repo` from what was typed: `owner/repo`, or a pasted
    /// github.com URL (with `.git`, a branch path or a trailing slash).
    /// Nil when it isn't one.
    static func normalizedRepository(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if text.lowercased().hasPrefix("www.") { text = String(text.dropFirst(4)) }
        if text.lowercased().hasPrefix("github.com/") { text = String(text.dropFirst("github.com/".count)) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).prefix(2).map(String.init)
        guard parts.count == 2 else { return nil }
        var repo = parts[1]
        if repo.lowercased().hasSuffix(".git") { repo = String(repo.dropLast(4)) }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.")
        guard !parts[0].isEmpty, !repo.isEmpty,
              parts[0].unicodeScalars.allSatisfy(allowed.contains), repo.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return parts[0] + "/" + repo
    }
}

extension ProviderPreset {
    /// Whether the destination needs a Public Base URL for its links. The
    /// kinds whose links come from the service (or from a local path) may
    /// leave it empty.
    var requiresPublicBaseURL: Bool {
        switch self {
        case .customHTTP, .nextcloud, .immich, .pcloud, .localFolder: return false
        default: return true
        }
    }

    /// The presets the Add form offers: all of them, but pCloud only once
    /// this build has its app registration (PCloudAuth.clientID).
    static var addable: [ProviderPreset] { allCases.filter { $0 != .pcloud || PCloudAuth.isConfigured } }

    /// The presets a QR transfer or another device can carry: everything
    /// but a folder on this Mac.
    var travels: Bool { self != .localFolder }
}
