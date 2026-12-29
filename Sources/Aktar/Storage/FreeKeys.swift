import Foundation

/// Names for files that are dropped into a bucket's folder: each keeps its
/// own unless it's taken, then " 2", " 3" are tried. Asking the storage
/// about every name takes a request each, one after the other, so a dropped
/// folder of 500 files used to wait a minute before it started. A listing
/// tells which names are certainly free; the rest are still asked for one by
/// one, since a listing can't say whether two spellings are the same file.
struct FreeKeys: Sendable {
    struct File: Equatable, Sendable {
        /// Key prefix ending in "/", or "" for the bucket's root.
        let folder: String
        let name: String
    }

    let list: @Sendable (_ prefix: String) async throws -> BucketListing
    let exists: @Sendable (_ key: String) async throws -> Bool

    /// Fewer files than this in a folder are asked for without a listing.
    static let listedFrom = 8
    private static let requestsAtOnce = 4

    init(
        list: @escaping @Sendable (String) async throws -> BucketListing,
        exists: @escaping @Sendable (String) async throws -> Bool
    ) {
        self.list = list
        self.exists = exists
    }

    init(storage: any StorageBackend) {
        self.init(
            list: { try await storage.list(prefix: $0, continuationToken: nil) },
            exists: { try await storage.objectExists(key: $0) }
        )
    }

    /// One key per file, in order, none of them in `claimed` or taken.
    /// `root` is the folder in the bucket all files go under when a folder
    /// was dropped: usually it's new, and nothing in it has to be checked.
    func keys(for files: [File], root: String? = nil, claimed: Set<String> = []) async throws -> [String] {
        let certain = await names(in: files, root: root)
        let unsure = Set(files.filter { !certain.isFree($0.name, in: $0.folder) }.map { $0.folder + $0.name })
        let taken = try await taken(among: unsure.subtracting(claimed))

        var claimed = claimed
        var result: [String] = []
        for file in files {
            let base = (file.name as NSString).deletingPathExtension
            let ext = (file.name as NSString).pathExtension
            var name = file.name
            var counter = 2
            var isTaken = taken.contains(file.folder + name)
            while claimed.contains(file.folder + name) || isTaken, counter < 1000 {
                name = Self.numbered(base, ext, counter)
                counter += 1
                let key = file.folder + name
                if claimed.contains(key) || certain.isFree(name, in: file.folder) {
                    isTaken = false
                } else {
                    isTaken = try await exists(key)
                }
            }
            claimed.insert(file.folder + name)
            result.append(file.folder + name)
        }
        return result
    }

    static func numbered(_ base: String, _ ext: String, _ counter: Int) -> String {
        ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
    }

    /// What the listings showed.
    private struct Names {
        var isRootEmpty = false
        /// Folded names per folder that was listed to its end.
        var byFolder: [String: Set<String>] = [:]

        func isFree(_ name: String, in folder: String) -> Bool {
            // Hidden files are left out of some storages' listings.
            guard !name.hasPrefix("."), !folder.hasPrefix("."), !folder.contains("/.") else { return false }
            if isRootEmpty { return true }
            guard let names = byFolder[folder] else { return false }
            return !names.contains(FreeKeys.folded(name))
        }
    }

    /// Some storages (a Windows server, most Macs) don't tell cases or
    /// Unicode forms apart.
    private static func folded(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private func names(in files: [File], root: String?) async -> Names {
        var names = Names()
        if let root, files.count > 1, let listing = try? await list(root),
           listing.folders.isEmpty, listing.objects.isEmpty, listing.nextContinuationToken == nil {
            names.isRootEmpty = true
            return names
        }
        let folders = Dictionary(grouping: files, by: \.folder).filter { $0.value.count >= Self.listedFrom }.keys.sorted()
        let listings = await atOnce(folders) { folder in try? await list(folder) }
        for (folder, listing) in zip(folders, listings) {
            // More than a page: asking for the names is cheaper.
            guard let listing, listing.nextContinuationToken == nil else { continue }
            names.byFolder[folder] = Set((listing.objects.map(\.key) + listing.folders.map { String($0.dropLast()) }).map {
                Self.folded(String($0.dropFirst(folder.count)))
            })
        }
        return names
    }

    private func taken(among keys: Set<String>) async throws -> Set<String> {
        let keys = Array(keys)
        let answers = await atOnce(keys) { key in
            do { return Result<Bool, Error>.success(try await exists(key)) } catch { return .failure(error) }
        }
        var taken = Set<String>()
        for (key, answer) in zip(keys, answers) where try answer.get() { taken.insert(key) }
        return taken
    }

    /// `work` on each item, a few at a time, the results in order.
    private func atOnce<Item: Sendable, Value: Sendable>(
        _ items: [Item], _ work: @escaping @Sendable (Item) async -> Value
    ) async -> [Value] {
        await withTaskGroup(of: (Int, Value).self) { group in
            var values = [Value?](repeating: nil, count: items.count)
            var next = 0
            func start() {
                guard next < items.count else { return }
                let index = next
                let item = items[index]
                next += 1
                group.addTask { (index, await work(item)) }
            }
            for _ in 0..<Self.requestsAtOnce { start() }
            for await (index, value) in group {
                values[index] = value
                start()
            }
            return values.compactMap { $0 }
        }
    }
}
