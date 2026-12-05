import Foundation

enum ProviderPreset: String, Codable, CaseIterable, Identifiable {
    case cloudflareR2
    case amazonS3
    case minIO
    case backblazeB2
    case digitalOceanSpaces
    case customS3
    /// Not S3: any WebDAV server (docs/storage-backends.md). Older versions
    /// don't know this preset, so they keep such a destination unread
    /// instead of treating it as S3.
    case webdav
    /// Not S3: a folder on any SSH server with SFTP (docs/storage-backends.md,
    /// "SFTP"). Unknown to versions before 0.24.0, which keep it unread.
    case sftp
    /// Not storage: an HTTP endpoint the file is posted to, which answers
    /// with the link (docs/custom-uploaders.md). Unknown to versions before
    /// it, which keep it unread.
    case customHTTP

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .cloudflareR2: return "Cloudflare R2"
        case .amazonS3: return "Amazon S3"
        case .minIO: return "MinIO"
        case .backblazeB2: return "Backblaze B2"
        case .digitalOceanSpaces: return "DigitalOcean Spaces"
        case .customS3: return String(localized: "Other S3-Compatible")
        case .webdav: return "WebDAV"
        case .sftp: return "SFTP"
        case .customHTTP: return String(localized: "Custom Uploader")
        }
    }

    var defaultRegion: String {
        switch self {
        case .cloudflareR2: return "auto"
        case .amazonS3: return "us-east-1"
        // WebDAV has no regions; the field stays empty in the JSON.
        case .webdav, .sftp, .customHTTP: return ""
        default: return "auto"
        }
    }

    /// MinIO deployments commonly run without DNS-based virtual-hosted buckets.
    var defaultForcePathStyle: Bool {
        self == .minIO
    }

    var symbolName: String {
        switch self {
        case .cloudflareR2: return "cloud.fill"
        case .amazonS3: return "shippingbox.fill"
        case .minIO: return "server.rack"
        case .backblazeB2: return "externaldrive.fill"
        case .digitalOceanSpaces: return "circle.hexagongrid.fill"
        case .customS3: return "cylinder.split.1x2.fill"
        case .webdav: return "externaldrive.connected.to.line.below.fill"
        case .sftp: return "terminal.fill"
        case .customHTTP: return "paperplane.fill"
        }
    }
}

struct DestinationConfig: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var preset: ProviderPreset
    var accountID: String?
    var endpoint: String
    var region: String
    var bucket: String
    var publicBaseURL: String
    var objectPathTemplate: String
    var forcePathStyle: Bool
    var isDefault: Bool
    /// What's copied after an upload here; nil follows Settings > Output.
    /// With this and `expiryDays`, destinations work as upload profiles
    /// ("Builds", "Logs", "Screenshots"), even several on one bucket.
    var outputMode: OutputMode?
    /// "Delete after" for uploads here, in days (0 keeps them); nil until
    /// it's picked for this destination, when the last choice applies.
    var expiryDays: Int?
    /// Copy a temporary link valid this long after each upload instead of
    /// the public URL; nil copies the public URL.
    var temporaryLink: TemporaryLinkDuration?
    /// What to strip from photos before they're uploaded here; nil is
    /// `ImageMetadataPolicy.default` (remove the location).
    var imageMetadata: ImageMetadataPolicy?
    /// How folders are uploaded here; nil is `FolderUploadMode.default`
    /// (as a ZIP).
    var folderUpload: FolderUploadMode?
    /// Conversion, recompression and resizing of photos before they're
    /// uploaded here; nil leaves them as they are.
    var imageProcessing: ImageProcessing?
    /// Where thumbnails of uploads here are kept; nil is
    /// `ThumbnailMode.default` (on this Mac). See `thumbnailMode`.
    var thumbnails: ThumbnailMode?
    /// The bucket folder for `.bucket` thumbnails; nil is
    /// `ThumbnailKeys.defaultPrefix`. See `bucketThumbnailPrefix`.
    var thumbnailPrefix: String?
    /// The kinds of files and extensions that come here when an upload
    /// doesn't name a destination; see `DestinationRouting`.
    var useFor: FileRouting?
    /// Uploads here are sent with a one-minute cache time, so a replaced
    /// file shows up everywhere within about a minute.
    var shortCache: Bool?
    /// The Cloudflare zone whose cache is cleared for a replaced file; the
    /// token is in the Keychain with the keys (`StorageCredentials`).
    var cloudflareZoneId: String?
    /// Run after each upload and replace here (not for a watched folder's
    /// files, which run their folder's own).
    var hooks: [WatchHook]?
    /// The link shortener uploads here go through; nil is off. Its token
    /// is in the Keychain with the keys (`StorageCredentials`).
    var shortLinks: ShortLinkSettings?
    /// Each upload also writes a share page next to the file, and its link
    /// is copied instead (docs/share-pages.md); nil is off.
    var sharePage: Bool?
    /// Files are encrypted on this Mac before they go up, and the link
    /// opens a page that decrypts them in the browser; nil is off.
    var encryption: ShareEncryption.Mode?
    /// Which link is copied after an upload here; nil is `.best` (the
    /// short link, else the page's, else the file's). docs/copied-link.md.
    var copiedLink: CopiedLink?
    /// A script in Aktar's Application Scripts folder run on a copy of each
    /// file before it's uploaded here; nil is none. See `BeforeUploadHook`.
    var beforeUploadScript: String?
    /// The S3-compatible service an Other S3-Compatible destination was set
    /// up for (`S3Providers`), for its name in lists; nil is none.
    var s3Provider: String?
    /// The page origin whose CORS rule file requests set up in this
    /// bucket; set again when it changes or a request fails. Not
    /// transferred.
    var requestCorsOrigin: String?
    /// An SFTP server's public key in OpenSSH format (`ssh-ed25519 AAAA...`),
    /// trusted on first use: a connection that sees another key is refused
    /// before signing in. Not a secret; it travels in QR transfers.
    var sshHostKey: String?
    /// Deleted files go to a trash folder in the bucket for 30 days first
    /// (docs/trash.md); only `false` turns it off.
    var trash: Bool?
    /// A custom uploader's request and answer (docs/custom-uploaders.md).
    var httpUploader: HTTPUploader?

    /// The path template of a new destination. Saved ones keep theirs.
    static let defaultObjectPathTemplate = "{year}/{month}/{short}.{ext}"
    /// The shortest links: just the code, on the bucket's own domain.
    static let cleanURLTemplate = "{short}.{ext}"

    var writesSharePages: Bool { sharePage == true && encryption == nil }
    var usesTrash: Bool { trash != false && capabilities.keys }

    static func deriveR2Endpoint(accountID: String) -> String {
        "https://\(accountID).r2.cloudflarestorage.com"
    }
}

extension DestinationConfig {
    /// The fields every destination has must be there; a setting this
    /// version can't read (a mode a newer one added, say) is off rather than
    /// a destination that can't be read. See `DestinationsFile`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        preset = try container.decode(ProviderPreset.self, forKey: .preset)
        endpoint = try container.decode(String.self, forKey: .endpoint)
        region = try container.decode(String.self, forKey: .region)
        bucket = try container.decode(String.self, forKey: .bucket)
        publicBaseURL = try container.decode(String.self, forKey: .publicBaseURL)
        objectPathTemplate = try container.decode(String.self, forKey: .objectPathTemplate)
        forcePathStyle = try container.decode(Bool.self, forKey: .forcePathStyle)
        isDefault = container.lenient(Bool.self, .isDefault) ?? false
        accountID = container.lenient(String.self, .accountID)
        outputMode = container.lenient(OutputMode.self, .outputMode)
        expiryDays = container.lenient(Int.self, .expiryDays)
        temporaryLink = container.lenient(TemporaryLinkDuration.self, .temporaryLink)
        imageMetadata = container.lenient(ImageMetadataPolicy.self, .imageMetadata)
        folderUpload = container.lenient(FolderUploadMode.self, .folderUpload)
        imageProcessing = container.lenient(ImageProcessing.self, .imageProcessing)
        thumbnails = container.lenient(ThumbnailMode.self, .thumbnails)
        thumbnailPrefix = container.lenient(String.self, .thumbnailPrefix)
        useFor = container.lenient(FileRouting.self, .useFor)
        shortCache = container.lenient(Bool.self, .shortCache)
        cloudflareZoneId = container.lenient(String.self, .cloudflareZoneId)
        hooks = container.lenient([WatchHook].self, .hooks)
        shortLinks = container.lenient(ShortLinkSettings.self, .shortLinks)
        sharePage = container.lenient(Bool.self, .sharePage)
        encryption = container.lenient(ShareEncryption.Mode.self, .encryption)
        copiedLink = container.lenient(CopiedLink.self, .copiedLink)
        beforeUploadScript = container.lenient(String.self, .beforeUploadScript)
        s3Provider = container.lenient(String.self, .s3Provider)
        requestCorsOrigin = container.lenient(String.self, .requestCorsOrigin)
        sshHostKey = container.lenient(String.self, .sshHostKey)
        trash = container.lenient(Bool.self, .trash)
        httpUploader = container.lenient(HTTPUploader.self, .httpUploader)
    }
}

private extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}
