import Foundation

/// Services that are a custom uploader with a fixed request
/// (docs/upload-providers.json, bundled; docs/more-destinations.md,
/// "Upload provider list"). Picking one fills in the request; the
/// destination stays `.customHTTP` with `uploadProvider` set, so an app
/// without the list reads it as a plain custom uploader.
struct UploadProvider: Decodable, Identifiable, Sendable {
    struct Token: Decodable, Sendable {
        let label: String
        let required: Bool
        let help: String?
    }

    let id: String
    let name: String
    let endpoint: String
    let httpUploader: HTTPUploader
    let token: Token?
    /// MIME types, `image/*` style; nil or empty takes anything.
    let accepts: [String]?
    let maxBytes: Int64?
    let notes: [String]?
    let docs: String?

    /// Whether the service takes a file of `contentType`.
    func accepts(contentType: String) -> Bool {
        guard let accepts, !accepts.isEmpty else { return true }
        let type = contentType.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        return accepts.contains { pattern in
            let pattern = pattern.lowercased()
            if pattern.hasSuffix("/*") { return type.hasPrefix(String(pattern.dropLast(1))) }
            return type == pattern
        }
    }

    /// Why a file of `contentType` and `size` can't go here, or nil.
    func problem(contentType: String, size: Int64) -> String? {
        if !accepts(contentType: contentType) {
            if accepts == ["image/*"] { return String(localized: "\(name) takes only images.") }
            return String(localized: "\(name) doesn\u{2019}t take this kind of file.")
        }
        if let maxBytes, size > maxBytes {
            let limit = ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file)
            return String(localized: "\(name) takes files up to \(limit).")
        }
        return nil
    }

    /// A new destination for this service, with its request.
    func config(name: String? = nil, id: UUID = UUID()) -> DestinationConfig {
        DestinationConfig(
            id: id, name: name ?? self.name, preset: .customHTTP, endpoint: endpoint, region: "", bucket: "",
            publicBaseURL: "", objectPathTemplate: "{filename}.{ext}", forcePathStyle: false, isDefault: false,
            httpUploader: httpUploader, uploadProvider: self.id
        )
    }
}

enum UploadProviders {
    private struct File: Decodable {
        let schemaVersion: Int
        let providers: [UploadProvider]
    }

    /// The bundled list; empty if it can't be read.
    static let all: [UploadProvider] = {
        guard let url = Bundle.main.url(forResource: "upload-providers", withExtension: "json")
            ?? Bundle(for: BundleToken.self).url(forResource: "upload-providers", withExtension: "json"),
            let data = try? Data(contentsOf: url) else { return [] }
        return decode(data)
    }()

    /// Schema 1 only: a newer file this app can't read gives no providers.
    static func decode(_ data: Data) -> [UploadProvider] {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.schemaVersion == 1 else { return [] }
        return file.providers
    }

    static func find(_ id: String?) -> UploadProvider? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }

    static var imgur: UploadProvider? { find("imgur") }

    private final class BundleToken {}
}
