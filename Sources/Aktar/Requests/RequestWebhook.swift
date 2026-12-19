import Foundation
import os

/// A file request's notify URL (docs/share-pages.md, part 4, "Notify
/// URL"): after a check that collected files, one POST from this app.
/// ntfy, Slack and Discord get a message in the shape they expect; any
/// other address gets JSON. Failures are logged and dropped, never retried.
enum RequestWebhook {
    enum Kind: Equatable {
        case ntfy, slack, discord, json
    }

    /// One collected file, as the notify URL hears of it.
    struct File: Equatable {
        let name: String
        let size: Int64
        /// Its link; nil for a destination that copies temporary links (the
        /// public URL wouldn't open).
        let url: String?
        let note: String?
    }

    static let timeout: TimeInterval = 10
    static let maxLength = 2000

    /// A notify URL as kept: trimmed, https only, with a host, at most
    /// 2000 characters. Empty text is nil (none); anything else that
    /// doesn't pass throws.
    static func normalized(_ text: String) throws -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard trimmed.count <= maxLength,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else { throw InvalidURL() }
        return trimmed
    }

    struct InvalidURL: LocalizedError {
        var errorDescription: String? { String(localized: "The notify URL must start with https://.") }
    }

    /// Which shape the URL gets, from its address alone.
    static func kind(of urlString: String) -> Kind {
        guard let components = URLComponents(string: urlString), let host = components.host?.lowercased() else { return .json }
        if host == "hooks.slack.com" { return .slack }
        if (host == "discord.com" || host == "discordapp.com" || host.hasSuffix(".discord.com")) && components.path.hasPrefix("/api/webhooks/") {
            return .discord
        }
        if host == "ntfy.sh" || host.hasPrefix("ntfy.") { return .ntfy }
        return .json
    }

    /// A chat message for a Slack or Discord webhook address (a destination's
    /// or a watched folder's hook): `{"text": ...}` for Slack, `{"content": ...}`
    /// cut to Discord's 2000 characters. Nil for any other address, which gets
    /// the hook's JSON payload.
    static func chatBody(for target: String, text: String) -> Data? {
        switch kind(of: target.trimmingCharacters(in: .whitespaces)) {
        case .slack:
            return try? JSONSerialization.data(withJSONObject: ["text": text])
        case .discord:
            return try? JSONSerialization.data(withJSONObject: ["content": String(text.prefix(2000))])
        case .ntfy, .json:
            return nil
        }
    }

    /// "Received 2 files" and "Request: Logs", the notification's lines.
    static func headline(count: Int, title: String) -> (title: String, source: String) {
        (
            count == 1 ? String(localized: "Received 1 file") : String(localized: "Received \(count) files"),
            FileRequests.sourceLabel(title: title)
        )
    }

    /// The message text: the headline, then a line per file (name, link)
    /// and its sender's message, quoted.
    static func text(count: Int, title: String, files: [File]) -> String {
        let head = headline(count: count, title: title)
        var lines = ["\(head.title) - \(head.source)"]
        for file in files {
            lines.append(file.url.map { "\(file.name): \($0)" } ?? file.name)
            if let note = file.note { lines.append("\u{201C}\(note)\u{201D}") }
        }
        return lines.joined(separator: "\n")
    }

    /// The request to send. `now` is the generic payload's `at`.
    static func urlRequest(url urlString: String, request: FileRequest, files: [File], now: Date = .now) -> URLRequest? {
        guard let url = URL(string: urlString) else { return nil }
        var urlRequest = URLRequest(url: url, timeoutInterval: timeout)
        urlRequest.httpMethod = "POST"
        let message = text(count: files.count, title: request.title, files: files)
        switch kind(of: urlString) {
        case .ntfy:
            urlRequest.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
            // Header values must be Latin-1; ntfy reads RFC 2047 words.
            urlRequest.setValue(encodedHeader(headline(count: files.count, title: request.title).title), forHTTPHeaderField: "Title")
            urlRequest.setValue("inbox_tray", forHTTPHeaderField: "Tags")
            urlRequest.httpBody = Data(message.utf8)
        case .slack:
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try? JSONSerialization.data(withJSONObject: ["text": message])
        case .discord:
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // Discord stops at 2000 characters.
            urlRequest.httpBody = try? JSONSerialization.data(withJSONObject: ["content": String(message.prefix(2000))])
        case .json:
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: [String: Any] = [
                "event": "request.files",
                "text": message,
                "request": ["id": request.id, "title": request.title, "link": request.link],
                "files": files.map { file -> [String: Any] in
                    var object: [String: Any] = ["name": file.name, "size": file.size]
                    if let url = file.url { object["url"] = url }
                    if let note = file.note { object["note"] = note }
                    return object
                },
                "at": SharePages.isoDate(now),
            ]
            urlRequest.httpBody = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        }
        return urlRequest
    }

    /// ASCII as is, anything else as an RFC 2047 encoded word.
    static func encodedHeader(_ value: String) -> String {
        if value.allSatisfy({ $0.isASCII && !$0.isNewline }) { return value }
        return "=?UTF-8?B?\(Data(value.utf8).base64EncodedString())?="
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private static let log = Logger(subsystem: "com.getaktar.mac", category: "RequestWebhook")

    /// Sends it once; the outcome is only logged.
    static func send(url: String, request: FileRequest, files: [File]) async {
        guard !files.isEmpty, let urlRequest = urlRequest(url: url, request: request, files: files) else { return }
        do {
            let (_, response) = try await session.data(for: urlRequest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if !(200..<300).contains(status) {
                log.error("Notify URL answered \(status) for request \(request.id, privacy: .public)")
            }
        } catch {
            log.error("Notify URL failed for request \(request.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
