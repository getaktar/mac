import SwiftUI

/// The destination form's Advanced > Aktar Edge (docs/aktar-edge.md, "Where"):
/// Set Up Aktar Edge… without it; with it the address, the version and its
/// health, and Update and Remove. Changes here are saved at once, like the
/// setup itself, not with the form's Save.
struct EdgeFormSection: View {
    let destinationID: UUID
    /// A destination that isn't saved yet can't have Edge.
    let isSaved: Bool

    @Environment(AppState.self) private var appState

    private enum Health: Equatable {
        case checking
        case answering(EdgeInfo)
        case failing(String)
    }

    @State private var health: Health = .checking
    @State private var sheet: EdgeSetupView.Mode?

    private var destination: DestinationConfig? {
        appState.destinationStore.destinations.first { $0.id == destinationID }
    }

    var body: some View {
        Group {
            if let destination, let edge = destination.edge {
                edgeSections(edge, destination: destination)
            } else {
                setUpSection
            }
        }
        .sheet(item: Binding(get: { sheet.map(SheetItem.init) }, set: { sheet = $0?.mode })) { item in
            if let destination {
                EdgeSetupView(mode: item.mode, destination: destination)
                    .environment(appState)
            }
        }
    }

    private struct SheetItem: Identifiable {
        let mode: EdgeSetupView.Mode
        var id: String { "\(mode)" }
    }

    private var setUpSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Counts, download limits, longer private links and comments, run by a Worker in your own Cloudflare account.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set Up Aktar Edge\u{2026}") { sheet = .install }
                    .disabled(!isSaved)
            }
        } header: {
            Text(verbatim: "Aktar Edge")
        } footer: {
            if !isSaved {
                Text("Save the destination first, then set up Aktar Edge.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func edgeSections(_ edge: EdgeSettings, destination: DestinationConfig) -> some View {
        Section {
            LabeledContent("Address") {
                Text(verbatim: edge.url)
                    .font(AktarFont.Sheet.mono)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            LabeledContent("Runs") {
                Text(edge.mode == .route ? LocalizedStringKey("On your domain") : LocalizedStringKey("On a workers.dev address"))
            }
            versionRow(edge)
        } header: {
            Text(verbatim: "Aktar Edge")
        } footer: {
            Text(edge.mode == .route
                ? LocalizedStringKey("Views of every link are counted.")
                : LocalizedStringKey("Views are counted for share pages and links made with Edge."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task(id: edge.url) { await checkHealth(edge) }

        Section {
            HStack {
                Button("Remove Edge\u{2026}") { sheet = .remove }
                Spacer()
            }
        }
    }

    @ViewBuilder
    private func versionRow(_ edge: EdgeSettings) -> some View {
        switch health {
        case .checking:
            LabeledContent("Version") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    if let version = edge.version { Text(verbatim: version) }
                }
            }
        case .answering(let info):
            LabeledContent("Version") {
                Text(verbatim: info.version)
            }
            switch EdgeVersion.state(deployed: info.version) {
            case .upToDate:
                Label("Up to date", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .updateAvailable(let version):
                HStack {
                    Label(String(localized: "Version \(version) available"), systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(AktarColor.signal)
                    Spacer()
                    Button("Update Edge\u{2026}") { sheet = .update }
                }
            case .newerThanApp:
                Text("Edge is newer than this app. Update Aktar to manage it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failing(let message):
            VStack(alignment: .leading, spacing: 2) {
                Label("Edge doesn\u{2019}t answer", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Try Again") { Task { await checkHealth(edge) } }
        }
    }

    private func checkHealth(_ edge: EdgeSettings) async {
        health = .checking
        do {
            let info = try await EdgeClient(base: edge.url, edgeKey: nil).info()
            health = .answering(info)
            appState.destinationStore.noteEdgeVersion(info.version, for: destinationID)
        } catch let error as EdgeError {
            health = .failing(error.detail ?? error.errorDescription ?? "")
        } catch {
            health = .failing(error.localizedDescription)
        }
    }
}
