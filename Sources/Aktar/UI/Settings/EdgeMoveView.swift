import SwiftUI

/// Move and Keep Links (docs/aktar-edge.md, O4), in the Edge setup sheet's
/// layout: pick another S3-compatible destination and confirm, then the
/// copy with its progress, then Stop Reading the Old Bucket. The move runs
/// in `EdgeMoveService`, so closing the sheet doesn't stop it.
struct EdgeMoveView: View {
    /// The destination whose Edge section opened the sheet.
    let destination: DestinationConfig
    /// Pick a target, or go on with the saved move.
    let picking: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var appState

    @State private var targetID: UUID?
    @State private var confirmed = false

    private var service: EdgeMoveService { EdgeMoveService.shared }
    private var store: DestinationStore { appState.destinationStore }

    private enum Step {
        case pick, copying, done
    }

    private var step: Step {
        if picking && !confirmed { return .pick }
        switch service.run {
        case .finished, .stopping, .stopped: return .done
        case .idle: return service.liveState(store)?.phase == .finished ? .done : .copying
        default: return .copying
        }
    }

    /// The move's two destinations: the saved move's, or this one and the
    /// picked target.
    private var pair: (source: DestinationConfig, target: DestinationConfig?) {
        if !(picking && !confirmed), let state = service.state,
           let source = store.destinations.first(where: { $0.id.uuidString == state.sourceId }) {
            return (source, store.destinations.first { $0.id.uuidString == state.targetId })
        }
        let source = store.destinations.first { $0.id == destination.id } ?? destination
        return (source, targetID.flatMap { id in store.destinations.first { $0.id == id } })
    }

    /// The links' host: the source's Edge while copying, the target's after.
    private var host: String {
        if let names = savedNames { return names.host }
        let (source, target) = pair
        return source.edge?.host ?? target?.edge?.host ?? URL(string: source.publicBaseURL)?.host ?? source.publicBaseURL
    }

    /// The saved move's names: after Stop Reading the ones kept from its
    /// state, which is gone by then; nil while a target is being picked.
    private var savedNames: EdgeMoveNames? {
        if service.run == .stopped { return service.stoppedNames }
        guard !(picking && !confirmed), let state = service.state else { return nil }
        return EdgeMoveNames(state: state, destinations: store.destinations)
    }

    /// The result's names: the saved move's, else this sheet's pair.
    private var names: EdgeMoveNames {
        if let savedNames { return savedNames }
        let (source, target) = pair
        return EdgeMoveNames(source: source.name, target: target?.name ?? "", host: host, sourceId: source.id.uuidString)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Form { content }
                .formStyle(.grouped)
            Divider()
            buttons
                .padding()
        }
        .frame(width: 520, height: 580)
        .onAppear {
            // Continue Move: the saved move goes on at once.
            if !picking, service.run == .idle, service.liveState(store)?.phase == .copying { continueMove() }
        }
        .onDisappear { service.dismissResult() }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .pick: pickForm
        case .copying: copyingForm
        case .done: doneForm
        }
    }

    // MARK: - Pick

    @ViewBuilder
    private var pickForm: some View {
        let source = pair.source
        let targets = EdgeMove.targets(for: source, among: store.destinations)
        Section {
            if targets.isEmpty {
                Text("Add another S3-compatible destination first, then move the files there.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(targets, id: \.destination.id) { item in
                targetRow(item.destination, problem: item.problem)
            }
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Move To")
                    .font(AktarFont.Sheet.title)
                    .foregroundStyle(.primary)
                Text("Edge reads the new bucket first and the old one for anything not copied yet.")
                    .font(AktarFont.Sheet.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .textCase(nil)
            .padding(.bottom, 4)
        }

        if let target = pair.target {
            Section {
                Text("Files are copied to \(target.name). Links on \(host) keep working during and after the move; new uploads go to \(target.name) with the same links.")
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                Label("Aktar gives the Worker \(target.name)\u{2019}s access keys, encrypted with the edge key, so it can read the files.", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func targetRow(_ target: DestinationConfig, problem: EdgeMove.TargetProblem?) -> some View {
        Button {
            targetID = target.id
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: targetID == target.id ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(targetID == target.id ? AktarColor.signal : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: target.name)
                    Text(verbatim: problem?.message ?? target.storageLocation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(problem != nil)
        .opacity(problem == nil ? 1 : 0.55)
        .accessibilityAddTraits(targetID == target.id ? .isSelected : [])
    }

    // MARK: - Copying

    @ViewBuilder
    private var copyingForm: some View {
        Section {
            switch service.run {
            case .idle, .starting:
                progressRow(EdgeMove.listingText(0), fraction: nil)
            case .copying(let progress):
                if progress.listing {
                    progressRow(EdgeMove.listingText(progress.total), fraction: nil)
                } else {
                    progressRow(EdgeMove.copiedText(progress), fraction: progress.total == 0 ? 1 : Double(progress.copied + progress.failed) / Double(progress.total))
                }
            case .incomplete(let result):
                if result.cancelled {
                    Label("The move was stopped. Continue it later: files already copied are skipped.", systemImage: "pause.circle.fill")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !result.progress.listing, result.progress.total > 0 {
                        Text(verbatim: EdgeMove.copiedText(result.progress))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Label(EdgeMove.copiedText(result.progress), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(result.failures.prefix(5), id: \.key) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: failure.key)
                                .font(AktarFont.Sheet.mono)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(verbatim: failure.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            default:
                EmptyView()
            }
        } header: {
            if let target = pair.target {
                Text("Moving to \(target.name)\u{2026}")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Links on \(host) keep working while the files are copied.")
                Text("You can close this window: the move goes on while Aktar runs, and Continue Move picks it up after a restart.")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func progressRow(_ text: String, fraction: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(verbatim: text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    // MARK: - Done

    @ViewBuilder
    private var doneForm: some View {
        let moved = names
        let targetName = moved.target
        let host = moved.host
        let sourceName = moved.source
        switch service.run {
        case .stopped:
            Section {
                Label("Edge reads only from \(targetName) now.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("The files in \(sourceName) can be deleted when you no longer need them.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if moved.showsNoPublicAddress(store.destinations) {
                    Text(verbatim: EdgeMove.noPublicAddressText(source: sourceName, host: host, target: targetName))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        default:
            Section {
                Label("The files are on \(targetName) now.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Links on \(host) are served from \(targetName), and new uploads to it get the same links. Edge still reads \(sourceName) for anything missing.")
                    .fixedSize(horizontal: false, vertical: true)
                if moved.showsNoPublicAddress(store.destinations) {
                    Text(verbatim: EdgeMove.noPublicAddressText(source: sourceName, host: host, target: targetName))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Stop Reading the Old Bucket") { service.stopReadingOldBucket(appState: appState) }
                        .disabled(service.isRunning)
                    if service.run == .stopping {
                        ProgressView().controlSize(.small)
                    }
                }
                if case .failed(let message) = service.run {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text("Once Edge stops reading the old bucket, the files in \(sourceName) can be deleted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Buttons

    @ViewBuilder
    private var buttons: some View {
        HStack {
            if service.isRunning, step == .copying {
                ProgressView().controlSize(.small)
            }
            Spacer()
            switch step {
            case .pick:
                Button("Cancel") { dismiss() }
                Button("Move") { startMove() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pair.target == nil || service.isRunning)
            case .copying:
                if service.isRunning {
                    Button("Cancel") { service.cancel() }
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Close") { dismiss() }
                    Button("Try Again") { continueMove() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(pair.target == nil)
                }
            case .done:
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func startMove() {
        let (source, target) = pair
        guard let target, EdgeMove.targetProblem(target, sourceID: source.id) == nil else { return }
        confirmed = true
        service.start(source: source, target: target, appState: appState)
    }

    private func continueMove() {
        let (source, target) = pair
        guard let target else { return }
        service.start(source: source, target: target, appState: appState)
    }

    // MARK: - Layout

    private var stepIndex: Int {
        switch step {
        case .pick: 0
        case .copying: 1
        case .done: service.run == .stopped ? 3 : 2
        }
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(red: 0.66, green: 0.29, blue: 0.0))
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.50, blue: 0.13).opacity(0.16)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Move and Keep Links").font(AktarFont.Sheet.title)
                    Text(verbatim: "\(step == .done ? names.source : pair.source.name) \u{00B7} \(host)")
                        .font(AktarFont.Sheet.small)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider()
            SetupStepper(titles: [String(localized: "Move To"), String(localized: "Copy"), String(localized: "Done")], current: stepIndex)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
        }
    }
}
