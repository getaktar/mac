import Foundation

/// What kind of storage a destination is (docs/storage-backends.md). It's
/// told by the destination's preset rather than a field of its own, so an
/// older version that doesn't know a kind can't read it as S3 by mistake.
enum StorageKind: String, Sendable {
    case s3
    case webdav
    case sftp
    /// A custom uploader (docs/custom-uploaders.md): the file is posted to
    /// a server, which picks the name and answers with the link.
    case http
    /// docs/more-destinations.md. FTP and FTPS share `ftp`; Nextcloud is
    /// `webdav`.
    case ftp
    case scp
    case github
    case immich
    case pcloud
    /// A folder on this Mac.
    case local
}

extension ProviderPreset {
    var kind: StorageKind {
        switch self {
        case .cloudflareR2, .amazonS3, .minIO, .backblazeB2, .digitalOceanSpaces, .customS3:
            return .s3
        case .webdav, .nextcloud:
            return .webdav
        case .sftp:
            return .sftp
        case .customHTTP:
            return .http
        case .ftp, .ftps:
            return .ftp
        case .scp:
            return .scp
        case .github:
            return .github
        case .immich:
            return .immich
        case .pcloud:
            return .pcloud
        case .localFolder:
            return .local
        }
    }
}

/// What a destination's storage can do, beyond uploading, deleting,
/// checking for and linking to a file, which every kind can. Code asks
/// this rather than the preset, and a control for something the kind
/// can't do is hidden rather than shown and failing.
struct StorageCapabilities: Equatable, Sendable {
    /// The app picks the key and can address the file by it: exists, info,
    /// get, duplicate checks against the bucket, numbered names, short
    /// keys, Replace File, the trash, delete by key. Only a custom uploader,
    /// where the server picks the name, lacks it.
    var keys: Bool
    /// Listing a folder or everything under a prefix: the bucket browser,
    /// the library, file requests, thumbnail cleanup.
    var list: Bool
    /// Copying (and so moving and renaming) on the server.
    var copy: Bool
    /// A write that fails when the key is taken (`If-None-Match: *`).
    /// Without it, short keys ask `objectExists` first.
    var conditionalWrites: Bool
    /// Multipart uploads, for files over `S3Provider.multipartThreshold`
    /// and resuming them.
    var multipart: Bool
    /// Presigned links: Link (5 min ... 7 days), Copy Temporary Link.
    var temporaryLinks: Bool
    /// Bucket lifecycle rules, which "Delete after" relies on.
    var expiryRules: Bool
    /// Request Files: presigned PUTs and the bucket's CORS rule.
    var fileRequests: Bool
    /// Thumbnails kept "In the Bucket".
    var bucketThumbnails: Bool
    /// Share pages, galleries and encrypted links, which are files next
    /// to the file.
    var sharePages: Bool
    /// Set Up Cloudflare R2.
    var cloudflareSetup: Bool
    /// Renaming on the server, so a move doesn't copy the file through this
    /// Mac first (SFTP, which has no server-side copy).
    var rename: Bool
    /// A file's link is the Public Base URL + its key, made without asking
    /// the server (docs/more-destinations.md, "Shared changes"). Without
    /// it the link is the one stored with the upload, Copy Link in the
    /// bucket browser asks the backend, and pages (which link to files
    /// next to them) are off.
    var keyLinks: Bool = true
    /// The app can ask whether a key is taken, cheaply and reliably. Without
    /// it there's no "already uploaded" check against the storage and no
    /// numbered names.
    var exists: Bool = true
    /// The app can delete a file it uploaded (by key, or through what the
    /// upload kept). Only SCP without shell commands can't.
    var delete: Bool = true

    init(kind: StorageKind, preset: ProviderPreset) {
        keys = kind != .http && kind != .immich
        switch kind {
        case .s3:
            list = true
            copy = true
            // Of the S3 providers, only these two refuse a taken key.
            conditionalWrites = preset == .amazonS3 || preset == .cloudflareR2
            multipart = true
            temporaryLinks = true
            expiryRules = true
            fileRequests = true
            bucketThumbnails = true
            sharePages = true
            cloudflareSetup = preset == .cloudflareR2
            rename = false
        case .webdav, .sftp:
            list = true
            copy = true
            conditionalWrites = false
            multipart = false
            temporaryLinks = false
            expiryRules = false
            fileRequests = false
            bucketThumbnails = true
            sharePages = true
            cloudflareSetup = false
            rename = kind == .sftp
        case .http, .immich:
            list = false
            copy = false
            conditionalWrites = false
            multipart = false
            temporaryLinks = false
            expiryRules = false
            fileRequests = false
            bucketThumbnails = false
            sharePages = false
            cloudflareSetup = false
            rename = false
            keyLinks = false
            exists = false
        case .ftp, .github, .pcloud, .local:
            list = true
            copy = true
            // GitHub refuses a PUT without the old file's sha (422), and a
            // folder on this Mac renames exclusively.
            conditionalWrites = kind == .github || kind == .local
            multipart = false
            temporaryLinks = false
            expiryRules = false
            fileRequests = false
            bucketThumbnails = true
            sharePages = kind == .ftp || kind == .local || kind == .github
            cloudflareSetup = false
            rename = true
            // A pCloud link is a request; a folder's needs a Public Base URL
            // (see `init(config:)`).
            keyLinks = kind != .pcloud
            if kind == .pcloud { sharePages = false }
        case .scp:
            list = false
            copy = false
            conditionalWrites = false
            multipart = false
            temporaryLinks = false
            expiryRules = false
            fileRequests = false
            bucketThumbnails = true
            sharePages = true
            cloudflareSetup = false
            rename = false
        }
    }

    init(preset: ProviderPreset) {
        self.init(kind: preset.kind, preset: preset)
    }

    /// What `config` can do: its kind's capabilities, narrowed by its
    /// settings (Nextcloud's share links, a folder without a Public Base
    /// URL, GitHub's jsDelivr and raw links, SCP without commands).
    init(config: DestinationConfig) {
        self.init(kind: config.kind, preset: config.preset)
        switch config.preset {
        case .nextcloud:
            // WebDAV MOVE keeps the file id, and with it the file's share.
            rename = true
            if (config.nextcloud?.links ?? .page) != .publicBaseURL {
                keyLinks = false
                sharePages = false
            }
        case .localFolder where config.publicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            keyLinks = false
            sharePages = false
        case .github where GitHubLinks.style(of: config.publicBaseURL) != .custom:
            // jsDelivr and raw serve HTML as text.
            sharePages = false
        case .scp where config.scpCommands != true:
            exists = false
            delete = false
        default:
            break
        }
    }
}

extension DestinationConfig {
    var kind: StorageKind { preset.kind }
    var capabilities: StorageCapabilities { StorageCapabilities(config: self) }

    /// What the storage is called where S3 shows the bucket's name (the
    /// bucket browser's root, a destination's row): the bucket, or for
    /// another kind the server folder's own name (the host for its root).
    var storageRootName: String {
        guard kind != .s3 else { return bucket }
        if kind == .http || kind == .immich { return URL(string: endpoint)?.host() ?? endpoint }
        if kind == .github { return bucket }
        if kind == .local { return (endpoint as NSString).lastPathComponent }
        if kind == .pcloud {
            let folder = bucket.split(separator: "/").last.map(String.init)
            return folder ?? "pCloud"
        }
        if kind == .sftp || kind == .ftp || kind == .scp {
            let folder = bucket.split(separator: "/").last.map(String.init)
            return folder ?? SFTPAddress(endpoint)?.host ?? endpoint
        }
        let trimmed = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)") else { return trimmed }
        let last = components.percentEncodedPath.split(separator: "/").last.map(String.init)
        return (last?.removingPercentEncoding ?? last) ?? components.host ?? trimmed
    }

    /// Where uploads go, for a destination's row and an import's review:
    /// the bucket for S3, the server and folder (without https://) for
    /// another kind.
    var storageLocation: String {
        guard kind != .s3 else { return bucket }
        if kind == .http || kind == .immich { return URL(string: endpoint)?.host() ?? endpoint }
        if kind == .github { return bucket + (githubBranch.map { " @ \($0)" } ?? "") }
        if kind == .local { return endpoint }
        if kind == .pcloud { return "pCloud" + (bucket.hasPrefix("/") ? "" : "/") + bucket }
        if kind == .sftp || kind == .ftp || kind == .scp {
            let folder = bucket.trimmingCharacters(in: .whitespacesAndNewlines)
            let server = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !folder.isEmpty else { return server }
            return server + (folder.hasPrefix("/") ? "" : "/") + folder
        }
        var location = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = location.range(of: "://") { location = String(location[range.upperBound...]) }
        while location.hasSuffix("/") { location.removeLast() }
        return location.removingPercentEncoding ?? location
    }
}

/// The operations every kind of storage has (docs/storage-backends.md,
/// "The backend interface"). Code that only needs these goes through
/// `StorageBackends.make` and this type; what only S3 has (presigned URLs,
/// lifecycle rules, CORS, multipart sessions) stays on `S3Provider`, which
/// `s3(for:)` hands out after checking the destination can do it.
protocol StorageBackend: Sendable {
    var config: DestinationConfig { get }

    func testConnection() async throws -> ConnectionResult
    /// Sends the file at `fileURL` to `objectKey`. `onlyIfNew` writes only a
    /// key that isn't taken yet and throws `StorageError.alreadyExists`
    /// otherwise; it's only asked for where `conditionalWrites` is.
    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult
    /// One small write from memory: share pages, thumbnails, request files.
    /// `cacheControl` replaces the destination's own.
    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws
    /// A small object and when it was last written, or nil when there's
    /// none. Anything over `maxBytes` is refused.
    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)?
    /// Downloads the object at `key` to `destination`. False when there's
    /// no such object.
    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool
    func delete(objectKey: String) async throws
    func delete(objectKeys: [String]) async throws
    func objectExists(key: String) async throws -> Bool
    /// Size and last change of the object at exactly `key`, or nil when
    /// there's none.
    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)?
    /// One level under `prefix`, with "/" separating folders.
    func list(prefix: String, continuationToken: String?) async throws -> BucketListing
    /// Everything under `prefix`, a page at a time.
    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing
    func copy(from sourceKey: String, to destinationKey: String) async throws
    /// Moves an object: a rename on the server where `rename` is a
    /// capability, otherwise a copy and a delete.
    func move(from sourceKey: String, to destinationKey: String) async throws
    func createFolder(prefix: String) async throws
    /// The link to `objectKey` under the destination's Public Base URL, or
    /// nil when that isn't a valid address.
    func publicURL(for objectKey: String) -> URL?
    /// The link to a file, asking the service where its links aren't made
    /// from the key (`keyLinks` false: Nextcloud shares, pCloud). The
    /// default is `publicURL(for:)`.
    func link(for objectKey: String) async throws -> URL
    /// Deletes an upload, with what it kept of the server's answer where
    /// the kind needs it (a share to remove first, an asset id). The
    /// default deletes by key.
    func deleteUpload(objectKey: String, remote: UploadRemote?) async throws
}

extension StorageBackend {
    func link(for objectKey: String) async throws -> URL {
        guard let url = publicURL(for: objectKey) else { throw StorageError.invalidPublicBaseURL }
        return url
    }

    func deleteUpload(objectKey: String, remote: UploadRemote?) async throws {
        try await delete(objectKey: objectKey)
    }

    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        try await upload(fileURL: fileURL, objectKey: objectKey, contentType: contentType, onlyIfNew: false, progress: progress)
    }

    func move(from sourceKey: String, to destinationKey: String) async throws {
        try await copy(from: sourceKey, to: destinationKey)
        try await delete(objectKey: sourceKey)
    }

    func putObject(data: Data, objectKey: String, contentType: String) async throws {
        try await putObject(data: data, objectKey: objectKey, contentType: contentType, cacheControl: nil)
    }

    /// When the object at exactly `key` was last written, or nil when
    /// there's no such object (`.distantPast` when the storage leaves the
    /// date out).
    func lastModified(key: String) async throws -> Date? {
        guard let info = try await objectInfo(key: key) else { return nil }
        return info.lastModified ?? .distantPast
    }

    /// The size of the object at exactly `key`, or nil when there's none.
    func objectSize(key: String) async throws -> Int64? {
        try await objectInfo(key: key)?.size
    }

    /// The S3 type behind this backend, for an operation only S3 has, when
    /// the destination has `capability`; nil otherwise. Callers check this
    /// instead of casting, so a destination of another kind never reaches
    /// an S3 request.
    func s3(for capability: KeyPath<StorageCapabilities, Bool>) -> S3Provider? {
        guard config.capabilities[keyPath: capability] else { return nil }
        return self as? S3Provider
    }
}

/// The one place a destination's backend is made, so a new kind only adds
/// a case here.
enum StorageBackends {
    static func make(config: DestinationConfig, credentials: StorageCredentials) -> any StorageBackend {
        switch config.kind {
        case .s3:
            return S3Provider(config: config, credentials: credentials)
        case .webdav where config.preset == .nextcloud:
            return NextcloudBackend(config: config, credentials: credentials)
        case .webdav:
            return WebDAVBackend(config: config, credentials: credentials)
        case .sftp:
            return SFTPBackend(config: config, credentials: credentials)
        case .http:
            return HTTPUploaderBackend(config: config, credentials: credentials)
        case .github:
            return GitHubBackend(config: config, credentials: credentials)
        case .immich:
            return ImmichBackend(config: config, credentials: credentials)
        case .pcloud:
            return PCloudBackend(config: config, credentials: credentials)
        case .local:
            return LocalFolderBackend(config: config)
        case .ftp:
            return FTPBackend(config: config, credentials: credentials)
        case .scp:
            return SCPBackend(config: config, credentials: credentials)
        }
    }

    /// The backend's S3 type for an S3-only operation, nil when the
    /// destination doesn't have `capability`.
    static func s3(
        config: DestinationConfig,
        credentials: StorageCredentials,
        for capability: KeyPath<StorageCapabilities, Bool>
    ) -> S3Provider? {
        make(config: config, credentials: credentials).s3(for: capability)
    }
}

extension StorageError {
    /// What a destination's kind can't do; the control asking for it is
    /// normally hidden, so this is only reached by a stale setting.
    static var unsupported: StorageError {
        .unknown(String(localized: "This destination\u{2019}s kind of storage can\u{2019}t do this."))
    }
}

/// A destination's `StorageCapabilities` (with what its settings change)
/// in `GET /v1/destinations` (LocalAPIRouter). The Windows app reports
/// the same fields. Here rather than in the router so the tests build it.
struct DestinationCapabilitiesDTO: Encodable, Equatable {
    let keys: Bool
    let list: Bool
    let copy: Bool
    let rename: Bool
    let temporaryLinks: Bool
    let expiryRules: Bool
    let fileRequests: Bool
    let sharePages: Bool
    let keyLinks: Bool
    let exists: Bool
    /// Whether an upload here can be deleted from the storage: by key, by
    /// the ids Immich kept, or a custom uploader's through its deletion
    /// link (only when one is set up). The answer for one upload is its
    /// `deletable`.
    let delete: Bool

    init(_ destination: DestinationConfig) {
        let capabilities = destination.capabilities
        keys = capabilities.keys
        list = capabilities.list
        copy = capabilities.copy
        rename = capabilities.rename
        temporaryLinks = capabilities.temporaryLinks
        expiryRules = capabilities.expiryRules
        fileRequests = capabilities.fileRequests
        sharePages = capabilities.sharePages
        keyLinks = capabilities.keyLinks
        exists = capabilities.exists
        let hasDeletionLink = !(destination.httpUploader?.deletionURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        delete = capabilities.delete && (capabilities.keys || destination.kind == .immich || (destination.kind == .http && hasDeletionLink))
    }
}
