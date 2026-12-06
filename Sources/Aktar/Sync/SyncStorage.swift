import Foundation
import Security

/// What history sync needs from the sync destination's storage: small whole
/// files in and out, a listing and deletes (docs/history-sync.md, "Which
/// destinations can hold sync").
protocol SyncStorage: Sendable {
    func get(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)?
    /// Writes a whole file so readers never see half of it where the
    /// storage allows. `onlyIfNew` fails with `StorageError.alreadyExists`
    /// for a taken key (only asked where `conditionalWrites` is).
    func put(key: String, data: Data, onlyIfNew: Bool) async throws
    /// Everything under `prefix`, all pages.
    func list(prefix: String) async throws -> [BucketObject]
    /// Files, and folders (keys ending in "/") once empty.
    func delete(keys: [String]) async throws
    var conditionalWrites: Bool { get }
}

extension DestinationConfig {
    /// Whether this destination can hold history sync: its kind can put,
    /// get, list and delete by key. S3, WebDAV (Nextcloud too), SFTP,
    /// FTP / FTPS and a folder on this Mac.
    var canHoldSync: Bool {
        switch kind {
        case .s3, .webdav, .sftp, .ftp, .local:
            let capabilities = capabilities
            return capabilities.keys && capabilities.list && capabilities.delete
        default:
            return false
        }
    }

    /// Why it can't, for the picker.
    var syncIneligibleReason: String? {
        guard !canHoldSync else { return nil }
        let capabilities = capabilities
        if !capabilities.list { return String(localized: "Can\u{2019}t list files") }
        return String(localized: "Can\u{2019}t read files back")
    }
}

/// `SyncStorage` over a destination's backend. WebDAV and FTP write to a
/// temporary name in the same folder and move it over the target; SFTP
/// and folders already write a part file and rename it; S3's PUT is atomic.
struct BackendSyncStorage: SyncStorage {
    let backend: any StorageBackend

    var conditionalWrites: Bool { backend.config.capabilities.conditionalWrites }

    func get(key: String, maxBytes: Int) async throws -> (data: Data, lastModified: Date?)? {
        try await backend.getObject(key: key, maxBytes: maxBytes)
    }

    func put(key: String, data: Data, onlyIfNew: Bool) async throws {
        if onlyIfNew {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AktarSync-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent((key as NSString).lastPathComponent)
            try data.write(to: file)
            _ = try await backend.upload(fileURL: file, objectKey: key, contentType: "application/octet-stream", onlyIfNew: true, progress: nil)
            return
        }
        switch backend.config.kind {
        case .webdav, .ftp:
            let folder = (key as NSString).deletingLastPathComponent
            let name = (key as NSString).lastPathComponent
            let temporary = (folder.isEmpty ? "" : folder + "/") + ".\(name).tmp-\(ShortCode.make(length: 8))"
            try await backend.putObject(data: data, objectKey: temporary, contentType: "application/octet-stream", cacheControl: "no-store")
            do {
                try await move(from: temporary, to: key)
            } catch {
                // A server that won't move over a file: the old one goes
                // first (a reader sees "not there yet" for a moment).
                try? await backend.delete(objectKey: key)
                do {
                    try await move(from: temporary, to: key)
                } catch {
                    try? await backend.delete(objectKey: temporary)
                    throw error
                }
            }
        default:
            try await backend.putObject(data: data, objectKey: key, contentType: "application/octet-stream", cacheControl: "no-store")
        }
    }

    /// WebDAV's own MOVE with `Overwrite: T` (a plain WebDAV destination's
    /// `move` copies and deletes).
    private func move(from source: String, to target: String) async throws {
        if let dav = backend as? WebDAVBackend {
            try await dav.davMove(from: source, to: target)
        } else {
            try await backend.move(from: source, to: target)
        }
    }

    func list(prefix: String) async throws -> [BucketObject] {
        var objects: [BucketObject] = []
        var token: String?
        repeat {
            let page = try await backend.listRecursively(prefix: prefix, continuationToken: token)
            objects += page.objects
            objects += page.folders.map { BucketObject(key: $0, size: 0, lastModified: nil) }
            token = page.nextContinuationToken
        } while token != nil
        return objects
    }

    func delete(keys: [String]) async throws {
        let files = keys.filter { !$0.hasSuffix("/") }
        if !files.isEmpty { try await backend.delete(objectKeys: files) }
        // Folders deepest first, once their files are gone (S3 has none).
        guard backend.config.kind != .s3 else { return }
        for folder in keys.filter({ $0.hasSuffix("/") }).sorted(by: { $0.count > $1.count }) {
            try? await backend.delete(objectKey: folder)
        }
    }
}

/// Where the data key is kept: the Keychain, this device only, never the
/// passphrase (docs/history-sync.md, "Keys").
struct SyncKeyMaterial: Codable, Equatable, Sendable {
    var key: Data
    var syncID: String
    var epoch: Int
}

protocol SyncKeyStore: Sendable {
    func load() -> SyncKeyMaterial?
    func save(_ material: SyncKeyMaterial) throws
    func delete()
}

struct KeychainSyncKeyStore: SyncKeyStore {
    private static let service = "com.getaktar.mac.sync"
    private static let account = "history-sync"

    func load() -> SyncKeyMaterial? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(SyncKeyMaterial.self, from: data)
    }

    func save(_ material: SyncKeyMaterial) throws {
        let data = try JSONEncoder().encode(material)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        // This device only: not in backups, not migrated to another Mac.
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unhandled(status) }
    }

    func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// For tests.
final class MemorySyncKeyStore: SyncKeyStore, @unchecked Sendable {
    private var material: SyncKeyMaterial?
    private let lock = NSLock()

    init(_ material: SyncKeyMaterial? = nil) { self.material = material }

    func load() -> SyncKeyMaterial? { lock.withLock { material } }
    func save(_ material: SyncKeyMaterial) throws { lock.withLock { self.material = material } }
    func delete() { lock.withLock { material = nil } }
}
