import Foundation

/// A folder on an SSH server that offers `scp` but not SFTP
/// (docs/more-destinations.md, "SCP"): older NAS boxes and routers,
/// `scponly` accounts. The SSH connection, host key and sign-in are the
/// SFTP core's (the same pool, so SFTP and SCP destinations on one server
/// share a connection); files go with the classic SCP protocol. With
/// `scpCommands` (set by Test Connection) uploads go through a part file
/// and files can be checked and deleted; without, they're written in place
/// and can't be deleted. SCP never lists, copies or renames.
final class SCPBackend: StorageBackend, Sendable {
    let config: DestinationConfig
    private let credentials: StorageCredentials

    init(config: DestinationConfig, credentials: StorageCredentials) {
        self.config = config
        self.credentials = credentials
    }

    var runsCommands: Bool { config.scpCommands == true }

    // MARK: - Test Connection

    /// Connects (the host key as for SFTP), signs in, probes the SFTP
    /// subsystem, checks the folder with `scp -t`, writes the test file and
    /// tries `rm` on it: that answer is `scpCommands`. Without commands the
    /// test file stays, and the result says where.
    func testConnection() async throws -> ConnectionResult {
        let client = try makeClient()
        let session: ScpTestSession
        do {
            session = try await client.testConnection()
        } catch {
            throw finalError(error, client: client)
        }
        var notes: [String] = []
        var warnings: [String] = []
        if session.sftpOffered() {
            warnings.append(String(localized: "This server also offers SFTP, which can list and delete files. Use SFTP?"))
        }
        let writable = session.writable()
        if !writable, let error = session.writeError() {
            switch error {
            case .PermissionDenied:
                break
            default:
                _ = await session.finish()
                throw finalError(error, client: client)
            }
        }
        var publicLink: PublicLinkCheck?
        if writable, !config.publicBaseURL.isEmpty {
            if let url = publicURL(for: session.testKey()) {
                publicLink = await S3Provider.probe(url: url)
            } else {
                publicLink = .noResponse
            }
        }
        let commands = await session.finish()
        if writable, !commands {
            notes.append(String(localized: "The test file stays at \(session.testPath()). This server doesn\u{2019}t run commands, so Aktar can\u{2019}t delete uploads here."))
        }
        var discovered = ConnectionDiscoveries()
        discovered.scpCommands = commands
        return ConnectionResult(
            bucketReachable: true,
            writable: writable,
            publicLink: publicLink,
            sshHostKey: session.hostKey(),
            testFileStays: writable && !commands,
            notes: notes,
            warnings: warnings,
            discovered: discovered
        )
    }

    // MARK: - Writing

    func upload(
        fileURL: URL,
        objectKey: String,
        contentType: String,
        onlyIfNew: Bool,
        progress: (@MainActor (Double) -> Void)?
    ) async throws -> UploadResult {
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/"), !objectKey.contains("\n") else { throw REST.unsafeKey }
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
        guard REST.isSafeKey(objectKey), !objectKey.hasSuffix("/"), !objectKey.contains("\n") else { throw REST.unsafeKey }
        try await perform { try await $0.putBytes(key: objectKey, data: data) }
    }

    // MARK: - Reading

    /// `scp -f`.
    func getObject(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        guard REST.isSafeKey(key) else { throw REST.unsafeKey }
        guard let file = try await perform({ try await $0.getSmall(key: key, maxBytes: UInt64(max(maxBytes, 0))) }) else { return nil }
        return (file.data, FTPBackend.date(file.lastModifiedMs))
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

    /// With commands: `stat`. Without, the server can't be asked.
    func objectExists(key: String) async throws -> Bool {
        try await objectInfo(key: key) != nil
    }

    func objectInfo(key: String) async throws -> (size: Int64, lastModified: Date?)? {
        guard REST.isSafeKey(key) else { throw REST.unsafeKey }
        guard let info = try await perform({ try await $0.info(key: key) }) else { return nil }
        return (info.size, FTPBackend.date(info.lastModifiedMs))
    }

    // MARK: - Changing

    /// `rm -f`, with commands; without, `StorageError` saying the file
    /// stays (the app only removes the record).
    func delete(objectKey: String) async throws {
        guard REST.isSafeKey(objectKey) else { throw REST.unsafeKey }
        try await perform { try await $0.delete(key: objectKey) }
    }

    func delete(objectKeys: [String]) async throws {
        for key in objectKeys { try await delete(objectKey: key) }
    }

    func createFolder(prefix: String) async throws {
        var path = prefix
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty else { return }
        guard REST.isSafeKey(path) else { throw REST.unsafeKey }
        try await perform { try await $0.createFolder(prefix: path + "/") }
    }

    /// SCP has no listing, copy or rename (docs/more-destinations.md: `ls`
    /// differs too much between systems; a server with a shell has SFTP).
    func list(prefix: String, continuationToken: String?) async throws -> BucketListing { throw StorageError.unsupported }
    func listRecursively(prefix: String, continuationToken: String?) async throws -> BucketListing { throw StorageError.unsupported }
    func copy(from sourceKey: String, to destinationKey: String) async throws { throw StorageError.unsupported }
    func move(from sourceKey: String, to destinationKey: String) async throws { throw StorageError.unsupported }

    func publicURL(for objectKey: String) -> URL? {
        PublicURLResolver.resolve(baseURL: config.publicBaseURL, objectKey: objectKey)
    }

    // MARK: - Client

    private func makeClient() throws -> ScpClient {
        guard SFTPAddress(config.endpoint) != nil else {
            throw StorageError.unknown(SFTPAddress.problem(with: config.endpoint) ?? "")
        }
        let id = config.id
        let endpoint = config.endpoint
        let listener = SFTPHostKeyListenerBox { hostKey in
            SFTPBackend.hostKeyLearned?(id, endpoint, hostKey)
        }
        var stored: String?
        if let raw = config.sshHostKey, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let key = SSHHostKey.normalized(raw) else {
                throw StorageError.unknown(String(localized: "The saved server key can\u{2019}t be read. Run Test Connection again and save."))
            }
            stored = key
        }
        do {
            return try ScpClient(
                config: SftpConfig(
                    endpoint: config.endpoint,
                    folder: config.bucket,
                    user: credentials.accessKeyId,
                    secret: credentials.secretAccessKey,
                    keyPassphrase: credentials.keyPassphrase,
                    hostKey: stored,
                    trustId: config.id.uuidString
                ),
                commands: runsCommands,
                listener: listener
            )
        } catch {
            throw finalError(error, client: nil)
        }
    }

    private func perform<T>(_ operation: (ScpClient) async throws -> T) async throws -> T {
        let client = try makeClient()
        do {
            return try await operation(client)
        } catch {
            throw finalError(error, client: client)
        }
    }

    private func finalError(_ error: Error, client: ScpClient?) -> Error {
        let address = SFTPAddress(config.endpoint)
        let server = client?.displayHost() ?? address.map { $0.port == 22 ? $0.host : "\($0.host):\($0.port)" } ?? config.endpoint
        return SFTPBackend.appError(error, server: server, storedHostKey: config.sshHostKey)
    }
}
