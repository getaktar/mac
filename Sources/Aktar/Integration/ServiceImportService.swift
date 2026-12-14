import Foundation
import Observation
import OSLog

private let importLog = Logger(subsystem: "com.getaktar.mac", category: "ServiceImport")

/// Import from Another Service (docs/aktar-edge.md, N4) while Aktar runs:
/// the service's API with the pasted token (never saved, sent only to the
/// service's own address) or XBackBone's export folder, each file
/// downloaded to a temporary folder and uploaded through the target's
/// normal upload, the state in import-<service>-<hash>.json next to
/// destinations.json, then the redirects and views sent to the target's
/// Aktar Edge. One import at a time; closing the sheet doesn't stop it.
/// The steps themselves are in `EdgeImport`.
@MainActor
@Observable
final class ServiceImportService {
    static let shared = ServiceImportService()

    enum EdgeResult: Equatable {
        /// The target has no Edge (or nothing to send).
        case none
        /// The redirects and views are in the target's Edge.
        case sent(route: Bool)
        case failed(String, route: Bool)
    }

    struct Outcome: Equatable {
        var service: ImportService
        var targetID: UUID
        var result: EdgeImport.RunResult
        /// Short links turned into redirects, and the ones skipped (not https).
        var shortLinks: Int
        var skippedShortLinks: Int
        var entries: [EdgeImport.RedirectEntry]
        var edge: EdgeResult

        var hosts: [String] { EdgeImport.oldHosts(entries) }
        var isComplete: Bool {
            if case .failed = edge { return false }
            return !result.cancelled && result.progress.failed == 0
        }
    }

    enum Run: Equatable {
        case idle
        case listing(Int)
        case importing(EdgeImport.Progress)
        /// Sending the old links to Aktar Edge.
        case edge
        case finished(Outcome)
        case failed(String)
    }

    private(set) var run: Run = .idle
    @ObservationIgnored private let store: ImportStateStore
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var cancelled = false

    init(store: ImportStateStore = ImportStateStore()) {
        self.store = store
    }

    var isRunning: Bool {
        switch run {
        case .listing, .importing, .edge: true
        default: false
        }
    }

    /// The destinations files can be imported to: every one this Mac
    /// uploads to, except those that encrypt (a redirect can't carry the
    /// key) and S3 ones without a public address (`EdgeImport.isTarget`).
    static func targets(_ destinations: [DestinationConfig]) -> [DestinationConfig] {
        destinations.filter(EdgeImport.isTarget)
    }

    /// Whether an earlier import of this address into this destination
    /// stopped with files to go (the state of one that finished is kept,
    /// but it isn't unfinished).
    func hasUnfinished(service: ImportService, base: String, targetID: UUID) -> Bool {
        guard let saved = store.load(service: service, base: base) else { return false }
        return saved.targetId == targetID.uuidString && !saved.done.isEmpty && !saved.finished
    }

    func cancel() {
        cancelled = true
        task?.cancel()
    }

    /// Back to nothing to show once its sheet is closed, unless it runs.
    func dismissResult() {
        if !isRunning { run = .idle }
    }

    // MARK: - Importing

    /// Starts an import. `token` for Zipline and chibisafe; `folder` (picked
    /// in an open panel) for XBackBone.
    func start(service: ImportService, base: String, token: String, folder: URL?, targetID: UUID, appState: AppState) {
        guard !isRunning else { return }
        cancelled = false
        run = .listing(0)
        task = Task { [weak self] in
            await self?.perform(service: service, base: base, token: token, folder: folder, targetID: targetID, appState: appState)
        }
    }

    private func perform(service: ImportService, base: String, token: String, folder: URL?, targetID: UUID, appState: AppState) async {
        let scoped = folder?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
        do {
            guard appState.destinationStore.destinations.contains(where: { $0.id == targetID }) else {
                throw EdgeImport.ImportError(message: String(localized: "Pick the destination the files go to."))
            }
            var state = ImportState.resume(store.load(service: service, base: base), service: service, base: base, targetId: targetID.uuidString)
            state.finished = false
            let client = ServiceClient(service: service, base: base, token: token)

            // The listing (and Zipline's short links).
            let items: [ImportItem]
            if service == .xbackbone {
                guard let folder else { throw EdgeImport.XBackBoneError.notExport }
                items = try EdgeImport.xbackboneItems(folder: folder, base: base)
            } else {
                items = try await EdgeImport.listItems(service, base: base, get: { try await client.json($0) }) { [weak self] count in
                    self?.run = .listing(count)
                }
            }
            var shortLinks: [ImportShortLink] = []
            if service == .zipline { shortLinks = EdgeImport.ziplineAllShortLinks(try await client.json(EdgeImport.ziplineURLsPath)) }

            // Every file not done yet.
            let uploads = appState.uploadManager
            let result = await EdgeImport.run(
                items: items,
                state: state,
                inHistory: { uploads.repository.hasRecord(key: $0, destinationID: targetID) },
                transfer: { item in
                    guard let target = appState.destinationStore.destinations.first(where: { $0.id == targetID }) else {
                        throw EdgeImport.ImportError(message: String(localized: "This destination was removed."))
                    }
                    return try await Self.transfer(item, service: service, client: client, folder: folder, target: target, uploads: uploads)
                },
                saveState: { [store] in store.save($0) },
                report: { [weak self] in self?.run = .importing($0) },
                isCancelled: { [weak self] in self?.cancelled ?? true }
            )
            // Short links are matched to the imported files first, then
            // the ones still not https are skipped.
            let redirects = EdgeImport.redirects(base: base, items: items, done: result.state.done, shortLinks: shortLinks)
            let entries = redirects.entries
            var outcome = Outcome(service: service, targetID: targetID, result: result, shortLinks: redirects.shortLinks,
                                  skippedShortLinks: redirects.skippedShortLinks, entries: entries, edge: .none)
            if result.cancelled {
                if !result.state.done.isEmpty { store.save(result.state) }
                run = .finished(outcome)
                return
            }

            // The old links and views to the target's Edge.
            if let target = appState.destinationStore.destinations.first(where: { $0.id == targetID }), let edge = target.edge, !entries.isEmpty {
                let route = edge.mode == .route
                run = .edge
                do {
                    guard let key = EdgeKeychain.load(for: target.id) else { throw EdgeError.refusedKey }
                    let edgeClient = EdgeClient(base: edge.url, edgeKey: key)
                    let sent = try await EdgeImport.sendToEdge(
                        entries: entries,
                        items: items,
                        state: result.state,
                        putRedirects: { try await edgeClient.putRedirects($0) },
                        importStats: { try await edgeClient.importStats($0) },
                        saveState: { [store] in store.save($0) }
                    )
                    outcome.result.state = sent.state
                    outcome.edge = .sent(route: route)
                } catch {
                    outcome.edge = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, route: route)
                }
            }
            // Kept, so importing the address again skips files still in history.
            outcome.result.state.finished = outcome.isComplete
            if !outcome.result.state.done.isEmpty { store.save(outcome.result.state) }
            run = .finished(outcome)
        } catch is CancellationError {
            run = .idle
        } catch {
            importLog.error("Import from \(service.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            run = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// One file: downloaded (or copied out of XBackBone's export) into a
    /// temporary folder, uploaded through the target's normal upload with
    /// the service's date, the folder removed after.
    private static func transfer(_ item: ImportItem, service: ImportService, client: ServiceClient, folder: URL?, target: DestinationConfig,
                                 uploads: UploadManager) async throws -> EdgeImport.Uploaded {
        let temp = try TempFiles.newFolder(in: TempFiles.copies)
        defer { try? FileManager.default.removeItem(at: temp) }
        let file = temp.appendingPathComponent(EdgeImport.safeFileName(item.fileName))
        if service == .xbackbone {
            guard let folder, let source = EdgeImport.xbackboneFile(item, folder: folder) else {
                throw EdgeImport.ImportError(message: String(localized: "The file isn\u{2019}t in the export\u{2019}s storage folder."))
            }
            try FileManager.default.copyItem(at: source, to: file)
        } else {
            guard let download = item.download else { throw EdgeImport.ImportError(message: String(localized: "The service gave no address for this file.")) }
            try await client.download(download, to: file)
        }
        let createdAt = item.createdAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
        let imported = ImportedUpload(createdAt: createdAt, source: service.rawValue)
        switch await uploads.importAndWait(fileURL: file, filename: item.fileName, imported: imported, to: target) {
        case .succeeded(let record, _, _):
            // The permanent public link, not a temporary one.
            return EdgeImport.Uploaded(link: record.publicURLString, key: record.objectKey)
        case .failed(let message):
            throw EdgeImport.ImportError(message: message)
        case .cancelled:
            throw CancellationError()
        }
    }
}
