import Foundation

/// When something that follows many small changes is due: once they've been
/// quiet for a moment, and while they keep coming at least every so often.
struct ChangeDebounce: Sendable {
    let quiet: Duration
    let most: Duration
    private var first: ContinuousClock.Instant?
    private var last: ContinuousClock.Instant?

    init(quiet: Duration, most: Duration) {
        self.quiet = quiet
        self.most = most
    }

    /// Nil when nothing changed since the last `take`.
    var due: ContinuousClock.Instant? {
        guard let first, let last else { return nil }
        return min(last + quiet, first + most)
    }

    mutating func changed(at now: ContinuousClock.Instant = .now) {
        first = first ?? now
        last = now
    }

    /// The work starts: what changes from now on is for the next one.
    mutating func take() {
        first = nil
        last = nil
    }
}
