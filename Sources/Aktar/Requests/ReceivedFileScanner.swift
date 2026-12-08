import Foundation
import os

/// Runs `ReceivedFileCheck` on a downloaded request file, before it's
/// collected (docs/share-pages.md, part 7, "Checking received files").
enum ReceivedFileScanner {
    private static let log = Logger(subsystem: "com.getaktar.mac", category: "ReceivedFiles")

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// Whether VirusTotal is on and has a key.
    static var virusTotalKey: String? {
        guard UserDefaults.standard.bool(forKey: VirusTotal.settingKey) else { return nil }
        return KeychainService.loadSecret(account: VirusTotal.keychainAccount)
    }

    /// Why the file is refused, or nil when it can be collected. The type
    /// is checked only for a request that names file types; VirusTotal
    /// only when it's on. Anything VirusTotal can't answer lets the file
    /// through and is logged.
    static func refusal(for fileURL: URL, filename: String, accept: [String]?, requestID: String) async -> ReceivedFileCheck.Refusal? {
        if let accept, !accept.isEmpty {
            let header = (try? FileHandle(forReadingFrom: fileURL)).flatMap { handle in
                defer { try? handle.close() }
                return try? handle.read(upToCount: ReceivedFileCheck.headerLength)
            } ?? Data()
            if let refusal = ReceivedFileCheck.typeRefusal(filename: filename, header: header) { return refusal }
        }
        guard let apiKey = virusTotalKey else { return nil }
        let verdict = await lookUp(fileURL, apiKey: apiKey)
        switch verdict {
        case .unknown:
            log.info("VirusTotal doesn't know a file of request \(requestID, privacy: .public); collected")
        case .rateLimited:
            log.error("VirusTotal rate limit for request \(requestID, privacy: .public); collected unchecked")
        case .failed(let reason):
            log.error("VirusTotal lookup failed for request \(requestID, privacy: .public): \(reason, privacy: .public); collected unchecked")
        case .clean, .malicious:
            break
        }
        return verdict.refusal
    }

    /// The file's SHA-256 looked up; the file itself never leaves the Mac.
    static func lookUp(_ fileURL: URL, apiKey: String) async -> VirusTotal.Verdict {
        let hashes = try? await Task.detached(priority: .utility) {
            try ContentHasher.hashes(of: fileURL, md5: false, sha256: true)
        }.value
        guard let sha256 = hashes?.sha256, let url = VirusTotal.lookupURL(sha256: sha256) else {
            return .failed("the file couldn't be read")
        }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "x-apikey")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            return VirusTotal.verdict(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
