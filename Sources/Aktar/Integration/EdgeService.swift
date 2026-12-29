import Foundation
import Observation
import SwiftData

/// Aktar Edge's counts for the Library (E1): asked for with `POST stats`
/// in batches (the details' records, the Table's visible rows) and kept in
/// memory for 60 seconds.
@MainActor
@Observable
final class EdgeStatsCache {
    static let shared = EdgeStatsCache()

    enum Entry: Equatable {
        case loading
        case counted(EdgeCounting.RecordStats)
        case failed(String)
    }

    private struct Cached {
        let stats: EdgeStats?
        let at: Date
    }

    static let lifetime: TimeInterval = 60

    /// Per destination, per key; a key the Worker had nothing for is
    /// cached as nil.
    @ObservationIgnored private var cache: [UUID: [String: Cached]] = [:]
    private(set) var entries: [UUID: Entry] = [:]
    @ObservationIgnored private var queued: [UUID: (record: UploadRecord, destination: DestinationConfig)] = [:]
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    /// The record's numbers as last known; nil when its destination has no
    /// Edge. On workers.dev a record whose own link goes straight to the
    /// bucket still has what Edge links and its share page counted.
    func entry(for record: UploadRecord, destination: DestinationConfig?) -> Entry? {
        guard let destination, destination.edge != nil else { return nil }
        return entries[record.id] ?? .loading
    }

    /// Asks for the records' numbers, in one call per destination with the
    /// others queued in the same moment.
    func request(_ records: [UploadRecord], store: DestinationStore) {
        for record in records {
            guard let destination = store.destination(for: record), destination.edge != nil else { continue }
            if let fresh = fromCache(record, destination: destination) {
                entries[record.id] = .counted(fresh)
                continue
            }
            if entries[record.id] == nil { entries[record.id] = .loading }
            queued[record.id] = (record, destination)
        }
        guard !queued.isEmpty, flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            await self?.flush()
        }
    }

    /// Fresh numbers for one record (the local API), bypassing the queue.
    func fetch(_ record: UploadRecord, destination: DestinationConfig) async throws -> EdgeCounting.RecordStats {
        guard let edge = destination.edge, let key = EdgeKeychain.load(for: destination.id) else { throw EdgeError.refusedKey }
        let keys = EdgeCounting.keys(fileKey: record.objectKey, pageKey: record.sharePageKey)
        let stats = try await EdgeClient(base: edge.url, edgeKey: key).stats(keys: [keys.views, keys.downloads])
        store(stats, asked: [keys.views, keys.downloads], destinationID: destination.id)
        let result = EdgeCounting.stats(fileKey: record.objectKey, pageKey: record.sharePageKey, from: stats)
        entries[record.id] = .counted(result)
        return result
    }

    func forget(destinationID: UUID) {
        cache[destinationID] = nil
    }

    private func flush() async {
        flushTask = nil
        let batch = queued
        queued = [:]
        let byDestination = Dictionary(grouping: batch.values, by: { $0.destination.id })
        for (destinationID, items) in byDestination {
            guard let destination = items.first?.destination, let edge = destination.edge,
                  let edgeKey = EdgeKeychain.load(for: destinationID) else {
                for item in items { entries[item.record.id] = .failed(EdgeError.refusedKey.errorDescription ?? "") }
                continue
            }
            let asked = Array(Set(items.flatMap { item -> [String] in
                let keys = EdgeCounting.keys(fileKey: item.record.objectKey, pageKey: item.record.sharePageKey)
                return [keys.views, keys.downloads]
            }))
            do {
                let stats = try await EdgeClient(base: edge.url, edgeKey: edgeKey).stats(keys: asked)
                store(stats, asked: asked, destinationID: destinationID)
                for item in items {
                    entries[item.record.id] = .counted(EdgeCounting.stats(fileKey: item.record.objectKey, pageKey: item.record.sharePageKey, from: stats))
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                for item in items { entries[item.record.id] = .failed(message) }
            }
        }
    }

    private func store(_ stats: [String: EdgeStats], asked: [String], destinationID: UUID) {
        let now = Date()
        var known = cache[destinationID] ?? [:]
        for key in asked { known[key] = Cached(stats: stats[key], at: now) }
        cache[destinationID] = known
    }

    private func fromCache(_ record: UploadRecord, destination: DestinationConfig) -> EdgeCounting.RecordStats? {
        let keys = EdgeCounting.keys(fileKey: record.objectKey, pageKey: record.sharePageKey)
        guard let known = cache[destination.id], let view = known[keys.views], let file = known[keys.downloads],
              Date().timeIntervalSince(view.at) < Self.lifetime, Date().timeIntervalSince(file.at) < Self.lifetime else { return nil }
        var stats: [String: EdgeStats] = [:]
        if let value = view.stats { stats[keys.views] = value }
        if let value = file.stats { stats[keys.downloads] = value }
        return EdgeCounting.stats(fileKey: record.objectKey, pageKey: record.sharePageKey, from: stats)
    }

    static func isCounted(_ record: UploadRecord, edge: EdgeSettings) -> Bool {
        let hosts = [record.publicURL?.host, record.sharePageURL?.host].compactMap { $0 }
        return EdgeCounting.isCounted(edge: edge, fileKey: record.objectKey, linkHosts: hosts)
    }
}

/// Pulls each Edge destination's events when Aktar starts and every 15
/// minutes, and posts a notification for the ones that matter (E1).
@MainActor
final class EdgeEventsPoller {
    static let interval: TimeInterval = 15 * 60

    private let appState: AppState
    private var timer: Timer?
    private var running = false

    init(appState: AppState) {
        self.appState = appState
    }

    func start() {
        Task { await pullAll() }
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.pullAll() }
        }
    }

    func pullAll() async {
        guard !running else { return }
        running = true
        defer { running = false }
        for destination in appState.destinationStore.destinations where destination.edge != nil {
            await pull(destination)
        }
    }

    private func pull(_ destination: DestinationConfig) async {
        guard let edge = destination.edge, let edgeKey = EdgeKeychain.load(for: destination.id) else { return }
        let client = EdgeClient(base: edge.url, edgeKey: edgeKey)
        guard var state = EdgeEventsStore.load(destination.id) else {
            // The first pull after setup only stores where the events are.
            guard let status = try? await client.status() else { return }
            EdgeEventsStore.save(EdgeEventsState(last: status.lastEvent), for: destination.id)
            appState.destinationStore.noteEdgeVersion(status.version, for: destination.id)
            return
        }
        let lookup = recordLookup(for: destination.id)
        var notes: [EdgeEventPlanner.Note] = []
        for _ in 0..<10 {
            guard let page = try? await client.events(since: state.last, limit: 500) else { break }
            let planned = EdgeEventPlanner.plan(events: page.events, last: page.last, state: state, notify: edge.effectiveNotify, record: lookup)
            notes += planned.notes
            state = planned.state
            if page.events.count < 500 { break }
        }
        EdgeEventsStore.save(state, for: destination.id)
        if let info = try? await client.info() {
            appState.destinationStore.noteEdgeVersion(info.version, for: destination.id)
        }
        for note in notes {
            NotificationService.notifyEdgeEvent(title: note.title, body: note.body, recordID: note.recordID)
        }
    }

    /// The destination's history records by file key and page key, read when
    /// the first event asks: most of the time there is none.
    private func recordLookup(for destinationID: UUID) -> (String) -> EdgeEventPlanner.RecordRef? {
        var refs: [String: EdgeEventPlanner.RecordRef]?
        return { [weak self] key in
            if refs == nil { refs = self?.recordRefs(for: destinationID) }
            return refs?[key]
        }
    }

    private func recordRefs(for destinationID: UUID) -> [String: EdgeEventPlanner.RecordRef] {
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.destinationID == destinationID && $0.trashedAt == nil })
        let records = (try? appState.repository.modelContext.fetch(descriptor)) ?? []
        var byKey: [String: EdgeEventPlanner.RecordRef] = [:]
        for record in records {
            let ref = EdgeEventPlanner.RecordRef(id: record.id, name: record.localFilename)
            if byKey[record.objectKey] == nil { byKey[record.objectKey] = ref }
            // A gallery's page is shared: the first record stands for it.
            if let page = record.sharePageKey, byKey[page] == nil { byKey[page] = ref }
        }
        // Limited Link copies (E2) belong to the record they were made from.
        let refs = Dictionary(records.map { ($0.id, EdgeEventPlanner.RecordRef(id: $0.id, name: $0.localFilename)) }, uniquingKeysWith: { a, _ in a })
        for entry in EdgeLinkStore.shared.entries where entry.kind == .limit && byKey[entry.key] == nil {
            if let ref = refs[entry.recordId] { byKey[entry.key] = ref }
        }
        return byKey
    }
}
