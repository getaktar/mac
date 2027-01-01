import SwiftUI

/// Broken Links in the Library sidebar: what doesn't open, why, and one
/// fix per reason; links set aside sit in their own group.
struct BrokenLinksPage: View {
    let rows: [LibraryRow]
    /// The window's search left some links out.
    let isSearching: Bool
    let clearSearch: () -> Void
    let zoom: (UploadRecord) -> Void
    let menu: (UploadRecord) -> AnyView
    @Environment(AppState.self) private var appState
    @AppStorage(LinkHealthMonitor.defaultsKey) private var checksDaily = true
    @State private var bucketCheck: BucketCheckRequest?
    @State private var problem: String?
    /// The widest pair of buttons, in the app's language.
    @State private var actionsWidth: CGFloat = 230

    private var monitor: LinkHealthMonitor { appState.linkHealth }

    private var broken: [LibraryRow] {
        let ids = monitor.brokenIDs
        return ids.isEmpty ? [] : rows.filter { ids.contains($0.id) }
    }

    private var ignored: [LibraryRow] {
        let ids = monitor.ignoredBrokenIDs
        return ids.isEmpty ? [] : rows.filter { ids.contains($0.id) }
    }

    static func subtitle(count: Int, lastRun: Date?) -> String {
        let links = count == 1 ? String(localized: "1 link doesn\u{2019}t open") : String(localized: "\(count) links don\u{2019}t open")
        guard let lastRun else { return links }
        let checked = String(localized: "checked \(lastRun.formatted(.relative(presentation: .named)))")
        return "\(links) \u{00B7} \(checked)"
    }

    var body: some View {
        let broken = broken
        let ignored = ignored
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    Text("Aktar opens each link from this Mac once a day, starting with the newest. Nothing is sent to us; it\u{2019}s the same request your browser makes.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 16)
                    Button {
                        Task { await monitor.run() }
                    } label: {
                        Label(monitor.isRunning
                              ? String(localized: "Checking \(monitor.progress.done) of \(monitor.progress.total)\u{2026}")
                              : String(localized: "Check Now"), systemImage: "arrow.clockwise")
                    }
                    .disabled(monitor.isRunning)
                }
                .padding(14)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: AktarRadius.card))

                if broken.isEmpty, ignored.isEmpty, isSearching, !monitor.brokenIDs.isEmpty {
                    LibraryAltEmptyView(title: "Nothing to show", message: "No uploads match the search.", actionTitle: "Clear Search", action: clearSearch)
                } else if broken.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.circle").font(.system(size: 30, weight: .light)).foregroundStyle(AktarColor.successIcon)
                        Text("No broken links").font(.headline)
                        Text("Every link checked so far opens.").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    card(broken, ignoredGroup: false)
                }

                if !ignored.isEmpty {
                    Text("Ignored \u{00B7} \(ignored.count)")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                    card(ignored, ignoredGroup: true)
                }

                HStack(spacing: 10) {
                    Toggle("Check links every day", isOn: $checksDaily)
                        .toggleStyle(.switch)
                    Text("In History, broken rows show \u{201C}Link broken\u{201D} in orange.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .background {
            if let first = (broken.first ?? ignored.first)?.record {
                ZStack {
                    ForEach(Self.allActions, id: \.self) { kind in
                        HStack(spacing: 8) { actions(kind, first) }
                    }
                    Button("Stop Ignoring") {}
                }
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { actionsWidth = $0 }
                .hidden()
            }
        }
        .sheet(item: $bucketCheck) { request in
            BucketCheckView(config: request.config, credentials: request.credentials)
        }
        .alert("Couldn\u{2019}t do that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func card(_ list: [LibraryRow], ignoredGroup: Bool) -> some View {
        // Lazy: a bucket that stopped being public breaks every link in it.
        LazyVStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, row in
                VStack(spacing: 0) {
                    if index > 0 { Divider() }
                    self.row(row.record, ignoredGroup: ignoredGroup)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func row(_ record: UploadRecord, ignoredGroup: Bool) -> some View {
        let entry = monitor.entry(for: record.id)
        return HStack(spacing: 14) {
            LibraryFillThumbnail(record: record, side: 44)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(record.localFilename).lineLimit(1).truncationMode(.middle)
                Text(verbatim: record.shareURLString.replacingOccurrences(of: "https://", with: ""))
                    .font(AktarFont.mono)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(minWidth: 110, maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Label(ignoredGroup ? String(localized: "Deleted on purpose") : reason(entry), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AktarColor.warning)
                    .lineLimit(1)
                Text(verbatim: secondLine(record, entry: entry, ignoredGroup: ignoredGroup))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 150, maxWidth: 230, alignment: .leading)
            HStack(spacing: 8) {
                if ignoredGroup {
                    Button("Stop Ignoring") { monitor.stopIgnoring(record.id) }
                } else {
                    actions(ActionKind(entry?.state), record)
                }
            }
            .fixedSize()
            // The same in every row, so the reasons line up whatever the
            // buttons say.
            .frame(width: actionsWidth, alignment: .trailing)
        }
        .padding(14)
        .opacity(ignoredGroup ? 0.7 : 1)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { zoom(record) }
        .contextMenu { menu(record) }
    }

    private func reason(_ entry: LinkHealthMonitor.Entry?) -> String {
        switch entry?.state {
        case .notFound: String(localized: "404 \u{00B7} file is gone")
        case .forbidden: String(localized: "403 \u{00B7} not public anymore")
        case .serverError, .unreachable: String(localized: "Server doesn\u{2019}t answer")
        case let state?: LinkHealth.label(state, reason: entry?.reason)
        case nil: String(localized: "Not checked")
        }
    }

    private func secondLine(_ record: UploadRecord, entry: LinkHealthMonitor.Entry?, ignoredGroup: Bool) -> String {
        if ignoredGroup, let date = monitor.ignored[record.id] {
            return String(localized: "Ignored \(date.formatted(date: .abbreviated, time: .omitted))")
        }
        if let since = entry?.brokenSince {
            return String(localized: "Broken since \(LibraryDates.short(since))")
        }
        return record.destinationName
    }

    /// Which pair of buttons a link gets.
    private enum ActionKind: Hashable {
        case uploadAgain, checkBucket, retry

        init(_ state: LinkHealth.State?) {
            switch state {
            case .notFound: self = .uploadAgain
            case .forbidden: self = .checkBucket
            default: self = .retry
            }
        }
    }

    private static let allActions: [ActionKind] = [.uploadAgain, .checkBucket, .retry]

    @ViewBuilder
    private func actions(_ kind: ActionKind, _ record: UploadRecord) -> some View {
        switch kind {
        case .uploadAgain:
            // The row goes once the new file is up, not when it's picked.
            Button("Upload Again\u{2026}", systemImage: "arrow.up") {
                ReplaceFile.replace(record, using: appState.uploadManager)
            }
            .buttonStyle(.borderedProminent)
            Button("Remove") {
                appState.uploadManager.removeFromHistory(record)
                monitor.forget(record.id)
            }
        case .checkBucket:
            Button("Check Bucket\u{2026}") { openBucketCheck(record) }
                .buttonStyle(.borderedProminent)
            Button("Ignore") { monitor.ignore(record.id) }
        case .retry:
            let isChecking = monitor.rechecking.contains(record.id)
            Button("Retry") { Task { await monitor.recheck(record) } }
                .disabled(isChecking || monitor.isRunning)
                .overlay { if isChecking { ProgressView().controlSize(.mini) } }
            Button("Ignore") { monitor.ignore(record.id) }
        }
    }

    private func openBucketCheck(_ record: UploadRecord) {
        guard let destination = appState.destinationStore.destinations.first(where: { $0.id == record.destinationID }) else {
            problem = String(localized: "This destination isn\u{2019}t on this Mac.")
            return
        }
        do {
            bucketCheck = BucketCheckRequest(config: destination, credentials: try KeychainService.load(for: destination.id))
        } catch {
            problem = String(localized: "No credentials found in Keychain for this destination.")
        }
    }
}
