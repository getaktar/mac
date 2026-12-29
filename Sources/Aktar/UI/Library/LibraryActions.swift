import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Runs the Library's bulk actions for the window (docs/library.md, part
/// 3) and holds what the sheets show: the confirmation with what can't be
/// done, progress, the result sheet, and the notice with Undo.
@MainActor
@Observable
final class LibraryActions {
    struct Notice: Identifiable {
        let id = UUID()
        let message: String
        let undo: (@MainActor () -> Void)?
    }

    /// A confirmation that says up front what can't be done.
    struct Confirmation: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let confirmTitle: String
        let destructive: Bool
        /// Only an OK button: nothing to confirm.
        var isInfo = false
        let perform: @MainActor () -> Void
    }

    /// "3 of 14 can't be moved: 2 with a share page, 1 on a custom
    /// uploader." per action, so each language can word it.
    enum Verb {
        case signed, moved, changed, deleted, zipped, copied

        func cannot(_ count: Int, of total: Int, reasons: String) -> String {
            switch self {
            case .signed: String(localized: "\(count) of \(total) can\u{2019}t get a temporary link: \(reasons).")
            case .moved: String(localized: "\(count) of \(total) can\u{2019}t be moved: \(reasons).")
            case .changed: String(localized: "\(count) of \(total) can\u{2019}t be changed: \(reasons).")
            case .deleted: String(localized: "\(count) of \(total) can\u{2019}t be deleted: \(reasons).")
            case .zipped: String(localized: "\(count) of \(total) can\u{2019}t be added to the ZIP: \(reasons).")
            case .copied: String(localized: "\(count) of \(total) can\u{2019}t be copied: \(reasons).")
            }
        }
    }

    enum Sheet: Identifiable {
        case addTags([UUID])
        case move([UUID])
        case gallery([UUID])
        case newCollection([UUID])
        /// The bucket browser's selection.
        case bucketMove(BucketBrowserModel, [String])
        case bucketGallery(BucketBrowserModel, [BucketObject])

        var id: String {
            switch self {
            case .addTags: "addTags"
            case .move: "move"
            case .gallery: "gallery"
            case .newCollection: "newCollection"
            case .bucketMove: "bucketMove"
            case .bucketGallery: "bucketGallery"
            }
        }
    }

    var progress: BulkProgress?
    var report: BulkReport?
    var notice: Notice?
    var confirmation: Confirmation?
    var sheet: Sheet?
    /// Retry Failed in the result sheet.
    @ObservationIgnored var retry: (@MainActor ([UUID]) -> Void)?
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    /// Set by the window before anything runs.
    @ObservationIgnored var appState: AppState!

    private var manager: UploadManager { appState.uploadManager }
    private var library: LibraryStore { appState.repository.library }

    func records(_ ids: [UUID]) -> [UploadRecord] {
        appState.repository.records(ids: ids)
    }

    // MARK: - Notices and Undo

    /// A short notice; with `undo`, an Undo button for 10 seconds and the
    /// window's Command-Z.
    func show(_ message: String, undo: (@MainActor () -> Void)? = nil, actionName: String? = nil) {
        notice = Notice(message: message, undo: undo)
        if let undo, let undoManager {
            undoManager.registerUndo(withTarget: self) { _ in
                MainActor.assumeIsolated { undo() }
            }
            if let actionName { undoManager.setActionName(actionName) }
        }
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    func undoNotice() {
        guard let undo = notice?.undo else { return }
        notice = nil
        undoManager?.removeAllActions(withTarget: self)
        undo()
    }

    private func finish(_ report: BulkReport, success: String, undo: (@MainActor () -> Void)? = nil, actionName: String? = nil) {
        progress = nil
        if report.isClean {
            show(success, undo: undo, actionName: actionName)
        } else {
            self.report = report
            if let undo, !report.done.isEmpty { show(success, undo: undo, actionName: actionName) }
        }
    }

    /// Asks first when part of the selection can't be done; runs right away
    /// when everything can (and `alwaysAsk` is off).
    private func confirm(_ split: BulkSplit<BulkItem>, total: Int, verb: Verb, question: (Int) -> String, extra: String? = nil,
                         confirmTitle: String, destructive: Bool = false, alwaysAsk: Bool = false, perform: @escaping @MainActor ([UUID]) -> Void) {
        let ids = split.eligible.map(\.id)
        guard !ids.isEmpty else { return }
        if split.ineligible.isEmpty && !alwaysAsk {
            perform(ids)
            return
        }
        var parts: [String] = []
        if !split.ineligible.isEmpty {
            parts.append(verb.cannot(split.ineligible.count, of: total, reasons: split.reasonsText))
        }
        if let extra { parts.append(extra) }
        confirmation = Confirmation(title: question(ids.count), message: parts.joined(separator: " "), confirmTitle: confirmTitle,
                                    destructive: destructive) { perform(ids) }
    }

    /// More than 1,000 asks to select fewer.
    private func overLimit(_ count: Int) -> Bool {
        guard count > BulkAction.maxRemoteItems else { return false }
        confirmation = Confirmation(
            title: String(localized: "Too many files"),
            message: String(localized: "Select \(BulkAction.maxRemoteItems.formatted()) or fewer files for this."),
            confirmTitle: String(localized: "OK"), destructive: false, isInfo: true, perform: {}
        )
        return true
    }

    // MARK: - Star, tags, collections (local, instant)

    func setStarred(_ starred: Bool, ids: [UUID]) {
        let targets = records(ids).filter { $0.isStarred != starred }
        guard !targets.isEmpty else { return }
        let changed = targets.map(\.id)
        library.setStarred(starred, for: targets)
        show(starred ? String(localized: "Starred \(changed.count) uploads.") : String(localized: "Unstarred \(changed.count) uploads."),
             undo: { [weak self] in self?.library.setStarred(!starred, for: self?.records(changed) ?? []) },
             actionName: starred ? String(localized: "Star") : String(localized: "Unstar"))
    }

    func toggleStar(ids: [UUID]) {
        let targets = records(ids)
        setStarred(!targets.allSatisfy(\.isStarred), ids: ids)
    }

    func addTags(_ names: [String], to ids: [UUID]) {
        let before = Dictionary(uniqueKeysWithValues: ids.map { ($0, Set(library.snapshot.tagIDs(of: $0))) })
        do {
            let skipped = try library.addTags(named: names, to: ids)
            let added = ids.flatMap { id in Set(library.snapshot.tagIDs(of: id)).subtracting(before[id] ?? []).map { (id, $0) } }
            var message = String(localized: "Tagged \(ids.count - skipped.count) uploads.")
            if !skipped.isEmpty {
                message += " " + String(localized: "\(skipped.count) already have \(LibraryLimits.tagsPerUpload) tags and were skipped.")
            }
            show(message, undo: { [weak self] in
                for (uploadID, tagID) in added { self?.library.removeMembership(.tag, groupID: tagID, uploadIDs: [uploadID]) }
            }, actionName: String(localized: "Add Tag"))
        } catch {
            show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    func removeTag(_ tagID: UUID, from ids: [UUID]) {
        let removed = library.removeMembership(.tag, groupID: tagID, uploadIDs: ids)
        guard !removed.isEmpty else { return }
        show(String(localized: "Removed the tag from \(removed.count) uploads."), undo: { [weak self] in
            self?.library.addMembership(.tag, groupID: tagID, uploadIDs: removed, enforceLimits: false)
        }, actionName: String(localized: "Remove Tag"))
    }

    func addToCollection(_ collectionID: UUID, ids: [UUID]) {
        let result = library.addMembership(.collection, groupID: collectionID, uploadIDs: ids)
        let name = library.collection(id: collectionID)?.name ?? ""
        var message = String(localized: "Added \(result.added.count) uploads to \u{201C}\(name)\u{201D}.")
        if !result.skipped.isEmpty { message += " " + (LibraryError.collectionFull.errorDescription ?? "") }
        let added = result.added
        show(message, undo: { [weak self] in
            self?.library.removeMembership(.collection, groupID: collectionID, uploadIDs: added)
        }, actionName: String(localized: "Add to Collection"))
    }

    func removeFromCollection(_ collectionID: UUID, ids: [UUID]) {
        let removed = library.removeMembership(.collection, groupID: collectionID, uploadIDs: ids)
        guard !removed.isEmpty else { return }
        show(String(localized: "Removed \(removed.count) uploads from the collection."), undo: { [weak self] in
            self?.library.addMembership(.collection, groupID: collectionID, uploadIDs: removed, enforceLimits: false)
        }, actionName: String(localized: "Remove from Collection"))
    }

    // MARK: - Remote actions

    func copyTemporaryLinks(_ ids: [UUID], duration: TemporaryLinkDuration) {
        let split = manager.split(records(ids), for: .copyTemporaryLinks)
        guard !overLimit(split.eligible.count) else { return }
        confirm(split, total: ids.count, verb: .signed, question: { String(localized: "Copy \($0) temporary links?") },
                confirmTitle: String(localized: "Copy Links")) { [weak self] eligible in
            guard let self else { return }
            Task {
                let (text, report) = await self.manager.temporaryLinks(eligible, duration: duration)
                if !text.isEmpty { ClipboardService.copy(text) }
                self.finish(report, success: String(localized: "Copied \(report.done.count) temporary links."))
            }
        }
    }

    func requestMove(_ ids: [UUID]) {
        let split = manager.split(records(ids), for: .move)
        guard !overLimit(split.eligible.count) else { return }
        if split.eligible.isEmpty { return }
        sheet = .move(ids)
    }

    func move(_ ids: [UUID], toFolder folder: String) {
        let split = manager.split(records(ids), for: .move)
        confirm(split, total: ids.count, verb: .moved, question: { String(localized: "Move \($0) files?") },
                extra: String(localized: "Their links change. Old links stop working."),
                confirmTitle: String(localized: "Move"), alwaysAsk: true) { [weak self] eligible in
            self?.runMove(eligible, folder: folder)
        }
    }

    private func runMove(_ ids: [UUID], folder: String) {
        let progress = BulkProgress(title: String(localized: "Moving files\u{2026}"), total: ids.count)
        self.progress = progress
        retry = { [weak self] failed in self?.runMove(failed, folder: folder) }
        Task { @MainActor in
            let result: (BulkReport, [MoveUndo]) = await self.manager.move(ids, toFolder: folder, progress: progress)
            let report = result.0
            let moves = result.1
            var undo: (@MainActor () -> Void)?
            if !moves.isEmpty {
                undo = { [weak self] in self?.undoMoves(moves) }
            }
            self.finish(report, success: String(localized: "Moved \(report.done.count) files."), undo: undo, actionName: String(localized: "Move"))
        }
    }

    private func undoMoves(_ moves: [MoveUndo]) {
        let progress = BulkProgress(title: String(localized: "Moving files back\u{2026}"), total: moves.count)
        self.progress = progress
        retry = nil
        Task {
            let report = await manager.undoMoves(moves, progress: progress)
            finish(report, success: String(localized: "Moved \(report.done.count) files back."))
        }
    }

    func deleteAfter(_ ids: [UUID], days: Int) {
        let items = manager.bulkItems(records(ids))
        let split = BulkEligibility.split(items, for: .deleteAfter(days))
        guard !overLimit(split.eligible.count) else { return }
        let modes = split.eligible.map { DeleteAfterPlanner.mode(for: $0, days: days) }
        let moving = modes.filter { if case .rule = $0 { return true } else { return false } }.count
        let byApp = modes.filter { $0 == .app }.count
        var extra: [String] = []
        if moving > 0 { extra.append(String(localized: "\(moving) of these move, so their links change. Old links stop working.")) }
        if byApp > 0 { extra.append(String(localized: "\(byApp) of these will be deleted by Aktar on this Mac when it\u{2019}s running, so they may stay a little longer.")) }
        let label = UploadExpiry.label(days: days)
        confirm(split, total: ids.count, verb: .changed, question: { String(localized: "Delete \($0) files after \(label)?") },
                extra: extra.isEmpty ? nil : extra.joined(separator: " "), confirmTitle: String(localized: "Set"),
                alwaysAsk: moving > 0 || byApp > 0) { [weak self] eligible in
            self?.runDeleteAfter(eligible, days: days)
        }
    }

    private func runDeleteAfter(_ ids: [UUID], days: Int) {
        let progress = BulkProgress(title: String(localized: "Setting Delete After\u{2026}"), total: ids.count)
        self.progress = progress
        retry = { [weak self] failed in self?.runDeleteAfter(failed, days: days) }
        Task { @MainActor in
            let result: (BulkReport, [MoveUndo], [ExpiryUndo]) = await self.manager.setDeleteAfter(ids, days: days, progress: progress)
            let report = result.0
            let moves = result.1
            let expiries = result.2
            var undo: (@MainActor () -> Void)?
            if !moves.isEmpty || !expiries.isEmpty {
                undo = { [weak self] in
                    self?.manager.undoExpiries(expiries)
                    if !moves.isEmpty { self?.undoMoves(moves) }
                }
            }
            self.finish(report, success: String(localized: "Updated \(report.done.count) files."), undo: undo, actionName: String(localized: "Delete After"))
        }
    }

    func deleteRemote(_ ids: [UUID]) {
        let all = records(ids)
        let split = manager.split(all, for: .deleteRemote)
        guard !overLimit(split.eligible.count) else { return }
        let trash = split.eligible.allSatisfy { item in
            appState.destinationStore.destinations.first { $0.id == item.destinationID }?.usesTrash ?? false
        }
        let eligibleRecords = records(split.eligible.map(\.id))
        // A limited upload is deleted for good, never trashed (E2).
        let limited = eligibleRecords.filter(\.isEdgeLimited).count
        // One file reads like the details' delete: its name, in the singular.
        let single = eligibleRecords.count == 1 ? eligibleRecords.first : nil
        confirm(split, total: ids.count, verb: .deleted, question: { count in
                    if count == 1, let single {
                        return String(localized: "Delete \u{201C}\(single.localFilename)\u{201D} from \(single.destinationName)?")
                    }
                    return String(localized: "Delete \(count) files?")
                },
                extra: DeleteCopy.message(count: split.eligible.count, trash: trash, limited: limited),
                confirmTitle: single == nil ? String(localized: "Delete Remote Files") : String(localized: "Delete Remote File"),
                destructive: true, alwaysAsk: true) { [weak self] eligible in
            guard let self else { return }
            let copies = MirrorCopiesPrompt.ask(for: self.records(eligible))
            guard copies != .cancel else { return }
            self.runDeleteRemote(eligible, deleteCopies: copies == .deleteCopies)
        }
    }

    private func runDeleteRemote(_ ids: [UUID], deleteCopies: Bool = false) {
        let progress = BulkProgress(title: String(localized: "Deleting files\u{2026}"), total: ids.count)
        self.progress = progress
        retry = { [weak self] failed in self?.runDeleteRemote(failed, deleteCopies: deleteCopies) }
        Task {
            let report = await manager.deleteRemote(ids, deleteCopies: deleteCopies, progress: progress)
            finish(report, success: String(localized: "Deleted \(report.done.count) files."))
        }
    }

    // MARK: - Download as ZIP

    func downloadZip(_ ids: [UUID]) {
        let all = records(ids)
        let split = manager.split(all, for: .downloadZip)
        guard !overLimit(split.eligible.count) else { return }
        confirm(split, total: ids.count, verb: .zipped, question: { String(localized: "Download \($0) files as a ZIP?") },
                confirmTitle: String(localized: "Download")) { [weak self] eligible in
            guard let self else { return }
            self.saveZip(self.manager.zipSources(self.records(eligible)))
        }
    }

    /// The save panel, then the ZIP. Used by the bucket browser too.
    func saveZip(_ sources: [ZipSource]) {
        let total = sources.reduce(Int64(0)) { $0 + $1.size }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "Aktar \(Date.now.formatted(.iso8601.year().month().day())).zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let problem = UploadManager.zipProblem(total: total, folder: url.deletingLastPathComponent()) {
            confirmation = Confirmation(title: String(localized: "Can\u{2019}t make this ZIP"), message: problem,
                                        confirmTitle: String(localized: "OK"), destructive: false, isInfo: true, perform: {})
            return
        }
        let progress = BulkProgress(title: String(localized: "Downloading as ZIP\u{2026}"), total: sources.count)
        self.progress = progress
        retry = nil
        Task {
            let report = await manager.writeZip(sources, to: url, progress: progress)
            progress.done = progress.total
            if !report.done.isEmpty, !progress.isCancelled { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            finish(report, success: String(localized: "Saved \(report.done.count) files to \u{201C}\(url.lastPathComponent)\u{201D}."))
        }
    }

    // MARK: - Copy or move to another destination

    /// The Board's drag onto another destination's column (`moving` false)
    /// and the Storage map's Move to: always asks first (links change),
    /// then reads each file back and uploads it to `destination` as a new
    /// upload with its own link. A move deletes the original once its new
    /// upload is done. The ones already in `destination` are left out.
    func copy(_ ids: [UUID], to destination: DestinationConfig, moving: Bool) {
        let split = BulkEligibility.copySplit(manager.bulkItems(records(ids)), to: destination.id)
        let total = split.eligible.count + split.ineligible.count
        guard total > 0, !overLimit(split.eligible.count) else { return }
        guard !split.eligible.isEmpty else {
            confirmation = Confirmation(
                title: String(localized: "Some files couldn\u{2019}t be copied"),
                message: split.mainReason?.help ?? "",
                confirmTitle: String(localized: "OK"), destructive: false, isInfo: true, perform: {}
            )
            return
        }
        let name = destination.name
        let first = split.eligible[0].filename
        let message = moving
            ? String(localized: "Aktar downloads each file, uploads it to \(name), then deletes the original once the new upload is done. Their links change.")
            : String(localized: "Aktar downloads the file and uploads it to \(name) as a new upload with its own link. The original stays where it is.")
        confirm(split, total: total, verb: moving ? .moved : .copied, question: { count in
            switch (moving, count == 1) {
            case (true, true): String(localized: "Move \u{201C}\(first)\u{201D} to \(name)?")
            case (true, false): String(localized: "Move \(count) files to \(name)?")
            case (false, true): String(localized: "Copy \u{201C}\(first)\u{201D} to \(name)?")
            case (false, false): String(localized: "Copy \(count) files to \(name)?")
            }
        }, extra: message, confirmTitle: moving ? String(localized: "Move") : String(localized: "Copy"), alwaysAsk: true) { [weak self] eligible in
            self?.runCopy(eligible, to: destination, moving: moving)
        }
    }

    private func runCopy(_ ids: [UUID], to destination: DestinationConfig, moving: Bool) {
        let progress = BulkProgress(title: String(localized: "Downloading\u{2026}"), total: ids.count)
        self.progress = progress
        retry = { [weak self] failed in self?.runCopy(failed, to: destination, moving: moving) }
        Task {
            let report = await manager.runBulk(ids, title: String(localized: "Some files couldn\u{2019}t be copied"), progress: progress) { [weak self] id in
                guard let self, let record = self.appState.repository.record(id: id) else {
                    throw StorageError.unknown(String(localized: "This upload is no longer in your history."))
                }
                try await self.manager.copy(record, to: destination, moving: moving)
            }
            // What's queued shows in the upload panel and the Outbox; only
            // what couldn't be read back is reported here.
            self.progress = nil
            if !report.isClean { self.report = report }
        }
    }

    // MARK: - Copy URLs / Copy Markdown

    /// Bulk Copy URLs / Copy Markdown. A record whose own limited link is
    /// known to be used up is skipped (docs/aktar-edge.md, E2); when that's
    /// every one, nothing is copied and an alert says so.
    func copyLinks(_ list: [UploadRecord], markdown: Bool = false) {
        let copyable = EdgeOwnLimitState.shared.copyable(list)
        guard !copyable.isEmpty else {
            guard !list.isEmpty else { return }
            confirmation = Confirmation(
                title: String(localized: "None of these can be used for this"),
                message: String(localized: "\(String(localized: "Used up")) (\(list.count))"),
                confirmTitle: String(localized: "OK"), destructive: false, isInfo: true, perform: {}
            )
            return
        }
        let lines = copyable.map { record in
            guard markdown else { return record.shareURLString }
            return OutputFormatter.format(publicURL: record.publicURL ?? URL(string: record.publicURLString)!, mode: .markdown,
                                          filename: record.localFilename)
        }
        ClipboardService.copy(lines.joined(separator: "\n"))
    }

    // MARK: - Share as Gallery

    func requestGallery(_ ids: [UUID]) {
        let split = manager.split(records(ids), for: .shareGallery)
        if split.eligible.count > BulkAction.maxGalleryItems {
            confirmation = Confirmation(
                title: String(localized: "Too many files"),
                message: String(localized: "A gallery holds at most \(BulkAction.maxGalleryItems) files. Select fewer."),
                confirmTitle: String(localized: "OK"), destructive: false, isInfo: true, perform: {}
            )
            return
        }
        guard !split.eligible.isEmpty, !BulkEligibility.galleryHosts(split.eligible).isEmpty else { return }
        sheet = .gallery(ids)
    }

    func shareGallery(_ ids: [UUID], host: DestinationConfig, deleteAfterDays: Int?) {
        let split = manager.split(records(ids), for: .shareGallery)
        let eligible = split.eligible.map(\.id)
        let progress = BulkProgress(title: String(localized: "Writing the gallery page\u{2026}"), total: eligible.count)
        self.progress = progress
        Task {
            do {
                let result = try await manager.shareAsGallery(eligible, host: host, deleteAfterDays: deleteAfterDays)
                ClipboardService.copy(result.copiedText)
                progress.done = progress.total
                self.progress = nil
                var message = String(localized: "Gallery link copied.")
                if !split.ineligible.isEmpty {
                    message += " " + String(localized: "\(split.ineligible.count) left out: \(split.reasonsText).")
                }
                let gallery = result.gallery
                show(message, undo: { [weak self] in
                    Task { try? await self?.manager.deleteGalleryPage(gallery) }
                }, actionName: String(localized: "Share as Gallery"))
            } catch {
                self.progress = nil
                var report = BulkReport(title: String(localized: "Share as Gallery"))
                report.failed = [.init(id: UUID(), filename: String(localized: "Gallery page"), reason: BulkReport.shortReason(error))]
                self.report = report
            }
        }
    }

    // MARK: - Bucket browser (3.8)

    func bucketTemporaryLinks(_ keys: [String], model: BucketBrowserModel, duration: TemporaryLinkDuration) {
        // Limited keys get no temporary link (docs/aktar-edge.md, E2): say
        // how many were skipped, and don't copy nothing when that's all.
        let limited = keys.filter(EdgeLimits.isLimited).count
        let skipped = limited > 0 ? BulkReason.downloadLimit.phrase(count: limited) : nil
        if limited == keys.count {
            confirmation = Confirmation(
                title: String(localized: "None of these can be used for this"),
                message: skipped ?? "",
                confirmTitle: String(localized: "OK"), destructive: false, isInfo: true, perform: {}
            )
            return
        }
        Task {
            do {
                let (text, count) = try await manager.temporaryLinks(keys: keys, in: model.destination, duration: duration)
                ClipboardService.copy(text)
                show([String(localized: "Copied \(count) temporary links."), skipped].compactMap { $0 }.joined(separator: " "))
            } catch {
                show(BulkReport.shortReason(error))
            }
        }
    }

    /// Names are the keys relative to the folder shown (folders kept).
    func bucketZip(_ objects: [BucketObject], model: BucketBrowserModel) {
        let base = model.isSearchActive ? model.searchPrefix : model.prefix
        let sources = objects.map { object in
            ZipSource(id: UUID(), name: object.key.hasPrefix(base) ? String(object.key.dropFirst(base.count)) : object.key,
                      size: object.size, destinationID: model.destination.id, key: object.key, url: nil)
        }
        guard !overLimit(sources.count) else { return }
        saveZip(sources)
    }

    func bucketMove(_ keys: [String], model: BucketBrowserModel, folder: String) {
        guard !overLimit(keys.count) else { return }
        confirmation = Confirmation(
            title: String(localized: "Move \(keys.count) files?"),
            message: String(localized: "Their links change. Old links stop working."),
            confirmTitle: String(localized: "Move"), destructive: false
        ) { [weak self] in
            guard let self else { return }
            let progress = BulkProgress(title: String(localized: "Moving files\u{2026}"), total: keys.count)
            self.progress = progress
            self.retry = nil
            Task {
                let report = await self.manager.moveObjects(keys, in: model.destination, toFolder: folder, progress: progress)
                model.selection = []
                model.refresh()
                self.finish(report, success: String(localized: "Moved \(report.done.count) files."))
            }
        }
    }

    func bucketGallery(_ objects: [BucketObject], model: BucketBrowserModel, deleteAfterDays: Int?) {
        let progress = BulkProgress(title: String(localized: "Writing the gallery page\u{2026}"), total: objects.count)
        self.progress = progress
        Task {
            do {
                let result = try await manager.shareAsGallery(objects: objects, in: model.destination, deleteAfterDays: deleteAfterDays)
                ClipboardService.copy(result.copiedText)
                self.progress = nil
                var message = String(localized: "Gallery link copied.")
                let limited = objects.filter { EdgeLimits.isLimited($0.key) }.count
                if limited > 0 {
                    message += " " + String(localized: "\(limited) left out: \(BulkReason.downloadLimit.phrase(count: limited)).")
                }
                let gallery = result.gallery
                show(message, undo: { [weak self] in
                    Task { try? await self?.manager.deleteGalleryPage(gallery) }
                }, actionName: String(localized: "Share as Gallery"))
            } catch {
                self.progress = nil
                show(BulkReport.shortReason(error))
            }
        }
    }

    // MARK: - Collections

    func createCollection(named name: String, adding ids: [UUID]) {
        do {
            let collection = try library.createCollection(named: name)
            if !ids.isEmpty { addToCollection(collection.id, ids: ids) }
        } catch {
            show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }
}

/// The menu items for the selected uploads (or the one right-clicked).
struct LibraryBulkMenu: View {
    let actions: LibraryActions
    let records: [UploadRecord]
    /// The list's collection filter, for Remove from Collection.
    var collectionFilter: UUID?

    @Environment(AppState.self) private var appState

    private var ids: [UUID] { records.map(\.id) }

    var body: some View {
        let library = appState.repository.library
        let snapshot = library.snapshot
        let allStarred = !records.isEmpty && records.allSatisfy(\.isStarred)
        Button(allStarred ? LocalizedStringKey("Unstar") : LocalizedStringKey("Star")) {
            actions.setStarred(!allStarred, ids: ids)
        }
        Button("Add Tag\u{2026}") { actions.sheet = .addTags(ids) }
        let present = tagCounts(snapshot: snapshot)
        if !present.isEmpty {
            Menu("Remove Tag") {
                ForEach(present, id: \.tag.id) { entry in
                    Button("\(entry.tag.name) (\(entry.count))") { actions.removeTag(entry.tag.id, from: ids) }
                }
            }
        }
        Menu("Add to Collection") {
            ForEach(snapshot.collections, id: \.id) { collection in
                Button(collection.name) { actions.addToCollection(collection.id, ids: ids) }
            }
            if !snapshot.collections.isEmpty { Divider() }
            Button("New Collection\u{2026}") { actions.sheet = .newCollection(ids) }
        }
        if let collectionFilter {
            Button("Remove from Collection") { actions.removeFromCollection(collectionFilter, ids: ids) }
        }
        Divider()
        // Read once for every item below.
        let items = appState.uploadManager.bulkItems(records)
        let temporary = BulkEligibility.availability(items, for: .copyTemporaryLinks)
        Menu("Copy Temporary Links") {
            ForEach(TemporaryLinkDuration.allCases) { duration in
                Button(duration.title) { actions.copyTemporaryLinks(ids, duration: duration) }
            }
        }
        .disabled(!temporary.isAvailable)
        .help(temporary.mainReason?.help ?? "")
        item("Download as ZIP\u{2026}", for: .downloadZip, items) { actions.downloadZip(ids) }
        let gallery = BulkEligibility.availability(items, for: .shareGallery)
        let hasHost = items.contains { $0.destination?.capabilities.sharePages == true && BulkEligibility.reason($0, for: .shareGallery) == nil }
        Button("Share as Gallery\u{2026}") { actions.requestGallery(ids) }
            .disabled(!hasHost)
            .help(hasHost ? "" : gallery.isAvailable ? String(localized: "A gallery page needs a destination that can store it.") : gallery.mainReason?.help ?? "")
        item("Move to Folder\u{2026}", for: .move, items) { actions.requestMove(ids) }
        Menu("Delete After") {
            ForEach([0] + UploadExpiry.options, id: \.self) { days in
                Button(UploadExpiry.label(days: days)) { actions.deleteAfter(ids, days: days) }
                    .disabled(!BulkEligibility.availability(items, for: .deleteAfter(days)).isAvailable)
            }
        }
        Divider()
        item("Delete Remote Files\u{2026}", for: .deleteRemote, items, role: .destructive) { actions.deleteRemote(ids) }
    }

    private func item(_ title: LocalizedStringKey, for action: BulkAction, _ items: [BulkItem], role: ButtonRole? = nil, perform: @escaping () -> Void) -> some View {
        let availability = BulkEligibility.availability(items, for: action)
        return Button(title, role: role, action: perform)
            .disabled(!availability.isAvailable)
            .help(availability.mainReason?.help ?? "")
    }

    private func tagCounts(snapshot: LibrarySnapshot) -> [(tag: LibraryTag, count: Int)] {
        guard !snapshot.tags.isEmpty else { return [] }
        var counts: [UUID: Int] = [:]
        for record in records {
            for tagID in snapshot.tagIDs(of: record.id) { counts[tagID, default: 0] += 1 }
        }
        return snapshot.tags.compactMap { tag in counts[tag.id].map { (tag, $0) } }
    }
}

/// The window's sheets and alerts for `LibraryActions`.
struct LibraryActionsPresenter: ViewModifier {
    @Bindable var actions: LibraryActions
    @Environment(\.undoManager) private var undoManager
    /// With Reduce Motion on, the notice fades in instead of sliding up.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .onAppear { actions.undoManager = undoManager }
            .onChange(of: undoManager) { _, new in actions.undoManager = new }
            .overlay(alignment: .bottom) {
                if let notice = actions.notice {
                    NoticeBanner(notice: notice) { actions.undoNotice() } dismiss: { actions.notice = nil }
                        .padding(.bottom, 16)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: reduceMotion ? 0.15 : 0.2), value: actions.notice?.id)
            .sheet(item: Binding(get: { actions.progress.map(ProgressBox.init) }, set: { if $0 == nil { actions.progress = nil } })) { box in
                BulkProgressSheet(progress: box.progress)
                    .environment(actions.appState)
            }
            .sheet(item: $actions.report) { report in
                BulkReportSheet(report: report, retry: actions.retry.map { retry in { retry(report.failed.map(\.id)) } }) {
                    actions.report = nil
                }
                .environment(actions.appState)
            }
            .sheet(item: $actions.sheet) { sheet in
                sheetContent(sheet)
                    // Every layout (Table, Grid, Calendar...) presents through
                    // here; the sheets get AppState from the actions, not
                    // from whichever view's environment they open over.
                    .environment(actions.appState)
            }
            .alert(
                actions.confirmation?.title ?? "",
                isPresented: Binding(get: { actions.confirmation != nil }, set: { if !$0 { actions.confirmation = nil } }),
                presenting: actions.confirmation
            ) { confirmation in
                if !confirmation.isInfo {
                    Button("Cancel", role: .cancel) {}
                }
                Button(confirmation.confirmTitle, role: confirmation.destructive ? .destructive : nil) { confirmation.perform() }
            } message: { confirmation in
                Text(confirmation.message)
            }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: LibraryActions.Sheet) -> some View {
        switch sheet {
        case .addTags(let ids):
            AddTagsSheet { names in actions.addTags(names, to: ids) }
        case .move(let ids):
            MoveToFolderSheet(actions: actions, ids: ids)
        case .gallery(let ids):
            GallerySheet(actions: actions, ids: ids)
        case .newCollection(let ids):
            NameSheet(title: "New Collection", prompt: "Collection name", confirm: "Create") { name in
                actions.createCollection(named: name, adding: ids)
            }
        case .bucketMove(let model, let keys):
            NameSheet(title: "Move to Folder", prompt: "Folder (empty for the top level)", confirm: "Move\u{2026}", allowsEmpty: true) { folder in
                actions.bucketMove(keys, model: model, folder: BulkKeys.normalizedFolder(folder))
            }
        case .bucketGallery(let model, let objects):
            BucketGallerySheet(actions: actions, model: model, objects: objects)
        }
    }

    private struct ProgressBox: Identifiable {
        let progress: BulkProgress
        var id: ObjectIdentifier { ObjectIdentifier(progress) }
    }
}

extension View {
    func libraryActions(_ actions: LibraryActions) -> some View {
        modifier(LibraryActionsPresenter(actions: actions))
    }
}

private struct NoticeBanner: View {
    let notice: LibraryActions.Notice
    let undo: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(notice.message).lineLimit(3)
            if notice.undo != nil {
                Button("Undo", action: undo)
            }
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .shadow(radius: 4, y: 2)
        .frame(maxWidth: 560)
    }
}

struct BulkProgressSheet: View {
    let progress: BulkProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(progress.title).font(.headline)
            if progress.bytesTotal > 0 {
                ProgressView(value: Double(min(progress.bytesDone, progress.bytesTotal)), total: Double(max(progress.bytesTotal, 1)))
                Text("\(ByteCountFormatter.string(fromByteCount: progress.bytesDone, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: progress.bytesTotal, countStyle: .file)), file \(min(progress.done + 1, progress.total)) of \(progress.total)")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                Text("\(progress.done) of \(progress.total)").font(.caption).foregroundStyle(.secondary)
            }
            if !progress.currentName.isEmpty {
                Text(progress.currentName).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            HStack {
                Spacer()
                Button("Cancel") { progress.cancel() }
                    .disabled(progress.isCancelled)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .interactiveDismissDisabled()
    }
}

/// Some failed: each file with its reason, Retry Failed and Copy Report.
struct BulkReportSheet: View {
    let report: BulkReport
    let retry: (() -> Void)?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(report.title).font(.headline)
            Text(summary).font(.callout).foregroundStyle(.secondary)
            List {
                ForEach(report.failed) { failure in
                    row(failure)
                }
                ForEach(report.notStarted) { failure in
                    row(failure)
                }
            }
            .frame(minHeight: 160)
            HStack {
                Button("Copy Report") { ClipboardService.copy(report.plainText) }
                Spacer()
                if let retry, !report.failed.isEmpty {
                    Button("Retry Failed") {
                        close()
                        retry()
                    }
                }
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 380)
    }

    private var summary: String {
        var parts = [String(localized: "\(report.done.count) done, \(report.failed.count) failed.")]
        if !report.notStarted.isEmpty { parts.append(String(localized: "\(report.notStarted.count) not started.")) }
        return parts.joined(separator: " ")
    }

    private func row(_ failure: BulkReport.Failure) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(failure.filename).lineLimit(1).truncationMode(.middle)
            Text(failure.reason).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A name for a new collection, or a rename.
struct NameSheet: View {
    let title: LocalizedStringKey
    let prompt: LocalizedStringKey
    let confirm: LocalizedStringKey
    var initial = ""
    var allowsEmpty = false
    let done: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            TextField(prompt, text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(confirm, action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!allowsEmpty && name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { name = initial }
    }

    private func submit() {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard allowsEmpty || !value.isEmpty else { return }
        dismiss()
        done(value)
    }
}

/// Add Tag...: the same token field as the detail view.
struct AddTagsSheet: View {
    let done: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var names: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Tags").font(.headline)
            TagTokenField(selected: names, add: { name in
                if !names.contains(where: { LibraryFolding.fold($0) == LibraryFolding.fold(name) }) { names.append(name) }
            }, remove: { name in names.removeAll { $0 == name } })
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    dismiss()
                    done(names)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(names.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

/// Move to Folder...: a folder path (empty is the root), Browse... when
/// the files are on one destination.
struct MoveToFolderSheet: View {
    let actions: LibraryActions
    let ids: [UUID]

    @Environment(\.dismiss) private var dismiss
    @State private var folder = ""

    var body: some View {
        let records = actions.records(ids)
        let destinations = Set(records.map(\.destinationID))
        VStack(alignment: .leading, spacing: 12) {
            Text("Move to Folder").font(.headline)
            Text(destinations.count > 1 ? "The same folder on each destination. Leave it empty for the top level." : "Leave it empty for the top level.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                TextField("Folder", text: $folder, prompt: Text(verbatim: "screenshots/2026"))
                    .textFieldStyle(.roundedBorder)
                if destinations.count == 1, let id = destinations.first,
                   let destination = actions.appState.destinationStore.destinations.first(where: { $0.id == id }), destination.capabilities.list {
                    FolderBrowseButton(destination: destination) { folder = $0 }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move\u{2026}") {
                    dismiss()
                    actions.move(ids, toFolder: BulkKeys.normalizedFolder(folder))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Browse...: the destination's folders, one level at a time.
private struct FolderBrowseButton: View {
    let destination: DestinationConfig
    let pick: (String) -> Void

    @State private var isShowing = false
    @State private var prefix = ""
    @State private var folders: [String] = []
    @State private var isLoading = false

    var body: some View {
        Button("Browse\u{2026}") { isShowing = true }
            .popover(isPresented: $isShowing) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Button {
                            prefix = Self.parent(of: prefix)
                        } label: { Image(systemName: "chevron.left") }
                        .disabled(prefix.isEmpty)
                        Text(prefix.isEmpty ? destination.storageRootName : prefix).lineLimit(1).truncationMode(.head)
                    }
                    List(folders, id: \.self) { folder in
                        Button(BucketBrowserModel.displayName(ofFolder: folder)) { prefix = folder }
                            .buttonStyle(.plain)
                    }
                    .overlay { if isLoading { ProgressView() } }
                    HStack {
                        Spacer()
                        Button("Choose") {
                            pick(String(prefix.dropLast(prefix.hasSuffix("/") ? 1 : 0)))
                            isShowing = false
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(12)
                .frame(width: 300, height: 320)
                .task(id: prefix) { await load() }
            }
    }

    private static func parent(of prefix: String) -> String {
        var parts = prefix.split(separator: "/")
        guard !parts.isEmpty else { return "" }
        parts.removeLast()
        return parts.isEmpty ? "" : parts.joined(separator: "/") + "/"
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        guard let credentials = try? KeychainService.load(for: destination.id) else { return }
        let provider = StorageBackends.make(config: destination, credentials: credentials)
        let listing = try? await provider.list(prefix: prefix, continuationToken: nil)
        let hidden = ThumbnailKeys.bucketPrefixes(for: destination, among: [])
        folders = (listing?.folders ?? []).filter { !ThumbnailKeys.isHiddenFolder($0, prefixes: hidden) && !Trash.isTrashKey($0) }
    }
}

/// Share as Gallery...: where the page is saved, and Delete after.
struct GallerySheet: View {
    let actions: LibraryActions
    let ids: [UUID]

    @Environment(\.dismiss) private var dismiss
    @State private var hostID: UUID?
    @State private var days = 0

    var body: some View {
        let manager = actions.appState.uploadManager
        let split = manager.split(actions.records(ids), for: .shareGallery)
        let hosts = BulkEligibility.galleryHosts(split.eligible)
        let host = actions.appState.destinationStore.destinations.first { $0.id == (hostID ?? hosts.first?.id) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Share as Gallery").font(.headline)
            Text("One page with \(split.eligible.count) files. The files stay where they are.")
                .font(.callout).foregroundStyle(.secondary)
            if !split.ineligible.isEmpty {
                Text("\(split.ineligible.count) of \(ids.count) are left out: \(split.reasonsText).")
                    .font(.callout).foregroundStyle(.orange)
            }
            if hosts.count > 1 {
                Picker("Save the page to", selection: Binding(get: { hostID ?? hosts.first?.id }, set: { hostID = $0 })) {
                    ForEach(hosts, id: \.id) { destination in
                        Text(verbatim: destination.name).tag(Optional(destination.id))
                    }
                }
            }
            if let host {
                let durations = ExpiryRuleStore.shared.durations(host.id)
                if !durations.isEmpty {
                    Picker("Delete after", selection: $days) {
                        ForEach([0] + durations, id: \.self) { Text(UploadExpiry.label(days: $0)).tag($0) }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Share") {
                    dismiss()
                    if let host { actions.shareGallery(ids, host: host, deleteAfterDays: days == 0 ? nil : days) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(host == nil)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Share as Gallery... in the bucket browser: the page goes to this
/// destination.
struct BucketGallerySheet: View {
    let actions: LibraryActions
    let model: BucketBrowserModel
    let objects: [BucketObject]

    @Environment(\.dismiss) private var dismiss
    @State private var days = 0

    var body: some View {
        let durations = ExpiryRuleStore.shared.durations(model.destination.id)
        // Limited keys are left out (docs/aktar-edge.md, E2).
        let members = objects.filter { !EdgeLimits.isLimited($0.key) }
        let limited = objects.count - members.count
        VStack(alignment: .leading, spacing: 12) {
            Text("Share as Gallery").font(.headline)
            Text("One page with \(min(members.count, BulkAction.maxGalleryItems)) files. The files stay where they are.")
                .font(.callout).foregroundStyle(.secondary)
            if limited > 0 {
                Text("\(limited) of \(objects.count) are left out: \(BulkReason.downloadLimit.phrase(count: limited)).")
                    .font(.callout).foregroundStyle(.orange)
            }
            if members.count > BulkAction.maxGalleryItems {
                Text("A gallery holds at most \(BulkAction.maxGalleryItems) files. Select fewer.").font(.callout).foregroundStyle(.orange)
            }
            if !durations.isEmpty {
                Picker("Delete after", selection: $days) {
                    ForEach([0] + durations, id: \.self) { Text(UploadExpiry.label(days: $0)).tag($0) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Share") {
                    dismiss()
                    actions.bucketGallery(objects, model: model, deleteAfterDays: days == 0 ? nil : days)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(members.isEmpty || members.count > BulkAction.maxGalleryItems)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}
