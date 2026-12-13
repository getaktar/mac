import Foundation

// E4 (docs/aktar-edge.md, "Comments and reactions on share pages"): a share
// page's comments and reactions as the Worker keeps them, and which pages
// get them. Off for every page until the owner turns them on for it.

/// `GET pages` / `PUT pages`: one page's settings and its reaction counts.
struct EdgePageSettings: Equatable, Sendable {
    var page: String
    var comments: Bool
    var reactions: Bool
    /// Emoji to count; emoji nobody used are left out.
    var reactionCounts: [String: Int]

    init(page: String, comments: Bool, reactions: Bool, reactionCounts: [String: Int] = [:]) {
        self.page = page
        self.comments = comments
        self.reactions = reactions
        self.reactionCounts = reactionCounts
    }

    init(_ object: [String: Any], page: String) {
        self.page = object["page"] as? String ?? page
        comments = object["comments"] as? Bool ?? false
        reactions = object["reactions"] as? Bool ?? false
        var counts: [String: Int] = [:]
        for (emoji, value) in object["reactionCounts"] as? [String: Any] ?? [:] {
            if let count = (value as? NSNumber)?.intValue, count > 0 { counts[emoji] = count }
        }
        reactionCounts = counts
    }

    /// Comments and reactions go together in the apps (one toggle).
    var isOn: Bool { comments || reactions }

    /// The counts in the widget's order, then any emoji this version
    /// doesn't know.
    var orderedReactions: [(emoji: String, count: Int)] {
        let known = EdgeFeedback.emoji.compactMap { emoji in reactionCounts[emoji].map { (emoji, $0) } }
        let others = reactionCounts.keys.filter { !EdgeFeedback.emoji.contains($0) }.sorted().map { ($0, reactionCounts[$0] ?? 0) }
        return known + others
    }
}

/// A comment on a share page; `at` is Unix seconds.
struct EdgeComment: Equatable, Identifiable, Sendable {
    let id: Int
    let name: String
    let body: String
    let at: Int

    init(id: Int, name: String, body: String, at: Int) {
        self.id = id
        self.name = name
        self.body = body
        self.at = at
    }

    init?(_ object: [String: Any]) {
        guard let id = (object["id"] as? NSNumber)?.intValue else { return nil }
        self.init(
            id: id,
            name: object["name"] as? String ?? "",
            body: object["body"] as? String ?? "",
            at: (object["at"] as? NSNumber)?.intValue ?? 0
        )
    }

    var date: Date { Date(timeIntervalSince1970: TimeInterval(at)) }
}

enum EdgeFeedback {
    /// The reactions the widget offers, in its order.
    static let emoji = ["👍", "❤️", "😂", "🎉", "😮", "👀"]

    /// Pages that can have comments: a file's or a gallery's own page.
    /// Encrypted pages, closed pages and file request pages don't.
    static func canHaveFeedback(_ kind: SharePage.Kind) -> Bool {
        switch kind {
        case .file, .gallery, .text: true
        case .encrypted, .request, .closed: false
        }
    }

    /// Whether a page written now on this destination gets comments and
    /// reactions turned on: the destination has Edge with its default on.
    static func turnsOn(_ kind: SharePage.Kind, pageKey: String, edge: EdgeSettings?) -> Bool {
        guard let edge, edge.comments == true, canHaveFeedback(kind) else { return false }
        return pageKey.hasSuffix(".html")
    }

    /// `edge.url + "/" + the page key`: the page served through the Worker.
    static func edgePageLink(edge: EdgeSettings, pageKey: String) -> URL? {
        URL(string: EdgeLimits.link(base: edge.url, key: pageKey))
    }

    /// What to copy for a new page with comments on. In workers.dev mode the
    /// bucket's own link would skip the Worker and show no comments, so the
    /// page's Edge link is copied instead. Nil keeps the usual link.
    static func copiedPageLink(edge: EdgeSettings?, pageKey: String, commentsOn: Bool) -> URL? {
        guard let edge, edge.mode == .workersDev, commentsOn else { return nil }
        return edgePageLink(edge: edge, pageKey: pageKey)
    }

    /// A comment as a notification shows it: one line, at most 100
    /// characters, an ellipsis when cut.
    static func snippet(_ text: String, limit: Int = 100) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard line.count > limit else { return line }
        return String(line.prefix(limit)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }
}

extension EdgeClient {
    /// `GET pages?page=`: the page's settings (off when it has none).
    func page(_ page: String) async throws -> EdgePageSettings {
        let object = try await send("GET", "_aktar/v1/admin/pages?page=\(Self.queryValue(page))") ?? [:]
        return EdgePageSettings(object, page: page)
    }

    /// `PUT pages`: comments and reactions on or off together.
    @discardableResult
    func setPage(_ page: String, on: Bool) async throws -> EdgePageSettings {
        let object = try await send("PUT", "_aktar/v1/admin/pages", body: ["page": page, "comments": on, "reactions": on]) ?? [:]
        return EdgePageSettings(object, page: page)
    }

    /// `GET comments?page=`: oldest first.
    func comments(page: String) async throws -> [EdgeComment] {
        let object = try await send("GET", "_aktar/v1/admin/comments?page=\(Self.queryValue(page))") ?? [:]
        return (object["comments"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(EdgeComment.init) }
    }

    /// `DELETE comments?id=`.
    func deleteComment(id: Int) async throws {
        _ = try await send("DELETE", "_aktar/v1/admin/comments?id=\(id)")
    }
}

// MARK: - Local API

/// What the local API's comments routes need from the Worker, so the
/// routes can be tested with a fake.
protocol EdgeFeedbackAdmin: Sendable {
    func page(_ page: String) async throws -> EdgePageSettings
    func setPage(_ page: String, on: Bool) async throws -> EdgePageSettings
    func comments(page: String) async throws -> [EdgeComment]
    func deleteComment(id: Int) async throws
    /// Whether the Worker has a Turnstile secret (`GET status`'s config).
    func hasTurnstileSecret() async throws -> Bool
}

extension EdgeClient: EdgeFeedbackAdmin {
    func hasTurnstileSecret() async throws -> Bool {
        try await status().config.hasTurnstileSecret
    }
}

/// `GET`, `PUT /v1/uploads/{id}/comments` and
/// `DELETE /v1/uploads/{id}/comments/{commentId}` (docs/aktar-edge.md,
/// "Local API and CLI"), apart from finding the record.
enum EdgeCommentsAPI {
    static let noEdge = "This upload's destination has no Aktar Edge."
    static let noPage = "This upload has no share page."
    static let badEnabled = "enabled must be true or false."
    static let badCommentID = "commentId must be a whole number."

    /// The answer: a JSON body for 200, or a status and an error message.
    enum Outcome {
        case ok(Data)
        case problem(Int, String)
    }

    /// `{"enabled", "turnstile", "reactions", "comments"}`.
    struct Reply: Sendable {
        struct Comment: Encodable, Sendable, Equatable {
            let id: Int
            let name: String
            let body: String
            let at: Date
        }

        let enabled: Bool
        let turnstile: Bool
        /// In the widget's order, then emoji this version doesn't know.
        let reactions: [(emoji: String, count: Int)]
        let comments: [Comment]

        /// Written by hand: JSONEncoder doesn't keep a dictionary's order,
        /// and `reactions` is in the widget's order.
        func jsonData() throws -> Data {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            func text(_ value: some Encodable) throws -> String {
                String(decoding: try encoder.encode(value), as: UTF8.self)
            }
            let counts = try reactions.map { try text($0.emoji) + ":" + String($0.count) }.joined(separator: ",")
            let json = "{\"enabled\":\(enabled),\"turnstile\":\(turnstile),\"reactions\":{\(counts)},\"comments\":\(try text(comments))}"
            return Data(json.utf8)
        }
    }

    /// The page the routes work on: the record's share page (the gallery's
    /// page for a gallery record), or why there's none.
    static func pageKey(hasEdge: Bool, sharePageKey: String?, isEncrypted: Bool) -> Result<String, Problem> {
        guard hasEdge else { return .failure(Problem(status: 404, message: noEdge)) }
        guard let sharePageKey, sharePageKey.hasSuffix(".html"), !isEncrypted else {
            return .failure(Problem(status: 400, message: noPage))
        }
        return .success(sharePageKey)
    }

    struct Problem: Error, Equatable {
        let status: Int
        let message: String
    }

    /// `PUT`'s body: `{"enabled": true|false}`.
    static func enabled(body: Data) -> Bool? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let number = object["enabled"] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    /// The comment id in the path.
    static func commentID(_ raw: String) -> Int? {
        guard !raw.isEmpty, raw.allSatisfy(\.isASCII), let id = Int(raw), id >= 0 else { return nil }
        return id
    }

    static func get(_ admin: some EdgeFeedbackAdmin, page: String) async -> Outcome {
        do {
            let settings = try await admin.page(page)
            return .ok(try await reply(admin, settings: settings, page: page).jsonData())
        } catch {
            return failure(error)
        }
    }

    static func put(_ admin: some EdgeFeedbackAdmin, page: String, body: Data) async -> Outcome {
        guard let enabled = enabled(body: body) else { return .problem(400, badEnabled) }
        do {
            let settings = try await admin.setPage(page, on: enabled)
            return .ok(try await reply(admin, settings: settings, page: page).jsonData())
        } catch {
            return failure(error)
        }
    }

    static func delete(_ admin: some EdgeFeedbackAdmin, commentID raw: String) async -> Outcome {
        guard let id = commentID(raw) else { return .problem(400, badCommentID) }
        do {
            try await admin.deleteComment(id: id)
            return .ok(Data(#"{"ok":true}"#.utf8))
        } catch {
            return failure(error)
        }
    }

    private static func reply(_ admin: some EdgeFeedbackAdmin, settings: EdgePageSettings, page: String) async throws -> Reply {
        let comments = try await admin.comments(page: page)
        // False when the Worker can't say.
        let turnstile = (try? await admin.hasTurnstileSecret()) ?? false
        return Reply(
            enabled: settings.isOn,
            turnstile: turnstile,
            reactions: settings.orderedReactions,
            comments: comments.sorted { ($0.at, $0.id) < ($1.at, $1.id) }.map {
                Reply.Comment(id: $0.id, name: $0.name, body: $0.body, at: $0.date)
            }
        )
    }

    /// 503 with "Aktar Edge can't be reached right now." or the Worker's
    /// own message.
    static func failure(_ error: Error) -> Outcome {
        .problem(503, (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }
}
