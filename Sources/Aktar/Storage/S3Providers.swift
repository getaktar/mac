import Foundation

/// S3-compatible services offered under Other S3-Compatible
/// (docs/s3-providers.json, bundled; docs/s3-providers.md). Picking one
/// fills in the endpoint, region, addressing and public URL; the
/// destination stays `.customS3` with `s3Provider` set, so versions without
/// the list still read it as a plain S3-compatible destination.
struct S3ProviderPreset: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// May contain `{region}`.
    let endpoint: String
    /// Empty: one endpoint for every region.
    let regions: [String]
    let defaultRegion: String
    let pathStyle: Bool
    /// May contain `{bucket}` and `{region}`; nil when buckets can't be
    /// public through the S3 endpoint (use temporary links or a CDN).
    let publicURL: String?
    /// Whether the service takes bucket lifecycle rules (Delete after).
    let lifecycle: Bool
    /// "yes", "limited" (only some accounts) or "no".
    let publicBuckets: String
    let docs: String
    /// Approximate list price (docs/library.md, "Price data"); nil when
    /// unknown. Older files don't have it.
    var price: StoragePrice? = nil

    func endpoint(region: String) -> String {
        endpoint.replacingOccurrences(of: "{region}", with: region)
    }

    /// Nil without a public URL or a bucket name yet.
    func publicURL(bucket: String, region: String) -> String? {
        let bucket = bucket.trimmingCharacters(in: .whitespaces)
        guard let publicURL, !bucket.isEmpty else { return nil }
        return publicURL.replacingOccurrences(of: "{bucket}", with: bucket).replacingOccurrences(of: "{region}", with: region)
    }
}

enum S3Providers {
    private struct File: Decodable {
        let providers: [S3ProviderPreset]
    }

    /// The price parts of the file: `pricesAsOf` and the built-in presets'
    /// prices, keyed by `ProviderPreset` raw value (null: unknown).
    struct PriceFile: Decodable {
        var pricesAsOf: String?
        var presetPrices: [String: StoragePrice?]?
    }

    private static let bundledData: Data? = {
        guard let url = Bundle.main.url(forResource: "s3-providers", withExtension: "json")
            ?? Bundle(for: BundleToken.self).url(forResource: "s3-providers", withExtension: "json") else { return nil }
        return try? Data(contentsOf: url)
    }()

    /// The bundled list; empty if it can't be read (the form then only
    /// offers typing the endpoint, as before).
    static let all: [S3ProviderPreset] = bundledData.map(decode) ?? []

    static let prices: PriceFile = bundledData.flatMap { try? JSONDecoder().decode(PriceFile.self, from: $0) } ?? PriceFile()

    static func decode(_ data: Data) -> [S3ProviderPreset] {
        (try? JSONDecoder().decode(File.self, from: data).providers) ?? []
    }

    static func find(_ id: String?) -> S3ProviderPreset? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }

    private final class BundleToken {}
}

extension DestinationConfig {
    /// The provider as lists show it: the S3-compatible service picked for
    /// an Other S3-Compatible destination, else the preset's name.
    var providerDisplayName: String {
        if preset == .customS3, let provider = S3Providers.find(s3Provider) { return provider.name }
        if preset == .customHTTP, let provider = UploadProviders.find(uploadProvider) { return provider.name }
        return preset.displayName
    }
}
