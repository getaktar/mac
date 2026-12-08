import Foundation
import Observation
import Security

/// Owns the local API that companion tools (the Raycast extension) talk to.
/// It's off until the user turns it on in Settings > Integrations or
/// approves a connection request, listens on 127.0.0.1 only, and every
/// request needs a token, which lives in the Keychain: the Default token
/// that pairing hands out, or a named one per client (docs/api-tokens.md).
@MainActor
@Observable
final class LocalAPIService {
    static let shared = LocalAPIService()
    static let defaultPort: UInt16 = 47913

    enum Status: Equatable {
        case off
        case starting
        case running
        case failed(String)
    }

    private(set) var status: Status = .off
    /// The Default token, the one `aktar://connect` hands out.
    private(set) var token: String = ""
    /// Default first, then the named tokens; refreshed when one is used.
    private(set) var tokenList: [APITokenInfo] = []

    /// Shared with the running server, which checks every request
    /// against it, so changes here apply to the next request.
    @ObservationIgnored let tokens = APITokenRegistry(defaultToken: "")
    @ObservationIgnored let accessLog = AccessLog(
        fileURL: AccessLog.defaultURL(),
        isEnabled: UserDefaults.standard.object(forKey: Keys.accessLog) as? Bool ?? true
    )

    var keepsAccessLog = UserDefaults.standard.object(forKey: Keys.accessLog) as? Bool ?? true {
        didSet {
            guard keepsAccessLog != oldValue else { return }
            UserDefaults.standard.set(keepsAccessLog, forKey: Keys.accessLog)
            accessLog.setEnabled(keepsAccessLog)
        }
    }

    var isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled) {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            restart()
        }
    }

    var port = LocalAPIService.storedPort() {
        didSet {
            guard port != oldValue else { return }
            UserDefaults.standard.set(Int(port), forKey: Keys.port)
            restart()
        }
    }

    private static func storedPort() -> UInt16 {
        let stored = UserDefaults.standard.integer(forKey: Keys.port)
        return (1024...65535).contains(stored) ? UInt16(stored) : defaultPort
    }

    @ObservationIgnored private var server: LocalHTTPServer?
    @ObservationIgnored private var router: LocalAPIRouter?

    private enum Keys {
        static let enabled = "localAPIEnabled"
        static let port = "localAPIPort"
        static let accessLog = "localAPIAccessLog"
        /// The Default token's last use. Not a secret, and the Default
        /// token's Keychain item stays the bare token older versions read.
        static let defaultLastUsed = "localAPIDefaultTokenLastUsed"
    }

    private init() {}

    func configure(appState: AppState) {
        router = LocalAPIRouter(appState: appState, tokens: tokens)
        token = APITokenKeychain.loadDefault() ?? ""
        tokens.setDefault(token)
        tokens.setNamed(APITokenKeychain.loadNamed())
        if let lastUsed = UserDefaults.standard.object(forKey: Keys.defaultLastUsed) as? Date {
            tokens.restoreDefaultLastUsed(lastUsed)
        }
        tokens.onUsed = { [weak self] in
            Task { @MainActor in self?.saveUsage() }
        }
        Task.detached(priority: .utility) { [accessLog] in accessLog.trim() }
        refreshTokenList()
        restart()
    }

    /// Replaces the Default token; anything connected with it has to
    /// reconnect. Named tokens are untouched.
    func regenerateToken() {
        token = APITokenKeychain.generateDefault()
        APITokenKeychain.saveDefault(token)
        tokens.setDefault(token)
        UserDefaults.standard.removeObject(forKey: Keys.defaultLastUsed)
        refreshTokenList()
    }

    /// Makes a named token and returns its secret, which is shown once and
    /// never again.
    func createToken(name: String, access: APIToken.Access) throws -> String {
        let named = tokens.namedTokens
        let checked = try APITokens.checkName(name, existing: named.map(\.name)).get()
        let secret = APITokens.generate()
        let token = APIToken(id: APITokens.id(for: secret), name: checked, token: secret, access: access, createdAt: Date(), lastUsedAt: nil)
        let updated = named + [token]
        tokens.setNamed(updated)
        APITokenKeychain.saveNamed(updated)
        refreshTokenList()
        return secret
    }

    /// Deletes a named token at once: requests already running finish,
    /// later ones get 401.
    func revokeToken(id: String) {
        let updated = tokens.namedTokens.filter { $0.id != id }
        tokens.setNamed(updated)
        APITokenKeychain.saveNamed(updated)
        refreshTokenList()
    }

    private func saveUsage() {
        APITokenKeychain.saveNamed(tokens.namedTokens)
        if let lastUsed = tokens.defaultTokenLastUsedAt {
            UserDefaults.standard.set(lastUsed, forKey: Keys.defaultLastUsed)
        }
        refreshTokenList()
    }

    private func refreshTokenList() {
        tokenList = tokens.infos
    }

    private func restart() {
        server?.stop()
        server = nil
        guard isEnabled, let router else {
            status = .off
            return
        }
        if token.isEmpty {
            token = APITokenKeychain.generateDefault()
            APITokenKeychain.saveDefault(token)
            tokens.setDefault(token)
            refreshTokenList()
        }
        let server = LocalHTTPServer(port: port, tokens: tokens, accessLog: accessLog) { request in
            await router.handle(request)
        }
        do {
            try server.start { [weak self] state in
                Task { @MainActor in
                    guard let self, self.server === server else { return }
                    switch state {
                    case .starting: self.status = .starting
                    case .ready: self.status = .running
                    case .failed(let message): self.status = .failed(message)
                    }
                }
            }
            self.server = server
        } catch {
            status = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}
