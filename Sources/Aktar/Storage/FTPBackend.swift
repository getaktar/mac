import Foundation

/// A folder on an FTP or FTPS server as a destination
/// (docs/more-destinations.md, "FTP and FTPS"): vsftpd, ProFTPD, Pure-FTPd,
/// FileZilla Server, IIS, shared web hosting, NAS boxes, `rclone serve
/// ftp`, with a web server serving the same folder for links.
///
/// The FTP work is the Rust FTP core shared with the desktop app
/// (rust/ftp-core through `FtpClient` in the UniFFI bindings): the
/// connection pool (two control connections per server and account),
/// passive mode with the NAT rule, TLS with the stored certificate,
/// part files and retries. This class is the app's side of it.
final class FTPBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    private let credentials: StorageCredentials

    init(config: DestinationConfig, credentials: StorageCredentials) {
        self.config = config
        self.credentials = credentials
    }

    /// FTP, explicit FTPS (`AUTH TLS`) or implicit FTPS.
    var tlsMode: FtpTlsMode {
        guard config.preset == .ftps else { return .none }
        return (config.ftpsMode ?? .explicit) == .implicit ? .implicit : .explicit
    }

    // MARK: - Test Connection

    /// Connects afresh (FTPS: the certificate checked, or the trust
    /// question as `FTPCertificateQuestion`), signs in, looks at the folder
    /// and writes a test file, then the public link check and delete. A
    /// refused test upload reads as "can read but can't write"; a data
    /// connection that failed gets a line with the passive addresses.
    func testConnection() async throws -> ConnectionResult {
        let client = try makeClient()
        let session: FtpTestSession
        do {
            session = try await client.testConnection()
        } catch let error as FtpError {
            if let question = FTPCertificateQuestion(error) { throw question }
            throw finalError(error, client: client)
        }
        var notes: [String] = []
        if let encryption = session.encryption() {
            notes.append(String(localized: "Encrypted (\(encryption))"))
        } else {
            notes.append(String(localized: "Not encrypted"))
        }
        if let fingerprint = session.certificateFingerprint() {
            notes.append(session.certificatePinned()
                ? String(localized: "Certificate: \(fingerprint) (trusted by you)")
                : String(localized: "Certificate: \(fingerprint)"))
        }
        var warnings: [String] = []
        let writable = session.writable()
        if !writable, let error = session.writeError() {
            switch error {
            case .PermissionDenied:
                break
            case .DataConnection(let announced, let used):
                warnings.append(Self.passiveLine(announced: announced, used: used))
                await session.finish()
                throw finalError(error, client: client)
            default:
                await session.finish()
                throw finalError(error, client: client)
            }
        }
        if let passive = session.passive(), passive.failed {
            warnings.append(Self.passiveLine(announced: passive.announced, used: passive.used))
        }
        var publicLink: PublicLinkCheck?
        if writable, !config.publicBaseURL.isEmpty {
            if let url = publicURL(for: session.testKey()) {
                publicLink = await S3Provider.probe(url: url)
            } else {
                publicLink = .noResponse
            }
        }
        await session.finish()
        var discovered = ConnectionDiscoveries()
        discovered.tlsCertFingerprint = session.certificatePinned() ? session.certificateFingerprint() : nil
        return ConnectionResult(bucketReachable: true, writable: writable, publicLink: publicLink, notes: notes, warnings: warnings, discovered: discovered)
    }

    /// "Passive mode: the server announced <a>, Aktar used <b>."
    static func passiveLine(announced: String?, used: String?) -> String {
        let announced = announced ?? "-"
        let used = used ?? "-"
        return String(localized: "Passive mode: the server announced \(announced), Aktar connected to \(used).")
    }

    // MARK: - Writing

    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/") else { throw REST.unsafeKey }
        let size = try S3Provider.fileSize(of: fileURL)
        let client = try makeClient()
        await progress?(0)
        let sink = SFTPProgressSink(ProgressReporter(total: size, report: progress))
        let cancel = SftpCancel()
        try await withTaskCancellationHandler {
            do {
                _ = try await client.upload(path: fileURL.path, key: objectKey, onlyIfNew: onlyIfNew, progress: sink, cancel: cancel)
            } catch {
                throw finalError(error, client: client)
            }
        } onCancel: {
            cancel.cancel()
        }
        await progress?(1)
        guard let url = publicURL(for: objectKey) else { throw StorageError.invalidPublicBaseURL }
        return UploadResult(objectKey: objectKey, publicURL: url, byteSize: Int(size))
    }

    func putObject(data: Data, objectKey: String, contentType: String, cacheControl: String?) async throws {
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/") else { throw REST.unsafeKey }
        try await perform { try await $0.putBytes(key: objectKey, data: data) }
    }

    // MARK: - Reading

    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        guard REST.isSafeKey(key) else { throw REST.unsafeKey }
        guard let file = try await perform({ try await $0.getSmall(key: key, maxBytes: UInt64(max(maxBytes, 0))) }) else { return nil }
        return (file.data, Self.date(file.lastModifiedMs))
    }

    func download(key: String, to destination: URL, maxBytes: Int64) async throws -> Bool {
        guard REST.isSafeKey(key) else { throw REST.unsafeKey }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).download")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let client = try makeClient()
        let cancel = SftpCancel()
        let found = try await withTaskCancellationHandler {
            do {
                return try await client.download(key: key, path: temporary.path, maxBytes: UInt64(max(maxBytes, 0)), cancel: cancel)
            } catch {
                throw finalError(error, client: client)
            }
        } onCancel: {
            cancel.cancel()
        }
        guard found else { return false }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return true
    }

    func objectExists(key: String) async throws -> Bool {
        try await objectInfo(key: key) != nil
    }

    /// `MLST`, or `SIZE` + `MDTM`; a folder isn't an object.
    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? {
        guard REST.isSafeKey(key) else { throw REST.unsafeKey }
        guard let info = try await perform({ try await $0.info(key: key) }) else { return nil }
        return (info.size, Self.date(info.lastModifiedMs))
    }

    // MARK: - Listing

    func list(prefix: String, continuationToken: String?) async throws -> BucketListing {
        let folder = WebDAVBackend.folder(of: prefix)
        let entries = try await entries(in: folder) ?? []
        var folders: [String] = []
        var objects: [BucketObject] = []
        for entry in entries where entry.key.hasPrefix(prefix) && entry.key != prefix {
            if entry.isFolder { folders.append(entry.key) } else { objects.append(BucketObject(key: entry.key, size: entry.size, lastModified: entry.lastModified)) }
        }
        return BucketListing(prefix: prefix, folders: folders.sorted(), objects: objects.sorted { $0.key < $1.key }, nextContinuationToken: nil)
    }

    /// One folder after another, as for SFTP; one page.
    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing {
        var pending = [WebDAVBackend.folder(of: prefix)]
        var folders: [String] = []
        var objects: [BucketObject] = []
        while !pending.isEmpty {
            let folder = pending.removeFirst()
            guard let entries = try await entries(in: folder) else { continue }
            for entry in entries {
                if entry.isFolder {
                    if entry.key.hasPrefix(prefix) { folders.append(entry.key) }
                    if entry.key.hasPrefix(prefix) || prefix.hasPrefix(entry.key) { pending.append(entry.key) }
                } else if entry.key.hasPrefix(prefix) {
                    objects.append(BucketObject(key: entry.key, size: entry.size, lastModified: entry.lastModified))
                }
            }
        }
        return BucketListing(prefix: prefix, folders: folders, objects: objects, nextContinuationToken: nil)
    }

    /// `MLSD` or `LIST` of a folder as keys (`.`, `..` and part files left
    /// out); nil when there's no such folder.
    private func entries(in folder: String) async throws -> [SFTPBackend.Entry]? {
        let client = try makeClient()
        let listed: [SftpEntry]
        do {
            listed = try await client.list(prefix: folder)
        } catch FtpError.FolderNotFound {
            return nil
        } catch {
            throw finalError(error, client: client)
        }
        return listed.filter { SFTPBackend.isListed($0.name) }.map { entry in
            SFTPBackend.Entry(
                key: folder + entry.name + (entry.isFolder ? "/" : ""),
                isFolder: entry.isFolder,
                size: entry.isFolder ? 0 : entry.size,
                lastModified: Self.date(entry.lastModifiedMs)
            )
        }
    }

    // MARK: - Changing

    /// `DELE` (a missing file counts as done); a folder key with `RMD`, only
    /// when it's empty.
    func delete(objectKey: String) async throws {
        guard REST.isSafeKey(objectKey) else { throw REST.unsafeKey }
        try await perform { try await $0.delete(key: objectKey) }
    }

    func delete(objectKeys: [String]) async throws {
        for key in objectKeys { try await delete(objectKey: key) }
    }

    /// Through this Mac: FTP has no server-side copy.
    func copy(from sourceKey: String, to destinationKey: String) async throws {
        guard REST.isSafeKey(sourceKey), REST.isSafeKey(destinationKey) else { throw REST.unsafeKey }
        try await perform { try await $0.copy(source: sourceKey, destination: destinationKey) }
    }

    /// `RNFR` / `RNTO`.
    func move(from sourceKey: String, to destinationKey: String) async throws {
        guard REST.isSafeKey(sourceKey), REST.isSafeKey(destinationKey) else { throw REST.unsafeKey }
        try await perform { try await $0.rename(source: sourceKey, destination: destinationKey) }
    }

    func createFolder(prefix: String) async throws {
        var path = prefix
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty else { return }
        guard REST.isSafeKey(path) else { throw REST.unsafeKey }
        try await perform { try await $0.createFolder(prefix: path + "/") }
    }

    func publicURL(for objectKey: String) -> URL? {
        PublicURLResolver.resolve(baseURL: config.publicBaseURL, objectKey: objectKey)
    }

    // MARK: - Client

    static func date(_ milliseconds: Int64?) -> Date? {
        milliseconds.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }

    /// The core's config for this destination; an empty user name is
    /// anonymous FTP.
    var ftpConfig: FtpConfig {
        FtpConfig(
            endpoint: config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            folder: config.bucket.trimmingCharacters(in: .whitespacesAndNewlines),
            user: credentials.accessKeyId,
            secret: credentials.secretAccessKey,
            tls: tlsMode,
            certFingerprint: config.tlsCertFingerprint.flatMap { ftpNormalizeFingerprint(fingerprint: $0) }
        )
    }

    private func makeClient() throws -> FtpClient {
        do {
            return try FtpClient(config: ftpConfig)
        } catch {
            throw finalError(error, client: nil)
        }
    }

    private func perform<T>(_ operation: (FtpClient) async throws -> T) async throws -> T {
        let client = try makeClient()
        do {
            return try await operation(client)
        } catch {
            throw finalError(error, client: client)
        }
    }

    private func finalError(_ error: Error, client: FtpClient?) -> Error {
        let server = client?.displayHost() ?? config.endpoint
        return Self.appError(error, server: server)
    }

    /// Where `endpoint` can't be used as an FTP server, or nil.
    static func problem(withEndpoint endpoint: String, tls: FtpTlsMode) -> String? {
        let text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, (try? ftpParseEndpoint(endpoint: text, tls: tls)) != nil else {
            return String(localized: "Enter the server as host or host:port, such as ftp.example.com.")
        }
        return nil
    }

    /// The core's `FtpError` in the app's words (docs/more-destinations.md,
    /// "Errors and retries"). Outside Test Connection a certificate that
    /// isn't trusted is an error; Test Connection asks instead.
    static func appError(_ error: Error, server: String) -> Error {
        guard let error = error as? FtpError else { return error }
        switch error {
        case .InvalidEndpoint:
            return StorageError.unknown(String(localized: "Enter the server as host or host:port, such as ftp.example.com."))
        case .FolderHasParent, .InvalidName:
            return REST.unsafeKey
        case .AuthFailed:
            return StorageError.wrongUserNameOrPassword
        case .TooManyConnections:
            return StorageError.network(String(localized: "Too many connections to this server. Try again in a moment."))
        case .NoTls:
            return StorageError.unknown(String(localized: "This server doesn\u{2019}t offer FTPS. Use FTP, or turn on TLS on the server."))
        case .CertificateUntrusted:
            return StorageError.unknown(String(localized: "The server\u{2019}s certificate isn\u{2019}t trusted. Run Test Connection to review it."))
        case .CertificateChanged(_, let seen, _):
            return StorageError.unknown(String(localized: "The server\u{2019}s certificate has changed (\(seen)). If you expected this, run Test Connection again and save."))
        case .Tls(let message):
            return StorageError.network(String(localized: "The connection to \(server) failed: \(message)"))
        case .PermissionDenied:
            return StorageError.unknown(String(localized: "Not allowed to write here."))
        case .FolderNotFound(let path):
            return StorageError.serverFolderNotFound(path)
        case .FileNotFound:
            return StorageError.unknown(String(localized: "The file isn\u{2019}t on the server."))
        case .Refused(let host):
            return StorageError.network(String(localized: "\(host) refused the connection. Check the server and port."))
        case .Timeout(let host):
            return StorageError.network(String(localized: "\(host) didn\u{2019}t answer in time."))
        case .HostNotFound(let host):
            return StorageError.network(String(localized: "\(host) couldn\u{2019}t be found. Check the server name."))
        case .DataConnection:
            return StorageError.network(String(localized: "The server couldn\u{2019}t open a data connection. Check that passive mode is allowed through its firewall."))
        case .Dropped:
            return StorageError.network(String(localized: "The connection to \(server) was lost."))
        case .ServerTimeout:
            return StorageError.network(String(localized: "\(server) didn\u{2019}t answer in time."))
        case .OutOfSpace:
            return StorageError.outOfSpace
        case .ServerAnswered(let code, let message):
            let answer = "\(code) \(message)"
            return StorageError.unknown(String(localized: "The server answered: \(answer)"))
        case .TooLarge:
            return StorageError.unknown("The object is too large.")
        case .AlreadyExists:
            return StorageError.alreadyExists
        case .Cancelled:
            return CancellationError()
        case .Local(let message):
            return StorageError.unknown(message)
        case .Other(let message):
            return StorageError.network(String(localized: "The connection to \(server) failed: \(message)"))
        }
    }
}

/// Test Connection met an FTPS certificate this Mac doesn't trust, or one
/// other than the trusted one: the form asks before trusting it, and runs
/// the test again with its fingerprint (docs/more-destinations.md,
/// "Certificates").
struct FTPCertificateQuestion: LocalizedError, Equatable {
    /// The certificate seen, `SHA256:...`.
    let seen: String
    /// The trusted one it replaced, for a changed certificate.
    let stored: String?
    /// Why the system doesn't trust it.
    let reason: String

    init?(_ error: FtpError) {
        switch error {
        case .CertificateUntrusted(let seen, let issue):
            self.init(seen: seen, stored: nil, reason: Self.reason(issue))
        case .CertificateChanged(let stored, let seen, let issue):
            self.init(seen: seen, stored: stored, reason: Self.reason(issue))
        default:
            return nil
        }
    }

    init(seen: String, stored: String?, reason: String) {
        self.seen = seen
        self.stored = stored
        self.reason = reason
    }

    var errorDescription: String? {
        if stored != nil {
            return String(localized: "The server\u{2019}s certificate has changed (\(seen)). If you expected this, run Test Connection again and save.")
        }
        return String(localized: "The server\u{2019}s certificate isn\u{2019}t trusted by this device (\(seen)). Trust it?")
    }

    static func reason(_ issue: FtpCertificateIssue) -> String {
        switch issue {
        case .unknownIssuer: return String(localized: "It\u{2019}s self-signed, or its issuer isn\u{2019}t trusted.")
        case .wrongName: return String(localized: "It was made for another server name.")
        case .expired: return String(localized: "It has expired.")
        case .notYetValid: return String(localized: "It isn\u{2019}t valid yet.")
        case .revoked: return String(localized: "It was revoked.")
        case .other(let message): return message
        }
    }
}
