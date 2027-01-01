import SwiftUI
import AppKit

// The layouts that look at everything at once: Board, Columns,
// Collections, Overview and Storage map.

// MARK: - Board

struct LibraryBoardLayout: View {
    let context: LibraryAltContext
    @Environment(AppState.self) private var appState
    /// The column a card is dragged over, to copy it there.
    @State private var dropTarget: UUID?
    @State private var grouped = LibraryMemo<Grouping, [Column]>()

    private struct Grouping: Equatable {
        let list: Int
        let destinations: [DestinationConfig]
    }

    private struct Column: Identifiable {
        let id: UUID
        let name: String
        let destination: DestinationConfig?
        let rows: [LibraryRow]
        let bytes: Int

        init(id: UUID, name: String, destination: DestinationConfig?, rows: [LibraryRow]) {
            self.id = id
            self.name = name
            self.destination = destination
            self.rows = rows
            bytes = rows.reduce(0) { $0 + $1.byteSize }
        }
    }

    private var columns: [Column] {
        let destinations = appState.destinationStore.destinations
        return grouped.value(for: Grouping(list: context.list.version, destinations: destinations)) {
            let rows = Dictionary(grouping: context.rows, by: \.destinationID)
            var result = destinations.map { destination in
                Column(id: destination.id, name: destination.name, destination: destination, rows: rows[destination.id] ?? [])
            }
            // Synced from elsewhere: a column too, without the details.
            for (id, rows) in rows where !result.contains(where: { $0.id == id }) {
                result.append(Column(id: id, name: rows.first?.destinationName ?? "", destination: nil, rows: rows))
            }
            return result
        }
    }

    var body: some View {
        let columns = columns
        let selection = context.selection.wrappedValue
        let largest = max(1, columns.map(\.bytes).max() ?? 1)
        // Uploads under way show in their destination's column; the Outbox
        // keeps what waits or failed.
        let queued = appState.uploadManager.queuedJobs.filter { !$0.isSending } + appState.uploadManager.failedJobs
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(columns) { column in
                    columnView(column, largest: largest, selection: selection)
                }
                outbox(queued)
            }
            .padding(16)
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func columnShell<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14)
            .frame(width: 290)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.06)))
    }

    private func columnView(_ column: Column, largest: Int, selection: Set<UUID>) -> some View {
        columnShell {
            HStack(spacing: 10) {
                if let destination = column.destination {
                    ProviderTile(preset: destination.preset, size: 32)
                } else {
                    Image(systemName: "icloud").frame(width: 32, height: 32)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: column.name).fontWeight(.semibold).lineLimit(1)
                    if let destination = column.destination {
                        Text(verbatim: "\(destination.preset.displayName) \u{00B7} \(destination.storageLocation)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else {
                        Text("Not on this Mac").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(verbatim: "\(column.rows.count)").foregroundStyle(.secondary)
            }
            ProgressView(value: Double(column.bytes), total: Double(largest))
                .tint(AktarColor.signal)
            Text("\(LibraryBytes.string(column.bytes)) in history")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(spacing: 8) {
                    // A copy dragged here (or any upload to it) while it goes up.
                    ForEach(appState.uploadManager.jobs.filter { $0.isSending && $0.destination.id == column.id }) { job in
                        sendingCard(job)
                    }
                    ForEach(column.rows) { row in card(row, selected: selection.contains(row.id)) }
                }
            }
        }
        .overlay {
            if dropTarget == column.id {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .dropDestination(for: String.self) { items, _ in
            // A card dragged here from another column: copied here, after
            // a confirmation.
            guard let destination = column.destination else { return false }
            let ids = Set(items.flatMap { $0.split(separator: "\n") }.compactMap { UUID(uuidString: String($0)) })
            let dropped = context.rows.filter { ids.contains($0.id) && $0.destinationID != destination.id }
            guard !dropped.isEmpty else { return false }
            context.actions.copy(dropped.map(\.id), to: destination, moving: false)
            return true
        } isTargeted: { targeted in
            if targeted, column.destination != nil {
                dropTarget = column.id
            } else if dropTarget == column.id {
                dropTarget = nil
            }
        }
    }

    /// A card's help: how to copy it to another destination, or why it
    /// can't be.
    private func copyHelp(_ record: UploadRecord) -> String {
        guard appState.destinationStore.destinations.count > 1 else { return "" }
        if let reason = BulkEligibility.reason(appState.uploadManager.copyItem(record), for: .copyTo) {
            return reason.help
        }
        return String(localized: "Drag to another destination to copy it there")
    }

    private func card(_ row: LibraryRow, selected: Bool) -> some View {
        let record = row.record
        return HStack(spacing: 10) {
            LibraryFillThumbnail(record: record, side: 40)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(record.localFilename).lineLimit(1).truncationMode(.middle)
                Text(verbatim: "\(LibraryBytes.string(record.byteSize)) \u{00B7} \(LibraryDates.short(record.createdAt))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { context.zoom(record) }
        .onTapGesture { context.click(row) }
        .contextMenu { context.menu(record) }
        .draggable(context.dragPayload(for: row))
        .help(copyHelp(record))
    }

    /// An upload going to this column's destination, with its progress.
    private func sendingCard(_ job: UploadJob) -> some View {
        HStack(spacing: 10) {
            KindTile(filename: job.displayName)
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
                Text(job.displayName).lineLimit(1).truncationMode(.middle)
                if case .uploading(let progress) = job.state {
                    ProgressView(value: progress).tint(AktarColor.signal)
                }
                if job.isDownloading {
                    Text("Downloading the link\u{2026}").font(.caption).foregroundStyle(.secondary)
                } else if job.resuming {
                    Text("Resuming upload\u{2026}").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Uploading\u{2026}").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AktarColor.signal.opacity(0.35)))
    }

    private func outbox(_ jobs: [UploadJob]) -> some View {
        columnShell {
            HStack(spacing: 10) {
                Image(systemName: "hourglass")
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Outbox").fontWeight(.semibold)
                    Text("Uploads when you\u{2019}re online").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(verbatim: "\(jobs.count)").foregroundStyle(.secondary)
            }
            if jobs.isEmpty {
                Text("Nothing waiting.").font(.callout).foregroundStyle(.secondary).padding(.top, 6)
            }
            ForEach(jobs) { job in
                HStack(spacing: 10) {
                    KindTile(filename: job.displayName)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.displayName).lineLimit(1).truncationMode(.middle)
                        if let message = job.failureMessage {
                            Text(verbatim: message).font(.caption).foregroundStyle(.red).lineLimit(1)
                        } else if case .offline = job.state {
                            Text("Waiting for a connection").font(.caption).foregroundStyle(AktarColor.warning)
                        } else {
                            Text("Waiting\u{2026}").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if job.failureMessage != nil {
                        Button("Retry") { appState.uploadManager.retry(job) }.controlSize(.small)
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

// MARK: - Columns

/// One listing per opened folder, so the columns to the left stay put.
@MainActor
@Observable
final class LibraryColumnsModel {
    enum Listing {
        case loading
        case failed(String)
        case loaded(folders: [String], objects: [BucketObject])
    }

    private(set) var listings: [String: Listing] = [:]
    @ObservationIgnored private var backends: [UUID: any StorageBackend] = [:]

    func listing(_ destination: DestinationConfig, prefix: String, among all: [DestinationConfig]) -> Listing {
        let key = "\(destination.id.uuidString)|\(prefix)"
        if let listing = listings[key] { return listing }
        listings[key] = .loading
        Task { await load(destination, prefix: prefix, key: key, among: all) }
        return .loading
    }

    func reload() { listings = [:] }

    private func load(_ destination: DestinationConfig, prefix: String, key: String, among all: [DestinationConfig]) async {
        do {
            let backend: any StorageBackend
            if let existing = backends[destination.id] {
                backend = existing
            } else {
                backend = StorageBackends.make(config: destination, credentials: try KeychainService.load(for: destination.id))
                backends[destination.id] = backend
            }
            let hidden = ThumbnailKeys.bucketPrefixes(for: destination, among: all) + [SyncLayout.rootPrefix]
            var folders: [String] = []
            var objects: [BucketObject] = []
            var token: String?
            // A column shows up to a few thousand entries.
            repeat {
                let page = try await backend.list(prefix: prefix, continuationToken: token)
                folders += page.folders.filter { !ThumbnailKeys.isHiddenFolder($0, prefixes: hidden) && $0 != Trash.prefix }
                objects += page.objects.filter { !ThumbnailKeys.isThumbnail($0.key, prefixes: hidden) && !Trash.isTrashKey($0.key) }
                token = page.nextContinuationToken
            } while token != nil && objects.count < 5000
            listings[key] = .loaded(folders: folders.sorted { $0.localizedStandardCompare($1) == .orderedDescending }, objects: objects.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending })
        } catch {
            if let error = error as? KeychainError, case .notFound = error {
                listings[key] = .failed(String(localized: "No credentials found in Keychain for this destination."))
            } else {
                listings[key] = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }
}

struct LibraryColumnsLayout: View {
    let context: LibraryAltContext
    let model: LibraryColumnsModel
    let browser: (DestinationConfig) -> BucketBrowserModel
    @Environment(AppState.self) private var appState
    @State private var destinationID: UUID?
    /// Opened folders, outermost first ("2026/", "2026/12/").
    @State private var path: [String] = []
    @State private var objectKey: String?
    /// The selected object's presigned link with Aktar Edge.
    @State private var ownRead: (key: String, url: URL?)?
    @State private var uploaded = LibraryMemo<Uploaded, UploadRecord?>()

    private struct Uploaded: Equatable {
        let list: Int
        let destination: UUID
        let key: String
    }

    /// The upload that put this object there.
    private func record(of key: String, in destination: UUID) -> UploadRecord? {
        uploaded.value(for: Uploaded(list: context.list.version, destination: destination, key: key)) {
            context.rows.first { $0.destinationID == destination && $0.record.objectKey == key }?.record
        }
    }

    private var destinations: [DestinationConfig] {
        appState.destinationStore.destinations.filter(\.capabilities.list)
    }

    private var destination: DestinationConfig? {
        destinations.first { $0.id == destinationID }
    }

    var body: some View {
        VStack(spacing: 0) {
            LibrarySidePanel(mainMinimum: 460) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        destinationColumn
                        if let destination {
                            ForEach(Array(([""] + path).enumerated()), id: \.offset) { depth, prefix in
                                Divider()
                                folderColumn(destination, prefix: prefix, depth: depth)
                            }
                        }
                    }
                }
            } panel: {
                preview
            }
            Divider()
            pathBar
        }
        .overlay {
            if destinations.isEmpty {
                LibraryAltEmptyView(title: "No buckets to browse", message: "Add a destination that can list its files to browse it here.")
            }
        }
    }

    private var destinationColumn: some View {
        List(destinations, selection: Binding(get: { destinationID }, set: { id in
            destinationID = id
            path = []
            objectKey = nil
        })) { destination in
            Label(destination.name, systemImage: destination.preset.symbolName)
                .badge(Text(Image(systemName: "chevron.right")))
                .tag(destination.id)
        }
        .frame(width: 200)
    }

    @ViewBuilder
    private func folderColumn(_ destination: DestinationConfig, prefix: String, depth: Int) -> some View {
        switch model.listing(destination, prefix: prefix, among: appState.destinationStore.destinations) {
        case .loading:
            LibrarySkeletonRows().frame(width: 230).frame(maxHeight: .infinity, alignment: .top)
        case .failed(let message):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(AktarColor.warning)
                Text(verbatim: message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Try Again") { model.reload() }
            }
            .padding(12)
            .frame(width: 230)
            .frame(maxHeight: .infinity)
        case .loaded(let folders, let objects):
            let opened = depth < path.count ? path[depth] : nil
            List {
                ForEach(folders, id: \.self) { folder in
                    let name = String(folder.dropFirst(prefix.count).dropLast())
                    HStack {
                        Image(systemName: "folder").foregroundStyle(AktarColor.signal)
                        Text(verbatim: name)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(opened == folder ? Color.accentColor.opacity(0.2) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        path = Array(path.prefix(depth)) + [folder]
                        objectKey = nil
                    }
                }
                ForEach(objects) { object in
                    HStack {
                        Image(systemName: FileKindIcon.symbolName(for: object.name)).foregroundStyle(AktarColor.signal)
                        Text(verbatim: object.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(objectKey == object.key ? Color.accentColor.opacity(0.2) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        path = Array(path.prefix(depth))
                        objectKey = object.key
                    }
                }
                if folders.isEmpty && objects.isEmpty {
                    Text("Empty folder").foregroundStyle(.secondary)
                }
            }
            .frame(width: 230)
        }
    }

    private var selectedObject: BucketObject? {
        guard let destination, let objectKey else { return nil }
        let prefix = path.last ?? ""
        if case .loaded(_, let objects) = model.listing(destination, prefix: prefix, among: appState.destinationStore.destinations) {
            return objects.first { $0.key == objectKey }
        }
        return nil
    }

    @ViewBuilder
    private var preview: some View {
        if let destination, let object = selectedObject {
            let bucket = browser(destination)
            let record = record(of: object.key, in: destination.id)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Group {
                        if let record {
                            LibraryFillThumbnail(record: record, contentMode: .fit)
                        } else if (object.name as NSString).pathExtension.lowercased().range(of: "^(png|jpe?g|gif|webp|heic)$", options: .regularExpression) != nil,
                                  EdgeOwnReads.readsBucket(destination) || bucket.publicURL(for: object.key) != nil {
                            // With Aktar Edge, a presigned link to the bucket:
                            // the public one would count a download.
                            let readsBucket = EdgeOwnReads.readsBucket(destination)
                            let readKey = destination.id.uuidString + "\n" + object.key
                            let resolved = ownRead?.key == readKey
                            RemoteImage(url: readsBucket ? (resolved ? ownRead?.url : nil) : bucket.publicURL(for: object.key),
                                        pending: readsBucket && !resolved, key: object.previewKey(in: destination)) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().aspectRatio(contentMode: .fit)
                                } else {
                                    KindTile(filename: object.name)
                                }
                            }
                            .task(id: readKey) {
                                guard readsBucket else { return }
                                ownRead = (readKey, await bucket.previewURL(for: object.key))
                            }
                        } else {
                            KindTile(filename: object.name)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: object.name).font(.headline).lineLimit(2)
                        if let record {
                            Text("Uploaded as \(record.localFilename)").foregroundStyle(.secondary)
                        }
                    }
                    infoRow("Size", LibraryBytes.string(Int(object.size)))
                    if let modified = object.lastModified {
                        infoRow("Modified", modified.formatted(date: .abbreviated, time: .shortened))
                    }
                    infoRow("Key", object.key)
                    HStack {
                        Button("Copy Link", systemImage: "doc.on.doc") { bucket.copyPublicURLs([object.key]) }
                            .buttonStyle(.borderedProminent)
                        if let record {
                            Button("Show in History") {
                                context.selection.wrappedValue = [record.id]
                                context.zoom(record)
                            }
                        }
                    }
                }
                .padding(16)
            }
        } else {
            Text("Select a file to see it here.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func infoRow(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value).font(AktarFont.mono).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private var pathBar: some View {
        HStack(spacing: 6) {
            if let destination {
                Image(systemName: destination.preset.symbolName).foregroundStyle(.secondary)
                Text(verbatim: destination.storageRootName)
                ForEach(path, id: \.self) { folder in
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(verbatim: String(folder.dropLast().split(separator: "/").last ?? ""))
                }
                if let objectKey {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                    Text(verbatim: String(objectKey.split(separator: "/").last ?? ""))
                }
                Spacer()
                if case .loaded(_, let objects) = model.listing(destination, prefix: path.last ?? "", among: appState.destinationStore.destinations) {
                    Text(verbatim: "\(String(localized: "\(objects.count) objects")) \u{00B7} \(LibraryBytes.string(Int(objects.reduce(Int64(0)) { $0 + $1.size })))")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Pick a bucket on the left.").foregroundStyle(.secondary)
                Spacer()
            }
        }
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}

// MARK: - Collections

struct LibraryCollectionsLayout: View {
    let context: LibraryAltContext
    let inspector: AnyView
    let newCollection: () -> Void
    @Environment(AppState.self) private var appState
    @State private var opened: UUID?
    @State private var members = LibraryMemo<Members, [UUID: LibraryList]>()

    private struct Members: Equatable {
        let list: Int
        let library: Int
    }

    var body: some View {
        let snapshot = appState.repository.library.snapshot
        if let opened, let collection = snapshot.collection(opened) {
            let list = members(of: opened)
            let members = list.rows
            VStack(spacing: 0) {
                HStack {
                    Button("Collections", systemImage: "chevron.left") { self.opened = nil }
                        .buttonStyle(.borderless)
                    Text(verbatim: "\u{203A} \(collection.name)").font(.headline)
                    Spacer()
                    Button("Share as Gallery\u{2026}") { context.actions.requestGallery(members.map(\.id)) }
                        .disabled(members.isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
                if members.isEmpty {
                    LibraryAltEmptyView(title: "This collection is empty", message: "Drag uploads onto it, or use Add to Collection.")
                } else {
                    LibraryGridLayout(context: LibraryAltContext(
                        list: list, selection: context.selection, actions: context.actions, deleting: context.deleting,
                        copy: context.copy, trash: context.trash, zoom: context.zoom, upload: context.upload, menu: context.menu
                    ), inspector: inspector)
                }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 360), spacing: 22)], alignment: .leading, spacing: 22) {
                    ForEach(snapshot.collections, id: \.id) { collection in card(collection) }
                    Button(action: newCollection) {
                        Color.clear
                        .aspectRatio(16 / 10, contentMode: .fit)
                        .overlay {
                            VStack(spacing: 8) {
                                Image(systemName: "plus").font(.title)
                                Text("New Collection")
                            }
                            .foregroundStyle(.secondary)
                        }
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).foregroundStyle(.secondary))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(20)
            }
        }
    }

    private func members(of id: UUID) -> LibraryList {
        let library = appState.repository.library
        let snapshot = library.snapshot
        let lists = members.value(for: Members(list: context.list.version, library: library.revision)) {
            let byID = Dictionary(context.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return Dictionary(uniqueKeysWithValues: Set(snapshot.collections.map(\.id)).map { id in
                (id, LibraryList(snapshot.memberships(.collection, groupID: id).compactMap { byID[$0] }))
            })
        }
        return lists[id] ?? LibraryList([])
    }

    private func card(_ collection: LibraryCollection) -> some View {
        let members = members(of: collection.id).rows
        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                HStack(spacing: 4) {
                    cover(members.first?.record)
                        .frame(width: proxy.size.width * 0.66)
                    VStack(spacing: 4) {
                        cover(members.dropFirst().first?.record)
                        cover(members.dropFirst(2).first?.record)
                    }
                }
            }
            .aspectRatio(16 / 10, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1)))
            Text(verbatim: collection.name).font(.headline).lineLimit(1)
            Text(verbatim: subtitle(members))
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { opened = collection.id }
        .dropDestination(for: String.self) { items, _ in
            let ids = items.flatMap { $0.split(separator: "\n") }.compactMap { UUID(uuidString: String($0)) }
            guard !ids.isEmpty else { return false }
            context.actions.addToCollection(collection.id, ids: ids)
            return true
        }
    }

    private func subtitle(_ members: [LibraryRow]) -> String {
        let files = members.count == 1 ? String(localized: "1 file") : String(localized: "\(members.count) files")
        guard let latest = members.map(\.createdAt).max() else { return files }
        return "\(files) \u{00B7} \(LibraryDates.dayTitle(Calendar.current.startOfDay(for: latest)))"
    }

    @ViewBuilder
    private func cover(_ record: UploadRecord?) -> some View {
        if let record {
            Color.clear.overlay { LibraryFillThumbnail(record: record) }.clipped()
        } else {
            Color.secondary.opacity(0.1)
        }
    }
}

// MARK: - Overview

struct LibraryOverviewLayout: View {
    let context: LibraryAltContext
    let showBrokenLinks: () -> Void
    let showRequests: () -> Void
    @Environment(AppState.self) private var appState
    @State private var worked = LibraryMemo<Week, Figures>()

    private struct Week: Equatable {
        let list: Int
        let start: Date
    }

    private struct Figures {
        let thisWeek: [LibraryRow]
        let lastWeek: Int
        /// Per destination, the largest first.
        let storage: [(name: String, bytes: Int)]
    }

    private func figures(weekStart: Date) -> Figures {
        worked.value(for: Week(list: context.list.version, start: weekStart)) {
            let lastWeekStart = Calendar.current.date(byAdding: .weekOfYear, value: -1, to: weekStart) ?? weekStart
            return Figures(
                thisWeek: context.rows.filter { $0.createdAt >= weekStart },
                lastWeek: context.rows.count { $0.createdAt >= lastWeekStart && $0.createdAt < weekStart },
                storage: Dictionary(grouping: context.rows, by: \.destinationID).values
                    .map { rows in (name: rows.first?.destinationName ?? "", bytes: rows.reduce(0) { $0 + $1.byteSize }) }
                    .sorted { $0.bytes > $1.bytes }
            )
        }
    }

    var body: some View {
        let figures = figures(weekStart: Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now)
        let brokenIDs = appState.linkHealth.brokenIDs
        let broken = brokenIDs.isEmpty ? 0 : context.rows.count { brokenIDs.contains($0.id) }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 16) {
                    stat("Uploads this week", "\(figures.thisWeek.count)", change(figures.thisWeek.count - figures.lastWeek))
                    stat("Data uploaded", LibraryBytes.string(figures.thisWeek.reduce(0) { $0 + $1.byteSize }), mostly(figures.thisWeek))
                    stat("Broken links", "\(broken)", String(localized: "Checked once a day on this Mac"))
                }
                HStack(alignment: .top, spacing: 16) {
                    card("Recent") {
                        HStack(spacing: 10) {
                            ForEach(context.rows.prefix(6)) { row in
                                LibraryFillThumbnail(record: row.record, side: 72)
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .help(row.filename)
                                    .onTapGesture { context.zoom(row.record) }
                                    .contextMenu { context.menu(row.record) }
                            }
                            if context.rows.isEmpty {
                                Text("No uploads yet").foregroundStyle(.secondary)
                            }
                        }
                    }
                    attention(broken)
                }
                .fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 16) {
                    storage(figures.storage)
                    requests
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
    }

    private func change(_ delta: Int) -> String {
        if delta > 0 { return String(localized: "\u{2191} \(delta) from last week") }
        if delta < 0 { return String(localized: "\u{2193} \(-delta) from last week") }
        return String(localized: "Same as last week")
    }

    private func mostly(_ rows: [LibraryRow]) -> String {
        let sizes = Dictionary(grouping: rows, by: { LibraryViewKind.of($0) }).mapValues { $0.reduce(0) { $0 + $1.byteSize } }
        guard let top = sizes.max(by: { $0.value < $1.value })?.key else { return String(localized: "Nothing yet this week") }
        switch top {
        case .image: return String(localized: "Mostly images")
        case .video: return String(localized: "Mostly video")
        case .document: return String(localized: "Mostly documents")
        case .archive: return String(localized: "Mostly archives")
        case .other: return String(localized: "Mostly other files")
        }
    }

    private func stat(_ title: LocalizedStringKey, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text(verbatim: value).font(.system(size: 28, weight: .bold))
            Text(verbatim: note).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func card<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func attention(_ broken: Int) -> some View {
        let failed = appState.uploadManager.failedJobs
        return card("Needs attention") {
            if failed.isEmpty && broken == 0 {
                Label("All good", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            ForEach(failed.prefix(4)) { job in
                HStack(spacing: 10) {
                    KindTile(filename: job.displayName).frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(job.displayName).lineLimit(1).truncationMode(.middle)
                        Text("Failed \u{00B7} \(job.failureMessage ?? "")").font(.caption).foregroundStyle(.red).lineLimit(1)
                    }
                    Spacer()
                    Button("Retry", systemImage: "arrow.clockwise") { appState.uploadManager.retry(job) }
                }
            }
            if broken > 0 {
                HStack(spacing: 10) {
                    Image(systemName: "link").frame(width: 34, height: 34).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(broken == 1 ? String(localized: "1 broken link") : String(localized: "\(broken) broken links"))
                        Text("Found by the daily link check").font(.caption).foregroundStyle(AktarColor.warning)
                    }
                    Spacer()
                    Button("Show", action: showBrokenLinks)
                }
            }
        }
    }

    private func storage(_ sums: [(name: String, bytes: Int)]) -> some View {
        let largest = max(1, sums.first?.bytes ?? 1)
        return card("Storage") {
            if sums.isEmpty { Text("No uploads yet").foregroundStyle(.secondary) }
            ForEach(Array(sums.enumerated()), id: \.offset) { _, entry in
                HStack(spacing: 12) {
                    Text(verbatim: entry.name).lineLimit(1).frame(width: 110, alignment: .leading)
                    ProgressView(value: Double(entry.bytes), total: Double(largest)).tint(AktarColor.signal)
                    Text(LibraryBytes.string(entry.bytes)).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                }
            }
            Text("From this Mac\u{2019}s history").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var requests: some View {
        let open = appState.fileRequests.store.requests.filter(\.isOpen)
        return card("Requests") {
            if open.isEmpty { Text("No open requests").foregroundStyle(.secondary) }
            ForEach(open.prefix(5)) { request in
                HStack(spacing: 10) {
                    Image(systemName: "tray.and.arrow.down").foregroundStyle(AktarColor.signal)
                    Text(verbatim: request.title.isEmpty ? String(localized: "Request") : request.title).lineLimit(1)
                    Spacer()
                    Text(request.received == 1 ? String(localized: "1 received") : String(localized: "\(request.received) received"))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: showRequests)
            }
        }
    }
}

// MARK: - Storage map

struct LibraryStorageLayout: View {
    let context: LibraryAltContext
    let browser: (DestinationConfig) -> BucketBrowserModel
    @Environment(AppState.self) private var appState
    @State private var selectedBlock: String?
    @State private var split = LibraryMemo<Int, [Block]>()
    @State private var shownDetails = LibraryMemo<DetailsKey, Details>()

    struct Block: Identifiable {
        let id: String
        let destinationID: UUID
        let destinationName: String
        let kind: LibraryViewKind
        let rows: [LibraryRow]
        let colorIndex: Int
        let bytes: Int
    }

    private struct DetailsKey: Equatable {
        let list: Int
        let block: String
        let minute: Date
        let destinations: [DestinationConfig]
    }

    /// What the panel says about a block.
    private struct Details {
        /// Older than 90 days.
        let old: [LibraryRow]
        let largest: [LibraryRow]
        /// Whether any of `old` can be read back, to move it elsewhere, and
        /// when none can, why.
        let canMove: Bool
        let moveHelp: String
    }

    static let palette: [Color] = [
        Color(red: 0.07, green: 0.36, blue: 1.0), Color(red: 0.55, green: 0.30, blue: 0.78), Color(red: 0.18, green: 0.64, blue: 0.42),
        Color(red: 0.93, green: 0.50, blue: 0.13), Color(red: 0.85, green: 0.25, blue: 0.45), Color(red: 0.10, green: 0.60, blue: 0.68),
        Color(red: 0.72, green: 0.58, blue: 0.10), Color(red: 0.52, green: 0.38, blue: 0.28),
    ]

    /// A destination's color: one each for as many as the legend names, and
    /// gray for the ones it folds into "+N more".
    static func color(_ index: Int) -> Color {
        index < palette.count ? palette[index] : Color(red: 0.45, green: 0.47, blue: 0.52)
    }

    private var blocks: [Block] {
        split.value(for: context.list.version) {
            let order = Dictionary(grouping: context.rows, by: \.destinationID)
                .map { (id: $0.key, rows: $0.value, bytes: $0.value.reduce(0) { $0 + $1.byteSize }) }
                .sorted { $0.bytes > $1.bytes }
            var result: [Block] = []
            for (index, destination) in order.enumerated() {
                for (kind, rows) in Dictionary(grouping: destination.rows, by: { LibraryViewKind.of($0) }) {
                    result.append(Block(
                        id: "\(destination.id.uuidString)-\(kind.rawValue)", destinationID: destination.id,
                        destinationName: rows.first?.destinationName ?? "", kind: kind, rows: rows, colorIndex: index,
                        bytes: rows.reduce(0) { $0 + $1.byteSize }
                    ))
                }
            }
            return result.filter { $0.bytes > 0 }.sorted { $0.bytes > $1.bytes }
        }
    }

    private func details(of block: Block) -> Details {
        let destinations = appState.destinationStore.destinations
        let minute = LibraryDates.thisMinute
        return shownDetails.value(for: DetailsKey(list: context.list.version, block: block.id, minute: minute, destinations: destinations)) {
            let cutoff = minute.addingTimeInterval(-90 * 86_400)
            let old = block.rows.filter { $0.createdAt < cutoff }
            let manager = appState.uploadManager
            let move = destinations.contains { $0.id != block.destinationID }
                ? BulkEligibility.availability(old.lazy.map { manager.copyItem($0.record) }, for: .copyTo) : (isAvailable: false, mainReason: nil)
            return Details(old: old, largest: Array(block.rows.sorted { $0.byteSize > $1.byteSize }.prefix(6)),
                           canMove: move.isAvailable, moveHelp: move.mainReason?.help ?? "")
        }
    }

    var body: some View {
        let blocks = blocks
        let total = max(1, blocks.reduce(0) { $0 + $1.bytes })
        let selected = blocks.first { $0.id == selectedBlock } ?? blocks.first
        LibrarySidePanel(width: 300, mainMinimum: 420, showsPanel: selected != nil) {
            VStack(alignment: .leading, spacing: 10) {
                if blocks.isEmpty {
                    LibraryAltEmptyView(title: "Nothing stored yet", message: "Upload something and it shows up here by destination and kind.", actionTitle: "Upload Files\u{2026}", action: context.upload)
                } else {
                    GeometryReader { proxy in
                        let rects = Treemap.layout(blocks.map { Double($0.bytes) }, in: CGRect(origin: .zero, size: proxy.size))
                        ZStack(alignment: .topLeading) {
                            ForEach(Array(zip(blocks, rects)), id: \.0.id) { block, rect in
                                tile(block, size: CGSize(width: max(0, rect.width - 4), height: max(0, rect.height - 4)), selected: block.id == selected?.id)
                                    .offset(x: rect.minX + 2, y: rect.minY + 2)
                            }
                        }
                    }
                    legend(blocks, total: total)
                }
            }
            .padding(16)
        } panel: {
            if let selected {
                details(selected, total: total)
            }
        }
    }

    private func color(_ block: Block) -> Color {
        let base = Self.color(block.colorIndex)
        let shade: Double = switch block.kind {
        case .video: 1.0
        case .image: 0.78
        case .archive: 0.9
        case .document: 0.58
        case .other: 0.42
        }
        return base.opacity(shade)
    }

    private func tile(_ block: Block, size: CGSize, selected: Bool) -> some View {
        let label = StorageMapTileLabel.fitting(size)
        let radius: CGFloat = min(10, size.width / 3, size.height / 3)
        return RoundedRectangle(cornerRadius: radius)
            .fill(color(block))
            .overlay(alignment: .bottomLeading) {
                if label != .none {
                    VStack(alignment: .leading, spacing: 1) {
                        // The kind stays whole; a long destination name loses
                        // its middle, and goes when only a few letters of it
                        // would fit.
                        TileTitleLayout {
                            Text(verbatim: block.kind.titleString)
                            Text(verbatim: " \u{00B7} \(block.destinationName)").truncationMode(.middle)
                        }
                        .fontWeight(.semibold)
                        if label == .full {
                            Text(verbatim: "\(LibraryBytes.string(block.bytes)) \u{00B7} \(String(localized: "\(block.rows.count) files"))")
                                .truncationMode(.tail)
                        }
                    }
                    .font(.callout)
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: 2)
                    .padding(10)
                    .frame(maxWidth: size.width, alignment: .leading)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary, lineWidth: selected ? min(3, size.width / 4) : 0))
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture { selectedBlock = block.id }
            .help("\(block.kind.titleString) \u{00B7} \(block.destinationName): \(LibraryBytes.string(block.bytes))")
    }

    /// Destinations named in the legend before the rest fold into "+N more".
    static let legendLimit = 8

    /// The destinations, largest first, wrapping onto more lines as needed
    /// (each name up to 180 points, cut in the middle), then the total on a
    /// line of its own.
    private func legend(_ blocks: [Block], total: Int) -> some View {
        let destinations = Dictionary(blocks.map { ($0.destinationID, ($0.destinationName, $0.colorIndex)) }, uniquingKeysWith: { first, _ in first })
            .values.sorted { $0.1 < $1.1 }
        let shown = destinations.prefix(Self.legendLimit)
        let hidden = destinations.dropFirst(Self.legendLimit)
        return VStack(alignment: .leading, spacing: 6) {
            FlowLayout(spacing: 6) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 3).fill(Self.color(entry.1)).frame(width: 12, height: 12)
                        Text(verbatim: entry.0).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180, alignment: .leading).fixedSize()
                    }
                    .padding(.trailing, 8)
                    .help(entry.0)
                }
                if !hidden.isEmpty {
                    Text("+\(hidden.count) more")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .help(hidden.map(\.0).joined(separator: ", "))
                }
            }
            Text(verbatim: "\(String(localized: "\(LibraryBytes.string(total)) in \(destinations.count) destinations")) \u{00B7} \(String(localized: "sizes from this Mac\u{2019}s history"))")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ block: Block, total: Int) -> some View {
        let shown = details(of: block)
        let old = shown.old
        let destination = appState.destinationStore.destinations.first { $0.id == block.destinationID }
        let canClean = destination.map(BucketCleanupWindowController.isAvailable(for:)) ?? false
        let moveTargets = appState.destinationStore.destinations.filter { $0.id != block.destinationID }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(block.kind.titleString) in \(block.destinationName)")
                        .font(.title3.weight(.semibold))
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(block.destinationName)
                    Text(verbatim: "\(LibraryBytes.string(block.bytes)) \u{00B7} \(String(localized: "\(block.rows.count) files")) \u{00B7} \(String(localized: "\((Double(block.bytes) / Double(total)).formatted(.percent.precision(.fractionLength(0)))) of all storage"))")
                        .foregroundStyle(.secondary)
                }
                if !old.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Free up \(LibraryBytes.string(old.reduce(0) { $0 + $1.byteSize }))").font(.headline)
                        Text(old.count == 1 ? String(localized: "1 file is older than 90 days. Clean Up shows what\u{2019}s in the bucket and lets you pick.") : String(localized: "\(old.count) files are older than 90 days. Clean Up shows what\u{2019}s in the bucket and lets you pick."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let destination, canClean {
                            Button("Clean Up\u{2026}", systemImage: "paintbrush") {
                                BucketCleanupWindowController.shared.show(
                                    browser: browser(destination), appState: appState, kind: block.kind, olderThanDays: 90,
                                    openedFrom: String(localized: "Opened from Storage map")
                                )
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        if !moveTargets.isEmpty {
                            moveButton(shown, targets: moveTargets)
                            Text("Moving them to another destination frees this space; their links change.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: AktarRadius.card))
                    .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.08)))
                } else if let destination, canClean {
                    Button("Clean Up\u{2026}", systemImage: "paintbrush") {
                        BucketCleanupWindowController.shared.show(browser: browser(destination), appState: appState)
                    }
                }
                Text("Largest files").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Divider()
                ForEach(shown.largest) { row in
                    HStack(spacing: 10) {
                        LibraryFillThumbnail(record: row.record, side: 32)
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text(row.filename).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(LibraryBytes.string(row.byteSize)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { context.zoom(row.record) }
                    .contextMenu { context.menu(row.record) }
                }
            }
            .padding(18)
        }
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.4))
    }

    /// Move to: one button with a single other destination, a menu with
    /// several. Off, with the reason, when none of the old files can be
    /// read back.
    @ViewBuilder
    private func moveButton(_ shown: Details, targets: [DestinationConfig]) -> some View {
        if targets.count == 1, let target = targets.first {
            Button("Move to \(target.name)", systemImage: "arrow.up.forward.square") { move(shown.old, to: target) }
                .disabled(!shown.canMove)
                .help(shown.moveHelp)
        } else {
            Menu {
                ForEach(targets) { target in
                    Button(target.name) { move(shown.old, to: target) }
                }
            } label: {
                Label("Move To", systemImage: "arrow.up.forward.square")
            }
            .fixedSize()
            .disabled(!shown.canMove)
            .help(shown.moveHelp)
        }
    }

    private func move(_ rows: [LibraryRow], to target: DestinationConfig) {
        let split = appState.uploadManager.split(rows.map(\.record), for: .copyTo)
        context.actions.copy(split.eligible.map(\.id), to: target, moving: true)
    }
}

/// A tile's title: the first view (the kind) whole, the second (the
/// destination) in the width left, or left out when that's under
/// `minimumSecond` points.
struct TileTitleLayout: Layout {
    var minimumSecond: CGFloat = 60

    private func widths(_ width: CGFloat?, _ subviews: Subviews) -> (first: CGFloat, second: CGFloat) {
        let first = subviews[0].sizeThatFits(.unspecified).width
        guard subviews.count > 1 else { return (first, 0) }
        let ideal = subviews[1].sizeThatFits(.unspecified).width
        let room = (width ?? .infinity) - first
        guard room >= min(minimumSecond, ideal) else { return (min(first, width ?? first), 0) }
        return (first, min(ideal, room))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let (first, second) = widths(proposal.width, subviews)
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: first + second, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let (first, second) = widths(bounds.width, subviews)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: first, height: bounds.height))
        if subviews.count > 1 {
            // Left out: placed with no width, so nothing of it shows.
            subviews[1].place(at: CGPoint(x: bounds.minX + first, y: bounds.minY), proposal: ProposedViewSize(width: second, height: second > 0 ? bounds.height : 0))
        }
    }
}

/// Squarified treemap: rows of rectangles kept close to square.
enum Treemap {
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return values.map { _ in .zero } }
        let scale = Double(rect.width * rect.height) / total
        var areas = values.map { $0 * scale }
        var result: [CGRect] = []
        var remaining = rect
        while !areas.isEmpty {
            let side = Double(min(remaining.width, remaining.height))
            var row: [Double] = []
            var best = Double.infinity
            while let next = areas.first {
                let candidate = row + [next]
                let ratio = worst(candidate, side: side)
                if row.isEmpty || ratio <= best {
                    row = candidate
                    best = ratio
                    areas.removeFirst()
                } else {
                    break
                }
            }
            let rowArea = row.reduce(0, +)
            if remaining.width >= remaining.height {
                let width = CGFloat(rowArea / Double(remaining.height))
                var y = remaining.minY
                for area in row {
                    let height = CGFloat(area) / width
                    result.append(CGRect(x: remaining.minX, y: y, width: width, height: height))
                    y += height
                }
                remaining = CGRect(x: remaining.minX + width, y: remaining.minY, width: remaining.width - width, height: remaining.height)
            } else {
                let height = CGFloat(rowArea / Double(remaining.width))
                var x = remaining.minX
                for area in row {
                    let width = CGFloat(area) / height
                    result.append(CGRect(x: x, y: remaining.minY, width: width, height: height))
                    x += width
                }
                remaining = CGRect(x: remaining.minX, y: remaining.minY + height, width: remaining.width, height: remaining.height - height)
            }
        }
        return result
    }

    private static func worst(_ row: [Double], side: Double) -> Double {
        let sum = row.reduce(0, +)
        guard let largest = row.max(), let smallest = row.min(), sum > 0, side > 0 else { return .infinity }
        let squared = side * side
        return max(squared * largest / (sum * sum), (sum * sum) / (squared * smallest))
    }
}
