import SwiftUI

/// "Comments and Reactions" in the details of an upload with a share page
/// on a destination with Aktar Edge (docs/aktar-edge.md, E4): the page's
/// toggle, its reaction counts and its comments with Delete. Nothing
/// without Edge or without a page.
struct EdgeCommentsSection: View {
    let record: UploadRecord

    @Environment(AppState.self) private var appState

    private enum Load: Equatable {
        case loading
        case loaded(EdgePageSettings, [EdgeComment])
        case failed(String)
    }

    @State private var load: Load = .loading
    @State private var saving = false
    @State private var deleting: Set<Int> = []
    @State private var error: String?
    @State private var justCopied = false

    private var context: (edge: EdgeSettings, edgeKey: String?, pageKey: String)? {
        guard let pageKey = record.sharePageKey, pageKey.hasSuffix(".html"), !record.isEncrypted,
              let destination = appState.destinationStore.destination(for: record), let edge = destination.edge else { return nil }
        return (edge, EdgeKeychain.load(for: destination.id), pageKey)
    }

    var body: some View {
        if let context {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Comments and Reactions").font(.subheadline.bold()).foregroundStyle(.secondary)
                    Spacer()
                    if case .loaded(let settings, _) = load {
                        // The page's own switch; the title is its label.
                        Toggle("Comments and Reactions", isOn: Binding(
                            get: { settings.isOn },
                            set: { value in Task { await setOn(value, context: context) } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(saving)
                    }
                }
                content(context)
                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .task(id: "\(record.id)|\(context.pageKey)|\(context.edge.url)") { await reload(context) }
        }
    }

    @ViewBuilder
    private func content(_ context: (edge: EdgeSettings, edgeKey: String?, pageKey: String)) -> some View {
        switch load {
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Loading\u{2026}").font(.callout).foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again") { Task { await reload(context) } }
                .controlSize(.small)
        case .loaded(let settings, let comments):
            Text(context.edge.turnstileSiteKey != nil
                ? LocalizedStringKey("Comments are checked by Turnstile.")
                : LocalizedStringKey("Comments are checked by rate limits only."))
                .font(.caption)
                .foregroundStyle(.secondary)

            if settings.isOn, context.edge.mode == .workersDev, let link = EdgeFeedback.edgePageLink(edge: context.edge, pageKey: context.pageKey) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Comments show only on the page\u{2019}s Edge link.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(justCopied ? LocalizedStringKey("Copied") : LocalizedStringKey("Copy Edge Link")) {
                        ClipboardService.copy(link.absoluteString)
                        justCopied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            justCopied = false
                        }
                    }
                    .controlSize(.small)
                }
            }

            let reactions = settings.orderedReactions
            if !reactions.isEmpty {
                HStack(spacing: 12) {
                    ForEach(reactions, id: \.emoji) { reaction in
                        Text(verbatim: "\(reaction.emoji) \(reaction.count.formatted())")
                            .font(.callout)
                    }
                }
                .accessibilityElement(children: .combine)
            }

            if comments.isEmpty {
                if settings.isOn {
                    Text("No comments yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(comments) { comment in row(comment, context: context) }
            }
        }
    }

    private func row(_ comment: EdgeComment, context: (edge: EdgeSettings, edgeKey: String?, pageKey: String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(comment.name.isEmpty ? String(localized: "Anonymous") : comment.name)
                        .font(.callout.bold())
                    Text(comment.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: comment.body)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Delete", role: .destructive) { Task { await delete(comment, context: context) } }
                .controlSize(.small)
                .disabled(deleting.contains(comment.id))
        }
    }

    // MARK: - Requests

    private func client(_ context: (edge: EdgeSettings, edgeKey: String?, pageKey: String)) throws -> EdgeClient {
        guard let key = context.edgeKey else { throw EdgeError.refusedKey }
        return EdgeClient(base: context.edge.url, edgeKey: key)
    }

    private func reload(_ context: (edge: EdgeSettings, edgeKey: String?, pageKey: String)) async {
        error = nil
        if case .loaded = load {} else { load = .loading }
        do {
            let client = try client(context)
            let settings = try await client.page(context.pageKey)
            // Comments made while they were on stay listed after turning off.
            let comments = try await client.comments(page: context.pageKey)
            load = .loaded(settings, comments)
        } catch {
            load = .failed(Self.message(error))
        }
    }

    private func setOn(_ on: Bool, context: (edge: EdgeSettings, edgeKey: String?, pageKey: String)) async {
        guard case .loaded(let settings, let comments) = load else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            var saved = try await client(context).setPage(context.pageKey, on: on)
            saved.reactionCounts = settings.reactionCounts
            load = .loaded(saved, comments)
        } catch {
            self.error = Self.message(error)
        }
    }

    private func delete(_ comment: EdgeComment, context: (edge: EdgeSettings, edgeKey: String?, pageKey: String)) async {
        deleting.insert(comment.id)
        error = nil
        defer { deleting.remove(comment.id) }
        do {
            try await client(context).deleteComment(id: comment.id)
            if case .loaded(let settings, let comments) = load {
                load = .loaded(settings, comments.filter { $0.id != comment.id })
            }
        } catch {
            self.error = Self.message(error)
        }
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
