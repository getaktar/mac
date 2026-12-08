import Foundation
import Security

struct StorageCredentials: Codable {
    let accessKeyId: String
    let secretAccessKey: String
    let sessionToken: String?
    /// For clearing Cloudflare's cache when a file is replaced; it only
    /// needs Zone > Cache Purge. See `CloudflarePurge`.
    var cloudflareToken: String? = nil
    /// The API key, signature or token of the destination's link
    /// shortener (`DestinationConfig.shortLinks`).
    var shortLinkToken: String? = nil
    /// For an SFTP destination whose `secretAccessKey` is an encrypted
    /// private key: the key's passphrase.
    var keyPassphrase: String? = nil
}

enum KeychainError: Error, LocalizedError {
    case notFound
    case unhandled(OSStatus)

    var errorDescription: String? {
        switch self {
        case .notFound: return String(localized: "No credentials found in Keychain for this destination.")
        case .unhandled(let status): return String(localized: "Keychain error (\(status)).")
        }
    }
}

/// Secrets (Access Key ID, Secret Access Key, session token) live only in the
/// macOS Keychain, never in UserDefaults, plists, JSON config, or the SQLite history.
enum KeychainService {
    private static let service = "com.getaktar.mac.credentials"

    static func save(_ credentials: StorageCredentials, for destinationID: UUID) throws {
        let data = try JSONEncoder().encode(credentials)
        let account = destinationID.uuidString

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unhandled(status) }
    }

    static func load(for destinationID: UUID) throws -> StorageCredentials {
        let account = destinationID.uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status == errSecItemNotFound { throw KeychainError.notFound }
            throw KeychainError.unhandled(status)
        }
        return try JSONDecoder().decode(StorageCredentials.self, from: data)
    }

    static func delete(for destinationID: UUID) throws {
        let account = destinationID.uuidString
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandled(status)
        }
    }

    // MARK: - App secrets

    /// A secret of the app's own (the VirusTotal API key), under the same
    /// service as the destinations' keys with an account that isn't a UUID.
    static func saveSecret(_ value: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.unhandled(status) }
    }

    /// Nil when there's none.
    static func loadSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        return value.isEmpty ? nil : value
    }
}
