import XCTest

/// The S3-compatible services under Other S3-Compatible (docs/s3-providers.json).
final class S3ProvidersTests: XCTestCase {
    func testBundledListReads() {
        let all = S3Providers.all
        XCTAssertGreaterThanOrEqual(all.count, 13)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "ids are unique")
        for provider in all {
            XCTAssertTrue(provider.endpoint.hasPrefix("https://"), provider.id)
            XCTAssertTrue(provider.regions.isEmpty || provider.regions.contains(provider.defaultRegion), provider.id)
            XCTAssertEqual(provider.endpoint.contains("{region}"), !provider.regions.isEmpty, "\(provider.id): a region list goes with a {region} endpoint")
            XCTAssertTrue(["yes", "limited", "no"].contains(provider.publicBuckets), provider.id)
            XCTAssertEqual(provider.publicURL == nil, provider.publicBuckets == "no", provider.id)
            XCTAssertNotNil(URL(string: provider.docs), provider.id)
        }
    }

    func testFillsTemplates() throws {
        let hetzner = try XCTUnwrap(S3Providers.find("hetzner"))
        XCTAssertEqual(hetzner.endpoint(region: "hel1"), "https://hel1.your-objectstorage.com")
        XCTAssertEqual(hetzner.publicURL(bucket: " shots ", region: "hel1"), "https://shots.hel1.your-objectstorage.com")
        XCTAssertNil(hetzner.publicURL(bucket: "", region: "hel1"))
        let storj = try XCTUnwrap(S3Providers.find("storj"))
        XCTAssertNil(storj.publicURL(bucket: "b", region: storj.defaultRegion))
        XCTAssertTrue(storj.pathStyle)
        XCTAssertNil(S3Providers.find("nope"))
        XCTAssertNil(S3Providers.find(nil))
    }

    func testDisplayName() throws {
        var config = DestinationConfig(
            name: "N", preset: .customS3, endpoint: "https://s3.eu-central-1.wasabisys.com", region: "eu-central-1", bucket: "b",
            publicBaseURL: "https://p.example.com", objectPathTemplate: "{uuid}.{ext}", forcePathStyle: false, isDefault: false
        )
        XCTAssertEqual(config.providerDisplayName, ProviderPreset.customS3.displayName)
        config.s3Provider = "wasabi"
        XCTAssertEqual(config.providerDisplayName, "Wasabi")
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(DestinationConfig.self, from: data).s3Provider, "wasabi")
    }
}
