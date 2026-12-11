import Foundation

/// What the widgets show (docs/checks-and-extras.md, part 6): the app
/// writes it to the App Group on every change, with 128 px PNG
/// thumbnails next to it; the widgets never use the network.
struct WidgetSnapshot: Codable, Equatable, Sendable {
    struct Upload: Codable, Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        var link: String
        var date: Date
        var destination: String
        /// `WidgetThumbnails/<id>.png` in the container, when there's one.
        var thumbnail: String?
    }

    struct Storage: Codable, Equatable, Sendable, Identifiable {
        var id: String
        var name: String
        /// Uploaded this month.
        var files: Int
        var bytes: Int64
        /// The month's estimated cost (Statistics), formatted; nil when the
        /// price is unknown.
        var cost: String?
    }

    static let fileName = "WidgetSnapshot.json"
    static let thumbnailFolder = "WidgetThumbnails"
    static let thumbnailPixels = 128
    /// The large widget's rows.
    static let maxRecent = 8

    var version = 1
    var updatedAt: Date
    var recent: [Upload]
    var storage: [Storage]
    /// Proof that a widget sent an aktar://widget link: a web page can't
    /// read the container.
    var token: String

    static var url: URL? { AktarAppGroup.container?.appendingPathComponent(fileName) }

    static func thumbnailURL(_ name: String) -> URL? {
        // Only a plain file name in the thumbnail folder.
        guard !name.contains("/"), !name.hasPrefix(".") else { return nil }
        return AktarAppGroup.container?.appendingPathComponent(thumbnailFolder, isDirectory: true).appendingPathComponent(name)
    }

    static func read() -> WidgetSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }

    func data() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    /// The Quick upload widget's buttons: `aktar://widget/<action>?token=`.
    enum Action: String, CaseIterable, Sendable {
        case paste, capture, record
    }

    static func link(_ action: Action, token: String) -> URL? {
        var components = URLComponents()
        components.scheme = "aktar"
        components.host = "widget"
        components.path = "/" + action.rawValue
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        return components.url
    }

    /// `aktar://widget/show?id=<record>`: a recent upload's thumbnail.
    static func showLink(id: String) -> URL? {
        var components = URLComponents()
        components.scheme = "aktar"
        components.host = "widget"
        components.path = "/show"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url
    }

    /// Bytes as the widget shows them.
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
