import Foundation

/// docs/capture-and-instant-links.md, "Retry after editing the
/// destination": where a failed or waiting upload goes when it starts
/// again, and whether the link it copied early still holds there.
enum RetryDestination {
    /// Its destination as it's set up now (the snapshot when it was
    /// removed), and whether its copied link still opens the file there.
    static func plan(snapshot: DestinationConfig, destinations: [DestinationConfig], earlyLink: EarlyLink?) -> (destination: DestinationConfig, keepsEarlyLink: Bool) {
        guard let current = destinations.first(where: { $0.id == snapshot.id }) else { return (snapshot, true) }
        return (current, earlyLink?.stillMatches(current) ?? true)
    }
}

extension EarlyLink {
    /// Whether this copied link is still the one an upload to its key
    /// would get from `destination` as it's set up now: the public link (or
    /// the share page's) for the same key, or a temporary link to the same
    /// object, compared without its signature. What a short link points
    /// at is `link`, so a short link follows it.
    func stillMatches(_ destination: DestinationConfig) -> Bool {
        guard destination.capabilities.keys else { return false }
        let key = pageKey ?? objectKey
        let signs = destination.temporaryLink != nil && destination.capabilities.temporaryLinks
        guard signs == (temporaryExpiresAt != nil) else { return false }
        let expected: URL? = signs
            ? try? S3Provider.endpointURL(config: destination, objectKey: key)
            : PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: key)
        guard let expected else { return false }
        return Self.unsigned(link) == Self.unsigned(expected)
    }

    private static func unsigned(_ url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.query = nil
        components.fragment = nil
        components.host = components.host?.lowercased()
        return components.url?.absoluteString
    }
}
