import Foundation
import Observation
import OSLog
import SwiftData

private let moveLog = Logger(subsystem: "com.getaktar.mac", category: "EdgeMove")

/// Move and Keep Links (docs/aktar-edge.md, O4) while Aktar runs: one move
/// at a time, kept going when its sheet closes, with the move this Mac
/// started in edge-move.json so Continue Move picks it up after a restart.
@MainActor
@Observable
final class EdgeMoveService {
    static let shared = EdgeMoveService()

    enum Run: Equatable {
        case idle
        /// Telling the Worker about the target.
        case starting
        case copying(EdgeMove.Progress)
        /// Copied with failures, or cancelled: Try Again skips what's there.
        case incomplete(EdgeMove.CopyResult)
        case failed(String)
        /// The target took over; Stop Reading the Old Bucket is next.
        case finished
        case stopping
        /// Edge reads only from the target.
        case stopped
    }

    private(set) var run: Run = .idle
    private(set) var state: EdgeMoveState?
    /// The names the result shows after Stop Reading the Old Bucket, taken
    /// from the state before it's cleared.
    private(set) var stoppedNames: EdgeMoveNames?
    @ObservationIgnored private let file: EdgeMoveStateFile
    @ObservationIgnored private var task: Task<Void, Never>?

    init(file: EdgeMoveStateFile = EdgeMoveStateFile()) {
        self.file = file
        state = file.load()
    }

    var isRunning: Bool {
        switch run {
        case .starting, .copying, .stopping: true
        default: false
        }
    }

    /// The saved move as it stands with these destinations, or nil.
    func liveState(_ store: DestinationStore) -> EdgeMoveState? {
        EdgeMoveState.live(state, destinations: store.destinations)
    }

    /// The move `destinationID` is part of, as source or target.
    func liveState(for destinationID: UUID, store: DestinationStore) -> EdgeMoveState? {
        liveState(store).flatMap { $0.involves(destinationID) ? $0 : nil }
    }

    // MARK: - Moving

    /// Starts a move, or goes on with the saved one (Continue Move, Try
    /// Again): both run the same steps, which skip what's done.
    func start(source: DestinationConfig, target: DestinationConfig, appState: AppState) {
        guard !isRunning else { return }
        let state = (self.state?.sourceId == source.id.uuidString && self.state?.targetId == target.id.uuidString && self.state?.phase == .copying)
            ? self.state! : EdgeMoveState(source: source.id, target: target.id)
        run = .starting
        task = Task { [weak self] in
            await self?.perform(state: state, appState: appState)
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func perform(state: EdgeMoveState, appState: AppState) async {
        let store = appState.destinationStore
        guard let source = store.destinations.first(where: { $0.id.uuidString == state.sourceId }),
              let target = store.destinations.first(where: { $0.id.uuidString == state.targetId }) else {
            run = .failed(String(localized: "This destination was removed."))
            return
        }
        do {
            guard let edge = source.edge, let edgeKey = EdgeKeychain.load(for: source.id) else { throw EdgeError.refusedKey }
            if let problem = EdgeMove.targetProblem(target, sourceID: source.id) { throw EdgeMove.OriginError(message: problem.message) }
            let sourceCredentials = try KeychainService.load(for: source.id)
            let targetCredentials = try KeychainService.load(for: target.id)
            let origin = try EdgeMove.origin(for: target, credentials: targetCredentials)

            // 2. The target first, what Edge reads now as the fallback.
            let client = EdgeClient(base: edge.url, edgeKey: edgeKey)
            let current = try await client.origins()
            try await client.putOrigins(EdgeMove.moveOrigins(target: origin, current: current.origins, hasR2: current.r2))
            self.state = state
            file.save(state)

            // 3. Copy.
            guard let sourceS3 = StorageBackends.make(config: source, credentials: sourceCredentials) as? S3Provider,
                  let targetS3 = StorageBackends.make(config: target, credentials: targetCredentials) as? S3Provider else {
                throw EdgeMove.OriginError(message: EdgeMove.TargetProblem.notS3.message)
            }
            let temp = try TempFiles.newFolder(in: TempFiles.copies)
            defer { try? FileManager.default.removeItem(at: temp) }
            run = .copying(EdgeMove.Progress())
            let result = try await EdgeMove.copyObjects(S3EdgeMoveStore(source: sourceS3, target: targetS3, temp: temp)) { [weak self] progress in
                self?.run = .copying(progress)
            }
            guard result.isComplete else {
                run = .incomplete(result)
                return
            }

            // 4. Hand over, with the destinations as they are now.
            guard let latestSource = store.destinations.first(where: { $0.id == source.id }),
                  let latestTarget = store.destinations.first(where: { $0.id == target.id }) else {
                throw EdgeMove.OriginError(message: String(localized: "This destination was removed."))
            }
            let finished = try EdgeMove.finish(source: latestSource, target: latestTarget, state: state, deps: Finishing(appState: appState, service: self))
            self.state = finished
            run = .finished
        } catch is CancellationError {
            run = .incomplete(EdgeMove.CopyResult(progress: EdgeMove.Progress(), cancelled: true, failures: []))
        } catch {
            moveLog.error("Move and Keep Links failed: \(error.localizedDescription, privacy: .public)")
            run = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Stop Reading the Old Bucket: `PUT origins [target]`, then the move is
    /// over.
    func stopReadingOldBucket(appState: AppState) {
        guard !isRunning, let state = liveState(appState.destinationStore), state.phase == .finished,
              let target = appState.destinationStore.destinations.first(where: { $0.id.uuidString == state.targetId }) else { return }
        let names = EdgeMoveNames(state: state, destinations: appState.destinationStore.destinations)
        run = .stopping
        task = Task { [weak self] in
            do {
                guard let edge = target.edge, let edgeKey = EdgeKeychain.load(for: target.id) else { throw EdgeError.refusedKey }
                let origin = try EdgeMove.origin(for: target, credentials: try KeychainService.load(for: target.id))
                try await EdgeClient(base: edge.url, edgeKey: edgeKey).putOrigins([origin])
                self?.stoppedNames = names
                self?.clear()
                self?.run = .stopped
            } catch {
                self?.run = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    /// Back to nothing to show once its sheet is closed, unless it runs.
    func dismissResult() {
        if !isRunning { run = .idle }
    }

    fileprivate func save(_ state: EdgeMoveState) {
        self.state = state
        file.save(state)
    }

    private func clear() {
        state = nil
        file.clear()
    }

    /// Finishing against this Mac's destinations, Keychain and Library.
    private struct Finishing: EdgeMoveFinishing {
        let appState: AppState
        let service: EdgeMoveService

        func save(_ destination: DestinationConfig) {
            appState.destinationStore.update(destination)
        }

        func moveEdgeKey(from: UUID, to: UUID) throws {
            guard let key = EdgeKeychain.load(for: from) else { throw EdgeError.refusedKey }
            try EdgeKeychain.save(key, for: to)
            EdgeKeychain.delete(for: from)
            // Same Worker, same events: the target goes on where the source was.
            if let events = EdgeEventsStore.load(from) { EdgeEventsStore.save(events, for: to) }
            EdgeEventsStore.forget(from)
            EdgeStatsCache.shared.forget(destinationID: from)
            EdgeStatsCache.shared.forget(destinationID: to)
        }

        func repointRecords(from: UUID, to target: DestinationConfig) {
            let repository = appState.repository
            let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.destinationID == from })
            for record in (try? repository.modelContext.fetch(descriptor)) ?? [] {
                record.destinationID = target.id
                record.destinationName = target.name
            }
            repository.modelContext.repointGalleryPlaces(from: from, to: target.id)
            repository.save()
            repository.library.repointGalleries(from: from, to: target.id)
            // New uploads go to the target too, where they get the same links.
            if appState.destinationStore.defaultDestination?.id == from {
                appState.destinationStore.setDefault(target)
            }
        }

        func saveState(_ state: EdgeMoveState) {
            service.save(state)
        }
    }
}
