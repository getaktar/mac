import Foundation

/// Which waiting upload starts next, and whether there's room for it. The
/// desktop app follows the same rules:
///
/// - 3 at once, whatever they are.
/// - When all three are big, one more for a small file someone uploaded by
///   hand, so a screenshot doesn't wait for three videos. It goes ahead of
///   the big ones waiting.
/// - Up to 6 while everything going up is small and goes to S3-type
///   storage, where most of a small upload is waiting for the answer.
///
/// Small: not above the multipart threshold. Otherwise uploads start in
/// order, by hand before watched folders.
enum UploadSlots {
    static let normal = 3
    static let most = 6

    struct Load: Equatable, Sendable {
        var isSmall: Bool
        /// S3-type storage, and nothing on this Mac to convert first
        /// (six photos decoded at once would take a lot of memory).
        var canGoAlong: Bool
        /// Where it goes when its key is given rather than made (a file
        /// replaced, a watched file written over): two for one place never
        /// go at once because of an extra slot.
        var target: String?
    }

    enum Choice: Equatable, Sendable {
        /// Position in the queue of what was uploaded by hand.
        case manual(Int)
        case watched
    }

    static func next<Item>(manual: UploadQueue<Item>, watched: UploadQueue<Item>, running: [Load], load: (Item) -> Load) -> Choice? {
        let first: Choice = manual.isEmpty ? .watched : .manual(0)
        guard let item = manual.first ?? watched.first else { return nil }
        if running.count < normal { return first }
        guard running.count < most else { return nil }
        func isFree(_ load: Load) -> Bool {
            load.target == nil || !running.contains { $0.target == load.target }
        }
        if running.allSatisfy({ $0.isSmall && $0.canGoAlong }) {
            let next = load(item)
            return next.isSmall && next.canGoAlong && isFree(next) ? first : nil
        }
        if running.count == normal, running.allSatisfy({ !$0.isSmall }) {
            return manual.firstIndex { let next = load($0); return next.isSmall && isFree(next) }.map(Choice.manual)
        }
        return nil
    }
}

/// A first-in, first-out list whose first item goes in constant time.
struct UploadQueue<Item> {
    private var items: [Item] = []
    private var head = 0

    var isEmpty: Bool { head >= items.count }
    var first: Item? { isEmpty ? nil : items[head] }

    mutating func push(_ item: Item) {
        items.append(item)
    }

    /// Counted from the first one still waiting.
    func firstIndex(where matches: (Item) -> Bool) -> Int? {
        items[head...].firstIndex(where: matches).map { $0 - head }
    }

    @discardableResult
    mutating func remove(at index: Int = 0) -> Item? {
        guard index >= 0, head + index < items.count else { return nil }
        guard index == 0 else { return items.remove(at: head + index) }
        let item = items[head]
        head += 1
        // Drops what was taken once it's most of the array.
        if head > 256, head * 2 > items.count {
            items.removeFirst(head)
            head = 0
        }
        return item
    }
}

/// The keys uploads under way are going to. A name is free when the bucket
/// doesn't have it, but another upload of the same name may have been told
/// so a moment before and still be sending: the second one is numbered.
@MainActor
final class KeyClaims {
    private var owners: [String: UUID] = [:]

    private func id(_ key: String, _ storage: String) -> String { storage + "\u{0}" + key }

    /// False when another upload is going there.
    @discardableResult
    func claim(_ key: String, in storage: String, for upload: UUID) -> Bool {
        let id = id(key, storage)
        if let owner = owners[id], owner != upload { return false }
        owners[id] = upload
        return true
    }

    func release(_ key: String, in storage: String, for upload: UUID) {
        let id = id(key, storage)
        if owners[id] == upload { owners[id] = nil }
    }

    /// The upload ended, one way or another.
    func release(_ upload: UUID) {
        owners = owners.filter { $0.value != upload }
    }

    /// `key`, or "name 2.ext", "name 3.ext"... when it's taken, numbered the
    /// way the bucket browser numbers its uploads. It's claimed for `upload`
    /// before the bucket is asked, so two never get the same answer.
    func freeKey(_ key: String, in storage: String, for upload: UUID, exists: @Sendable (String) async throws -> Bool) async throws -> String {
        let directory = (key as NSString).deletingLastPathComponent
        let name = (key as NSString).lastPathComponent
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = key
        var counter = 2
        while counter < 1000 {
            if claim(candidate, in: storage, for: upload) {
                guard try await exists(candidate) else { break }
                release(candidate, in: storage, for: upload)
            }
            let numbered = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = directory.isEmpty ? numbered : directory + "/" + numbered
            counter += 1
        }
        return candidate
    }
}
