import Foundation
import os
import SwiftData

private let galleryLog = Logger(subsystem: "com.getaktar.mac", category: "Galleries")

/// Keeps gallery pages in step with their files (docs/share-pages.md, "When
/// a file of a gallery is deleted"): a file that's deleted or moved to the
/// trash leaves every gallery that lists it, and a restored one goes back to
/// its place. A page that can't be read or written stays as it was; that's
/// only logged, as the delete or restore itself is done by then.
@MainActor
final class GalleryKeeper {
    struct Host {
        let config: DestinationConfig
        let provider: any StorageBackend
    }

    /// What it needs of the app around it.
    struct Surroundings {
        /// Nil when the destination is gone.
        var destination: @MainActor (UUID) -> DestinationConfig?
        /// Its storage; nil when its keys are gone.
        var provider: @MainActor (DestinationConfig) -> (any StorageBackend)?
        /// The link to a key, as the destination copies links (public, or
        /// presigned).
        var link: @MainActor (_ key: String, Host) async throws -> URL
        /// Clears a page out of the destination's Cloudflare cache.
        var purge: @MainActor (_ pageKey: String, Host, _ title: String) async -> Void
        var template: String?
        var language: String
    }

    /// A file that's gone from its key, noted while its history entries are
    /// still there.
    struct LostFile {
        fileprivate let destinationID: UUID
        /// What a page may link it by (`GalleryPage.address`).
        fileprivate let addresses: Set<String>
        /// Its history entries; none for an object Aktar has none of.
        fileprivate let recordIDs: [UUID]
        /// The galleries its entries' links open, and the ones of those
        /// whose link is closed.
        fileprivate var own: Set<GalleryID>
        fileprivate let closed: Set<GalleryID>
        /// Other galleries that list it.
        fileprivate var others: Set<GalleryID>
        fileprivate let notedAt = Date.now
        /// When it went to the trash; nil when it's gone for good.
        var trashedAt: Date?
        /// Whether a gallery goes along with its last file: not when only
        /// this object was deleted (the bucket browser).
        var takesPage = true
    }

    /// A file that's back from the trash, by its history entry.
    struct RestoredFile {
        let recordID: UUID
        /// Where it was in the trash: its gallery may be next to it.
        let trashKey: String
    }

    private let context: ModelContext
    private let library: LibraryStore
    private let around: Surroundings

    init(context: ModelContext, library: LibraryStore, around: Surroundings) {
        self.context = context
        self.library = library
        self.around = around
    }

    // MARK: - What happened

    /// The file of a history entry, with the other entries of its key.
    func lost(_ record: UploadRecord, destination: DestinationConfig) -> LostFile {
        let others = destination.capabilities.keys ? context.uploads(key: record.objectKey, destinationID: record.destinationID) : []
        return lost([record] + others.filter { $0.id != record.id }, key: record.objectKey, destination: destination)
    }

    /// The object at `key`, with history entries or without.
    func lost(key: String, destination: DestinationConfig) -> LostFile {
        lost(context.uploads(key: key, destinationID: destination.id), key: key, destination: destination)
    }

    private func lost(_ records: [UploadRecord], key: String, destination: DestinationConfig) -> LostFile {
        LostFile(
            destinationID: destination.id,
            addresses: records.reduce(into: Self.addresses(ofKey: key, on: destination)) { $0.formUnion(addresses(of: $1)) },
            recordIDs: records.map(\.id),
            own: Set(records.compactMap(\.ownGallery)),
            closed: Set(records.filter { $0.sharePageClosed == true }.compactMap(\.ownGallery)),
            others: Set(records.flatMap(\.galleryPlaces).map(\.gallery))
        )
    }

    /// Once the file is gone and its history entries are deleted (or say
    /// it's in the trash).
    func update(lost file: LostFile) async {
        var file = file
        for new in made where new.finishedAt >= file.notedAt {
            if !new.uploads.isDisjoint(with: file.recordIDs) {
                file.own.insert(new.page)
            } else if file.recordIDs.isEmpty, new.page.destinationID == file.destinationID {
                // Only the page tells whether it lists an object without a history entry.
                file.others.insert(new.page)
            }
        }
        await update([.lost(file)])
    }

    /// Once files are back from the trash and their history entries say so.
    func update(restored files: [RestoredFile]) async { await update(files.map(Change.restored)) }

    /// Uploads in the trash are about to leave history: in their galleries
    /// the ones after them move up, so those still come back where they were.
    func closeGaps(leaving records: [UploadRecord]) {
        var gone: [GalleryID: [Int]] = [:]
        for place in records.flatMap(\.galleryPlaces) {
            if let index = place.index { gone[place.gallery, default: []].append(index) }
        }
        guard !gone.isEmpty else { return }
        let leaving = Set(records.map(\.id))
        for record in context.uploadsKeepingGalleryPlaces() where !leaving.contains(record.id) {
            for var place in record.galleryPlaces {
                guard let index = place.index, let before = gone[place.gallery]?.filter({ $0 < index }).count, before > 0 else { continue }
                place.index = index - before
                record.setGalleryPlace(place, in: place.gallery)
            }
        }
    }

    /// Several deletes or restores: each gallery is written once, when
    /// `work` is done.
    func together<T>(_ work: @MainActor () async throws -> T) async rethrows -> T {
        holds += 1
        do {
            let result = try await work()
            await release()
            return result
        } catch {
            await release()
            throw error
        }
    }

    private enum Change {
        case lost(LostFile)
        case restored(RestoredFile)
    }

    private var holds = 0
    private var held: [Change] = []

    private func release() async {
        holds -= 1
        guard holds == 0, !held.isEmpty else { return }
        let changes = held
        held = []
        await update(changes)
    }

    private func update(_ changes: [Change]) async {
        guard holds == 0 else {
            held += changes
            return
        }
        // Four galleries at a time.
        let works = work(for: changes)
        let lanes = (0..<4).map { lane in works.enumerated().filter { $0.offset % 4 == lane }.map(\.element) }.filter { !$0.isEmpty }
        let workers = lanes.map { lane in
            Task { @MainActor in
                for work in lane {
                    do {
                        try await exclusively(work.gallery) { try await write(work) }
                    } catch {
                        galleryLog.warning("Could not update a gallery: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
        for worker in workers { await worker.value }
    }

    /// What changed in one gallery.
    private struct Work {
        let gallery: GalleryID
        var lost: [LostFile] = []
        var restored: [RestoredFile] = []
    }

    private func work(for changes: [Change]) -> [Work] {
        var works: [Work] = []
        var indexes: [GalleryID: Int] = [:]
        func note(_ gallery: GalleryID, _ change: (inout Work) -> Void) {
            let index = indexes[gallery] ?? works.count
            if index == works.count {
                works.append(Work(gallery: gallery))
                indexes[gallery] = index
            }
            change(&works[index])
        }
        let shared = library.galleries().map { (id: $0.galleryID, members: Set($0.members)) }
        // One made in the bucket browser can list objects without a history
        // entry; only its page tells which.
        lazy var listingUnknown = Set(shared.filter { $0.members.contains { context.upload(id: $0) == nil } }.map(\.id))
        for change in changes {
            switch change {
            case .lost(let file):
                let listing = shared.filter { gallery in
                    file.recordIDs.isEmpty
                        ? gallery.id.destinationID == file.destinationID && listingUnknown.contains(gallery.id)
                        : !gallery.members.isDisjoint(with: file.recordIDs)
                }
                for gallery in file.own.union(file.others).union(listing.map(\.id)) { note(gallery) { $0.lost.append(file) } }
            case .restored(let file):
                // Not one that's in the trash again.
                guard let record = context.upload(id: file.recordID), record.trashedAt == nil else { continue }
                var galleries = Set(record.galleryPlaces.map(\.gallery))
                if let own = record.ownGallery { galleries.insert(own) }
                // Deleted within the same `together`: its places aren't kept yet.
                galleries.formUnion(works.filter { $0.lost.contains { $0.recordIDs.contains(record.id) } }.map(\.gallery))
                for gallery in galleries { note(gallery) { $0.restored.append(file) } }
            }
        }
        return works
    }

    // MARK: - One page at a time

    private var busy: Set<GalleryID> = []
    private var waiting: [GalleryID: [CheckedContinuation<Void, Never>]] = [:]

    /// Whatever reads a gallery's page and writes it back, or takes it away,
    /// does it alone: two at once would undo each other. Not to be nested
    /// for the same gallery.
    func exclusively<T>(_ gallery: GalleryID, _ work: @MainActor () async throws -> T) async rethrows -> T {
        if busy.contains(gallery) {
            await withCheckedContinuation { waiting[gallery, default: []].append($0) }
        } else {
            busy.insert(gallery)
        }
        defer {
            if let next = waiting[gallery]?.first {
                waiting[gallery]?.removeFirst()
                next.resume()
            } else {
                waiting[gallery] = nil
                busy.remove(gallery)
            }
        }
        return try await work()
    }

    // MARK: - A new page

    /// The files of a group that its page lists, once the last one is done:
    /// without the ones deleted while the others were still going. One only
    /// removed from history is still in the bucket, so it stays, and so does
    /// one the bucket can't be asked about.
    func notDeleted(_ entries: [GalleryEntry], provider: any StorageBackend) async -> [GalleryEntry] {
        var isThere: [String: Bool] = [:]
        func isUnknown(_ entry: GalleryEntry) -> Bool {
            guard isThere[entry.objectKey] == nil, let id = entry.recordID else { return false }
            return context.upload(id: id) == nil
        }
        while let entry = entries.first(where: isUnknown) {
            isThere[entry.objectKey] = (try? await provider.objectExists(key: entry.objectKey)) ?? true
        }
        // History is read after the waits: another delete may be over by then.
        return entries.filter { entry in
            guard let record = entry.recordID.flatMap(context.upload(id:)) else { return isThere[entry.objectKey] ?? true }
            return record.trashedAt == nil
        }
    }

    /// A page and the uploads put on it: a delete that began before it was
    /// there doesn't know of it.
    private final class Made {
        let page: GalleryID
        let uploads: Set<UUID>
        var finishedAt = Date.distantFuture

        init(_ page: GalleryID, of uploads: [UUID]) {
            self.page = page
            self.uploads = Set(uploads)
        }
    }

    private var made: [Made] = []

    /// `write` puts uploads on a gallery's page, a new one or not, and notes
    /// it: on the uploads, or in the library (Share as Gallery). One deleted
    /// meanwhile comes off the page after that, as from any other.
    func make<T>(_ page: GalleryID, of uploads: [UUID], _ write: @MainActor () async throws -> T) async rethrows -> T {
        // No delete takes an hour.
        made.removeAll { $0.finishedAt.timeIntervalSinceNow < -3600 }
        let new = Made(page, of: uploads)
        made.append(new)
        defer { new.finishedAt = .now }
        return try await exclusively(page, write)
    }

    // MARK: - Writing a page

    private func write(_ work: Work) async throws {
        let id = work.gallery
        guard let host = host(id.destinationID), let template = around.template else { return }
        // Made with Share as Gallery; nil for an upload group's.
        let shared = library.galleries().first { $0.galleryID == id }
        let owners = context.uploads(sharePageKey: id.pageKey, destinationID: id.destinationID)
        if shared == nil, owners.isEmpty, work.lost.contains(where: { $0.own.contains(id) }) {
            await removePage(id, with: work.lost.filter { $0.own.contains(id) }, host: host)
            return
        }

        let isClosed = shared.map { $0.closed == true } ?? owners.contains { $0.sharePageClosed == true }
        var key = isClosed ? SharePages.closedKey(of: id.pageKey) : id.pageKey
        var page = try await read(key, host: host)
        var cameBack = false
        if page == nil, shared == nil, filesBack(in: work).contains(where: { $0.ownGallery == id }) {
            cameBack = try await bringPageBack(id, besides: work.restored.map(\.trashKey) + filesAway(in: work).compactMap(\.trashKey), host: host)
            page = try await read(key, host: host)
        }
        // After the waits: history may have let go of an entry meanwhile.
        let back = filesBack(in: work), away = filesAway(in: work)
        var reopens = false
        if page == nil, let shared, isClosed, back.contains(where: { $0.galleryPlace(in: id)?.entry != nil }) {
            // Its last file went and is back: the page is made again, its
            // link open unless it was closed before that.
            page = GalleryPage(SharePage(kind: .gallery, lang: around.language, created: shared.createdAt, expires: shared.expiresAt, files: [])
                .styled(with: host.config.pageTheme))
            reopens = back.contains { $0.galleryPlace(in: id)?.closed == true }
            if reopens { key = id.pageKey }
        }
        guard var page, !page.isExpired() else { return }

        let old = page.entries
        var files = GalleryFiles(shown: old, away: places(of: away + back, in: id))
        for file in work.lost {
            files.take(file.addresses, into: file.trashedAt == nil ? nil : holder(of: file, in: id, shared: shared))
        }
        // In the trash and still listed: the page went there with them.
        // Unless it did, an upload that has the key now is the one it lists.
        for record in away where cameBack || context.uploads(key: record.objectKey, destinationID: record.destinationID).isEmpty {
            files.take(addresses(of: record), into: record.id)
        }
        let backIDs = back.map(\.id)
        for record in backIDs.lazy.compactMap(context.upload(id:)) {
            if files.shows(addresses(of: record)) {
                files.forget(record.id)
            } else if let entry = files.entry(away: record.id) {
                files.putBack(record.id, as: await restored(entry, of: record))
            }
        }
        // Deleted on another device, which kept its place there: last, and
        // after the ones above, as a file can have several history entries.
        for record in backIDs.lazy.compactMap(context.upload(id:)) where record.ownGallery == id && !files.shows(addresses(of: record)) {
            let recordID = record.id
            if let entry = await entry(for: record) { files.append(entry, record: recordID) }
        }

        page.entries = files.shown
        let isChanged = page.entries.map(\.json) != old.map(\.json)
        if isChanged {
            if page.entries.isEmpty {
                // An upload group's page goes with its uploads, not before.
                guard let shared else { return }
                try await closeEmpty(shared, isClosed: isClosed, host: host, template: template)
            } else {
                try await SharePagePublisher.write(page, key: key, provider: host.provider, template: template)
                if reopens, let shared { library.setGalleryClosed(shared, closed: false) }
            }
            if let shared { updateMembers(of: shared, from: old, to: files, lost: work.lost) }
        }

        let closesNow = page.entries.isEmpty && !isClosed
        for (index, item) in files.items.enumerated() where item.isAway {
            guard let record = item.record.flatMap(context.upload(id:)) else { continue }
            record.setGalleryPlace(GalleryPlace(gallery: id, index: index, entry: item.entry.json, closed: closesNow ? true : nil), in: id)
        }
        for record in backIDs.compactMap(context.upload(id:)) where files.shows(addresses(of: record)) {
            record.markShown(in: id, isMember: shared != nil)
        }
        try? context.save()

        if isChanged, key == id.pageKey { await around.purge(id.pageKey, host, page.filesTitle) }
    }

    /// The files of a gallery that belong on its page again: restored now,
    /// or while the page couldn't be written or was still in the trash
    /// (they kept their place).
    private func filesBack(in work: Work) -> [UploadRecord] {
        let restored = work.restored.compactMap { context.upload(id: $0.recordID) }.filter { $0.trashedAt == nil }
        return restored + context.uploadsKeepingGalleryPlaces().filter { record in
            record.trashedAt == nil && record.galleryPlace(in: work.gallery)?.index != nil && !restored.contains { $0.id == record.id }
        }
    }

    /// Its files in the trash that were lost before.
    private func filesAway(in work: Work) -> [UploadRecord] {
        let justLost = Set(work.lost.flatMap(\.recordIDs))
        return context.trashedUploads(of: work.gallery).filter { record in
            !justLost.contains(record.id) || record.galleryPlace(in: work.gallery)?.index != nil
        }
    }

    private func host(_ destinationID: UUID) -> Host? {
        guard let config = around.destination(destinationID), let provider = around.provider(config) else { return nil }
        return Host(config: config, provider: provider)
    }

    private struct NotAGallery: LocalizedError {
        let key: String
        var errorDescription: String? { "\(key) isn't a gallery page this version can read." }
    }

    /// Nil when there's no page at `key`.
    private func read(_ key: String, host: Host) async throws -> GalleryPage? {
        guard let object = try await host.provider.getObject(key: key, maxBytes: GalleryPage.maxBytes) else { return nil }
        guard let page = GalleryPage(html: String(decoding: object.data, as: UTF8.self)) else { throw NotAGallery(key: key) }
        return page
    }

    /// The gallery of an upload group goes with the last upload whose link
    /// opens it, to the trash when that went there.
    private func removePage(_ id: GalleryID, with files: [LostFile], host: Host) async {
        guard files.contains(where: \.takesPage) else { return }
        var keys = [id.pageKey]
        if files.contains(where: { $0.closed.contains(id) }) { keys.append(SharePages.closedKey(of: id.pageKey)) }
        let trashedAt = files.compactMap(\.trashedAt).max()
        for key in keys {
            // One that's gone already is fine.
            if let trashedAt {
                try? await host.provider.move(from: key, to: Trash.key(for: key, deletedAt: trashedAt))
            } else {
                try? await host.provider.delete(objectKey: key)
            }
        }
    }

    /// Whether an upload other than `leaving` still opens the gallery, one
    /// in the trash included.
    func isOpened(_ id: GalleryID, besides leaving: Set<UUID>) -> Bool {
        (context.uploads(sharePageKey: id.pageKey, destinationID: id.destinationID) + context.trashedUploads(of: id))
            .contains { $0.ownGallery == id && !leaving.contains($0.id) }
    }

    /// Uploads in the trash are about to be deleted for good: the keys of
    /// the gallery pages there that go with them. A page goes with the last
    /// upload whose link opens it. Until then it stays, next to the one of
    /// those that was deleted last, where a restore looks for it, and
    /// without these.
    func pagesLeaving(with records: [UploadRecord], provider: any StorageBackend) async throws -> [String] {
        let leaving = Set(records.map(\.id))
        var pages: [String] = []
        for id in Set(records.compactMap(\.ownGallery)) {
            pages += try await exclusively(id) { () async throws -> [String] in
                let inTrash = context.trashedUploads(of: id).filter { $0.ownGallery == id }
                func folders(_ records: [UploadRecord]) -> Set<Date> {
                    Set(records.compactMap { $0.trashKey.flatMap(Trash.entry(forTrashKey:))?.deletedOn })
                }
                let staying = folders(inTrash.filter { !leaving.contains($0.id) })
                let isOpened = isOpened(id, besides: leaving)
                var gone: [String] = []
                for folder in folders(inTrash) {
                    for key in [id.pageKey, SharePages.closedKey(of: id.pageKey)] {
                        let trashed = Trash.key(for: key, deletedAt: folder)
                        guard try await provider.objectExists(key: trashed) else { continue }
                        guard isOpened else {
                            gone.append(trashed)
                            continue
                        }
                        guard let next = staying.contains(folder) ? folder : staying.max() else { continue }
                        let target = Trash.key(for: key, deletedAt: next)
                        let isWritten = try await write(id, from: trashed, to: target, without: leaving, provider: provider)
                        if target == trashed { continue }
                        if isWritten {
                            try await provider.delete(objectKey: trashed)
                        } else {
                            try await provider.move(from: trashed, to: target)
                        }
                    }
                }
                return gone
            }
        }
        return pages
    }

    /// A gallery's page in the trash, written to `target` without the files
    /// that are there with it: they keep their places instead, as ones
    /// deleted before the page went. False, with nothing written, when it
    /// lists none of `leaving` or isn't a gallery (the one Close Link leaves
    /// at the link).
    private func write(_ id: GalleryID, from key: String, to target: String, without leaving: Set<UUID>, provider: any StorageBackend) async throws -> Bool {
        guard let template = around.template, let object = try await provider.getObject(key: key, maxBytes: GalleryPage.maxBytes),
              var page = GalleryPage(html: String(decoding: object.data, as: UTF8.self)) else { return false }
        let away = context.trashedUploads(of: id)
        var files = GalleryFiles(shown: page.entries, away: places(of: away, in: id))
        guard away.contains(where: { leaving.contains($0.id) && files.shows(addresses(of: $0)) }) else { return false }
        // The ones that stay first: a file can have several history entries.
        for record in away.filter({ !leaving.contains($0.id) }) + away.filter({ leaving.contains($0.id) }) {
            files.take(addresses(of: record), into: record.id)
        }
        page.entries = files.shown
        try await SharePagePublisher.write(page, key: target, provider: provider, template: template)
        for (index, item) in files.items.enumerated() where item.isAway {
            guard let record = item.record.flatMap(context.upload(id:)) else { continue }
            record.setGalleryPlace(GalleryPlace(gallery: id, index: index, entry: item.entry.json), in: id)
        }
        try? context.save()
        return true
    }

    /// The places uploads keep in a gallery.
    private func places(of records: [UploadRecord], in id: GalleryID) -> [GalleryFiles.Away] {
        records.compactMap { record in
            guard let place = record.galleryPlace(in: id), let index = place.index,
                  let entry = place.entry.flatMap(GalleryPage.Entry.init(json:)) else { return nil }
            return .init(entry: entry, record: record.id, place: index)
        }
    }

    /// The page (and the one kept aside while its link is closed) from the
    /// trash folder of one of its files; false when none has it.
    private func bringPageBack(_ id: GalleryID, besides trashKeys: [String], host: Host) async throws -> Bool {
        var folders: [Date] = []
        for trashKey in trashKeys {
            guard let folder = Trash.entry(forTrashKey: trashKey)?.deletedOn, !folders.contains(folder) else { continue }
            folders.append(folder)
            let trashed = Trash.key(for: id.pageKey, deletedAt: folder)
            guard try await host.provider.objectExists(key: trashed) else { continue }
            try await host.provider.move(from: trashed, to: id.pageKey)
            let closedKey = SharePages.closedKey(of: id.pageKey)
            let trashedClosed = Trash.key(for: closedKey, deletedAt: folder)
            if (try? await host.provider.objectExists(key: trashedClosed)) == true {
                try? await host.provider.move(from: trashedClosed, to: closedKey)
            }
            return true
        }
        return false
    }

    /// A gallery made from existing uploads has no file left: its link says
    /// so, as Close Link's does. One closed already loses the page kept aside.
    private func closeEmpty(_ gallery: LibraryGallery, isClosed: Bool, host: Host, template: String) async throws {
        if isClosed {
            try await host.provider.delete(objectKey: SharePages.closedKey(of: gallery.pageKey))
            return
        }
        let page = SharePage(kind: .closed, lang: around.language, created: .now).styled(with: host.config.pageTheme)
        try await SharePagePublisher.write(page, key: gallery.pageKey, provider: host.provider, template: template)
        library.setGalleryClosed(gallery, closed: true)
    }

    private func updateMembers(of gallery: LibraryGallery, from old: [GalleryPage.Entry], to files: GalleryFiles, lost: [LostFile]) {
        var members = gallery.members
        // Objects without a history entry are known only by their place.
        let unknown = lost.filter(\.recordIDs.isEmpty).reduce(into: Set<String>()) { $0.formUnion($1.addresses) }
        if members.count == old.count {
            let gone = old.indices.filter { old[$0].address.map(unknown.contains) == true && context.upload(id: members[$0]) == nil }
            for index in gone.reversed() { members.remove(at: index) }
        }
        let left = Set(lost.flatMap(\.recordIDs)).union(files.items.filter(\.isAway).compactMap(\.record))
        members.removeAll(where: left.contains)
        for (index, item) in files.items.filter({ !$0.isAway }).enumerated() {
            if let record = item.record, !members.contains(record) { members.insert(record, at: min(index, members.count)) }
        }
        func title(of entries: [GalleryPage.Entry]) -> String { SharePages.galleryTitle(entries.map { $0.string("name") ?? "" }) }
        // One named through the local API keeps its name.
        let isNamed = !old.isEmpty && gallery.title != title(of: old)
        library.updateGallery(gallery, memberIDs: members, title: files.shown.isEmpty || isNamed ? gallery.title : title(of: files.shown))
    }

    /// Which of a file's history entries keeps its place while it's in the
    /// trash: the one the gallery knows. Not one that's gone since (a watched
    /// folder keeps only the newest).
    private func holder(of file: LostFile, in id: GalleryID, shared: LibraryGallery?) -> UUID? {
        let records = file.recordIDs.compactMap(context.upload(id:))
        let member = records.first { shared?.members.contains($0.id) == true }
        return (member ?? records.first { $0.ownGallery == id } ?? records.first)?.id
    }

    // MARK: - Links and entries

    private static func addresses(ofKey key: String, on destination: DestinationConfig) -> Set<String> {
        guard destination.capabilities.keys else { return [] }
        var links = [PublicURLResolver.resolve(baseURL: destination.publicBaseURL, objectKey: key)]
        // A temporary link is the S3 endpoint's address, signed, with the
        // bucket in the path or the host as the device that made it has it.
        if destination.kind == .s3 {
            for isPathStyle in [true, false] {
                var config = destination
                config.forcePathStyle = isPathStyle
                links.append(try? S3Provider.endpointURL(config: config, objectKey: key))
            }
        }
        return Set(links.compactMap { $0.flatMap { GalleryPage.address($0.absoluteString) } })
    }

    /// What a page may link an upload's file by.
    func addresses(of record: UploadRecord) -> Set<String> {
        var addresses = around.destination(record.destinationID).map { Self.addresses(ofKey: record.objectKey, on: $0) } ?? []
        if let stored = record.publicURL.flatMap({ GalleryPage.address($0.absoluteString) }) { addresses.insert(stored) }
        return addresses
    }

    /// A file's links now: its own, and its captions'.
    private func links(of record: UploadRecord) async -> (file: String, captions: [SharePage.Caption])? {
        guard let host = host(record.destinationID) else { return nil }
        guard host.config.capabilities.keys, host.config.capabilities.keyLinks else {
            return record.publicURL.map { ($0.absoluteString, []) }
        }
        let transcriptKey = record.transcriptKey, lang = record.transcriptLang
        guard let file = try? await around.link(record.objectKey, host) else { return nil }
        var captions: [SharePage.Caption] = []
        if let transcriptKey, let url = try? await around.link(transcriptKey, host) {
            captions = [.init(url: url.absoluteString, lang: lang, label: lang.map(TranscriptLanguage.label))]
        }
        return (file.absoluteString, captions)
    }

    /// The entry of a restored file: without its thumbnail, which was
    /// deleted from the bucket, and with new links when it came back under
    /// another name.
    private func restored(_ entry: GalleryPage.Entry, of record: UploadRecord) async -> GalleryPage.Entry {
        var entry = entry
        entry["thumb"] = .null
        let isRenamed = entry.address.map { !addresses(of: record).contains($0) } ?? true
        if isRenamed, let links = await links(of: record) {
            entry["url"] = .string(links.file)
            if entry["captions"] != nil { entry["captions"] = links.captions.isEmpty ? nil : .array(links.captions.map(\.dataValue)) }
        } else if record.transcriptKey == nil {
            entry["captions"] = nil
        }
        return entry
    }

    private func entry(for record: UploadRecord) async -> GalleryPage.Entry? {
        var file = SharePage.File(name: record.localFilename, url: "", size: Int64(record.byteSize),
                                  type: SharePages.bareType(record.mimeType), thumb: nil)
        guard let links = await links(of: record) else { return nil }
        file.url = links.file
        file.captions = links.captions
        return GalleryPage.Entry(file.dataValue)
    }
}

/// A file of a gallery, kept until its group is done.
struct GalleryEntry {
    let recordID: UUID?
    let objectKey: String
    let name: String
    let size: Int64
    let type: String
    /// The bucket thumbnail's key, when one was saved.
    let thumbnailKey: String?
    let expiresAt: Date?
    /// A new upload (not a reused link), whose record gets the gallery.
    let isNew: Bool
    /// Its place in the group (`UploadGroup.index`).
    var position = 0
}

extension LibraryGallery {
    var galleryID: GalleryID { GalleryID(destinationID: destinationID, pageKey: pageKey) }
}
