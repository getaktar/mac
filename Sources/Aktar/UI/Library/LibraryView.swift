import SwiftUI
import AppKit
import ImageIO
import PDFKit
import SwiftData
import UniformTypeIdentifiers

/// What the Library window's source list is showing: Aktar's own upload
/// history, or a live view of one destination's bucket.
private enum LibrarySource: Hashable {
    case history
    /// File requests made on this Mac.
    case requests
    /// Deleted files kept in the buckets (docs/trash.md).
    case trash
    case bucket(UUID)
    /// The Library's own lists (docs/library.md): History filtered to
    /// starred uploads, a collection or a tag; galleries; statistics.
    case starred
    /// Links that stopped working (docs/checks-and-extras.md, part 2).
    case brokenLinks
    case collection(UUID)
    case tag(UUID)
    case galleries
    case statistics

    /// The History list, filtered or not.
    var showsHistory: Bool {
        switch self {
        case .history, .starred, .brokenLinks, .collection, .tag: true
        default: false
        }
    }
}

/// Keeps one browser per destination alive while the window is open, so
/// switching between buckets returns to the folder you were in. A plain
/// class rather than state, since it's filled lazily while rendering.
@MainActor
private final class BucketBrowserCache {
    private var models: [UUID: BucketBrowserModel] = [:]

    func model(for destination: DestinationConfig, store: DestinationStore) -> BucketBrowserModel {
        // Which destination is the default doesn't affect the browser, so
        // changing it keeps you in the folder you were in.
        if let model = models[destination.id] {
            var current = model.destination
            current.isDefault = destination.isDefault
            if current == destination { return model }
        }
        let model = BucketBrowserModel(destination: destination) { [weak store] in
            ThumbnailKeys.bucketPrefixes(for: destination, among: store?.destinations ?? [])
        }
        models[destination.id] = model
        return model
    }
}

struct LibraryView: View {
    @Environment(AppState.self) private var appState
    /// Not the ones in the trash (docs/trash.md).
    @Query(filter: #Predicate<UploadRecord> { $0.trashedAt == nil }, sort: \UploadRecord.createdAt, order: .reverse) private var records: [UploadRecord]
    @State private var searchText = ""
    @State private var selectedIDs: Set<UUID> = []
    @State private var destinationFilter: UUID?
    /// History sync: only records whose destination is on this Mac.
    @State private var onlyHere = false
    @State private var sourceFilter: SourceFilter?
    @State private var recordsPendingDeletion: [UploadRecord] = []
    @State private var deletionInFlight: Set<UUID> = []
    @State private var deletionErrors: [UUID: String] = [:]
    @State private var zoomedRecord: UploadRecord?
    @State private var isDropTargeted = false
    @State private var source: LibrarySource? = .history
    @State private var browserCache = BucketBrowserCache()
    @State private var selectedRequestID: String?
    @State private var trashModel = TrashModel()
    @FocusState private var isSearchFocused: Bool
    @State private var actions = LibraryActions()
    @State private var searchCache = SearchCache()
    @State private var tagsExpanded = true
    @State private var showsSearchHelp = false
    /// Rename, merge and delete of a tag or collection.
    @State private var renaming: (kind: LibraryGroupKind, id: UUID, name: String)?
    @State private var pendingMerge: (kind: LibraryGroupKind, from: UUID, into: UUID)?
    @State private var pendingGroupDeletion: (kind: LibraryGroupKind, id: UUID)?
    @State private var isCreatingCollection = false
    @State private var groupError: String?
    /// This window's layout; a new window starts with the default.
    @SceneStorage("libraryLayout") private var sceneLayout: String?
    @AppStorage(LibraryLayout.defaultKey) private var defaultLayout = LibraryLayout.standard.rawValue
    @State private var alternateColumns: NavigationSplitViewVisibility = .all
    @State private var columnsModel = LibraryColumnsModel()
    /// Below `narrowWidth` the toolbar's View button drops its title (the
    /// toolbar's other buttons are icons already; Upload, the main action,
    /// keeps its place and macOS moves what doesn't fit into ››).
    @State private var isNarrow = false
    private nonisolated static let narrowWidth: CGFloat = 1040

    var body: some View {
        Group {
            if source == .statistics {
                statisticsSplit
            } else if showsStandardLayout && source != .brokenLinks {
                standardSplit
            } else {
                alternateSplit
            }
        }
        .frame(minWidth: 860, minHeight: 500)
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.narrowWidth } action: { isNarrow = $0 }
        .background(hiddenShortcuts)
        .libraryActions(actions)
        .onAppear { actions.appState = appState }
        .sheet(isPresented: $isCreatingCollection) {
            NameSheet(title: "New Collection", prompt: "Collection name", confirm: "Create") { name in
                actions.createCollection(named: name, adding: [])
            }
        }
        .sheet(item: Binding(get: { renaming.map { RenameBox(kind: $0.kind, id: $0.id, name: $0.name) } }, set: { if $0 == nil { renaming = nil } })) { box in
            NameSheet(title: box.kind == .tag ? "Rename Tag" : "Rename Collection", prompt: "Name", confirm: "Rename", initial: box.name) { name in
                rename(box.kind, id: box.id, to: name)
            }
        }
        .alert(mergeTitle, isPresented: Binding(get: { pendingMerge != nil }, set: { if !$0 { pendingMerge = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Merge") {
                if let merge = pendingMerge { appState.repository.library.merge(merge.kind, from: merge.from, into: merge.into) }
            }
        }
        .alert(groupDeletionTitle, isPresented: Binding(get: { pendingGroupDeletion != nil }, set: { if !$0 { pendingGroupDeletion = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button(pendingGroupDeletion?.kind == .tag ? LocalizedStringKey("Delete Tag") : LocalizedStringKey("Delete Collection"), role: .destructive) {
                if let deletion = pendingGroupDeletion {
                    appState.repository.library.delete(deletion.kind, id: deletion.id)
                    if source == .tag(deletion.id) || source == .collection(deletion.id) { source = .history }
                }
            }
        } message: {
            Text(groupDeletionMessage)
        }
        .alert("Couldn\u{2019}t do that", isPresented: Binding(get: { groupError != nil }, set: { if !$0 { groupError = nil } })) {
            Button("OK") {}
        } message: {
            Text(groupError ?? "")
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)
        .overlay {
            if isDropTargeted {
                dropOverlay.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isDropTargeted)
        .sheet(item: $zoomedRecord) { record in
            ZoomedPreviewView(record: record) { zoomedRecord = nil }
        }
        .alert(
            deleteAlertTitle,
            isPresented: Binding(
                get: { !recordsPendingDeletion.isEmpty },
                set: { if !$0 { recordsPendingDeletion = [] } }
            )
        ) {
            Button("Cancel", role: .cancel) { recordsPendingDeletion = [] }
            Button(
                recordsPendingDeletion.count > 1 ? LocalizedStringKey("Delete Remote Files") : LocalizedStringKey("Delete Remote File"),
                role: .destructive
            ) {
                let targets = recordsPendingDeletion
                recordsPendingDeletion = []
                let copies = MirrorCopiesPrompt.ask(for: targets)
                guard copies != .cancel else { return }
                Task { await deleteRemote(targets, deleteCopies: copies == .deleteCopies) }
            }
        } message: {
            Text(deleteAlertMessage)
        }
    }

    private var standardSplit: some View {
        NavigationSplitView {
            sourceList
                .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
        } content: {
            Group {
                if let browser = currentBrowser {
                    BucketListView(model: browser, actions: actions)
                } else if source == .requests {
                    RequestsListView(selection: $selectedRequestID)
                } else if source == .trash {
                    TrashListView(model: trashModel)
                } else if source == .galleries {
                    GalleriesView { ids in selectUploads(ids) }
                } else {
                    sidebar
                }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
        } detail: {
            if let browser = currentBrowser {
                BucketDetailView(model: browser)
            } else if source == .galleries {
                Text("Right-click a gallery for its link and more.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if source == .trash {
                TrashDetailView(model: trashModel)
            } else if source == .requests {
                if let selectedRequestID {
                    RequestDetailView(requestID: selectedRequestID)
                } else {
                    NoSelectionView()
                }
            } else {
                detail
            }
        }
    }

    /// Statistics fills the whole window next to the sidebar; a middle
    /// column would only squeeze its cards.
    private var statisticsSplit: some View {
        NavigationSplitView {
            sourceList
                .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
        } detail: {
            StatisticsView { id in selectUploads([id]) }
        }
    }

    // MARK: - Other layouts

    private var layout: LibraryLayout {
        LibraryLayout(rawValue: sceneLayout ?? defaultLayout) ?? .standard
    }

    private var layoutBinding: Binding<LibraryLayout> {
        Binding(get: { layout }, set: { sceneLayout = $0.rawValue })
    }

    /// History-shaped layouts give way to the standard one for the
    /// Library's other pages (a bucket, Requests, Trash, Galleries,
    /// Statistics), which have screens of their own.
    private var showsStandardLayout: Bool {
        layout == .standard || (layout.followsSource && source?.showsHistory != true)
    }

    private var alternateSplit: some View {
        NavigationSplitView(columnVisibility: $alternateColumns) {
            sourceList
                .navigationSplitViewColumnWidth(min: 170, ideal: 200, max: 260)
        } detail: {
            alternateContent
                .navigationTitle(alternateTitle)
                .navigationSubtitle(alternateSubtitle)
                .searchable(text: $searchText, placement: .toolbar, prompt: "Search uploads")
                .toolbar {
                    ToolbarItem {
                        LibraryLayoutMenu(layout: layoutBinding, compact: isNarrow)
                    }
                    ToolbarItem {
                        Button("Upload", systemImage: "plus") { chooseAndUpload() }
                    }
                }
        }
        .onAppear { alternateColumns = layout.hidesSidebar && source != .brokenLinks ? .detailOnly : .all }
        .onChange(of: layout) { _, new in
            alternateColumns = new.hidesSidebar && source != .brokenLinks ? .detailOnly : .all
        }
    }

    private var alternateContext: LibraryAltContext {
        LibraryAltContext(
            records: layout.followsSource ? filteredRecords : searchedRecords,
            selection: $selectedIDs,
            actions: actions,
            deleting: deletionInFlight,
            copy: { record in
                // A used-up own link isn't copied (docs/aktar-edge.md, E2).
                guard !EdgeOwnLimitState.shared.isUsedUp(record) else { return NSSound.beep() }
                ClipboardService.copy(appState.uploadManager.copyText(for: record))
            },
            trash: { list in actions.deleteRemote(list.map(\.id)) },
            zoom: { record in zoomedRecord = record },
            upload: { chooseAndUpload() },
            menu: { record in AnyView(contextMenuContent(for: record)) }
        )
    }

    /// All uploads matching the search, whatever the sidebar shows.
    private var searchedRecords: [UploadRecord] {
        let query = parsedQuery
        guard !query.isEmpty else { return records }
        let snapshot = appState.repository.library.snapshot
        let text = textMatches
        return records.filter { LibrarySearch.matches(LibrarySearchItem(record: $0, snapshot: snapshot), query: query, text: text) }
    }

    private var alternateInspector: AnyView {
        AnyView(detail)
    }

    @ViewBuilder
    private var alternateContent: some View {
        let context = alternateContext
        if source == .brokenLinks {
            BrokenLinksPage(records: records, zoom: { zoomedRecord = $0 }, menu: { AnyView(contextMenuContent(for: $0)) })
        } else if layout.followsSource, records.isEmpty, activeJobs.isEmpty {
            LibraryAltEmptyView(title: "No uploads yet", message: "Drop files on this window, or upload them from the menu bar.", actionTitle: "Upload Files\u{2026}") { chooseAndUpload() }
        } else if layout.followsSource, context.records.isEmpty {
            LibraryAltEmptyView(title: "Nothing to show", message: searchText.isEmpty ? LocalizedStringKey(emptyFilterText) : "No uploads match the search.", actionTitle: searchText.isEmpty ? nil : "Clear Search") { searchText = "" }
        } else {
            switch layout {
            case .standard, .grid:
                LibraryGridLayout(context: context, inspector: alternateInspector)
            case .table:
                LibraryTableLayout(context: context)
            case .wall:
                LibraryWallLayout(context: context)
            case .timeline:
                LibraryTimelineLayout(context: context)
            case .calendar:
                LibraryCalendarLayout(context: context)
            case .board:
                LibraryBoardLayout(context: context)
            case .viewer:
                LibraryViewerLayout(context: context, inspector: alternateInspector)
            case .columns:
                LibraryColumnsLayout(context: context, model: columnsModel) { destination in
                    browserCache.model(for: destination, store: appState.destinationStore)
                }
            case .collections:
                LibraryCollectionsLayout(context: context, inspector: alternateInspector) { isCreatingCollection = true }
            case .overview:
                LibraryOverviewLayout(context: context, showBrokenLinks: {
                    source = .brokenLinks
                    sceneLayout = LibraryLayout.standard.rawValue
                }, showRequests: {
                    source = .requests
                })
            case .storage:
                LibraryStorageLayout(context: context) { destination in
                    browserCache.model(for: destination, store: appState.destinationStore)
                }
            case .photos:
                LibraryPhotosLayout(context: context)
            }
        }
    }

    private var alternateTitle: String {
        if source == .brokenLinks { return String(localized: "Broken Links") }
        switch layout {
        case .board: return String(localized: "Destinations")
        case .columns: return String(localized: "Buckets")
        case .collections: return String(localized: "Collections")
        case .overview: return String(localized: "Overview")
        case .storage: return String(localized: "Storage")
        default: break
        }
        let snapshot = appState.repository.library.snapshot
        switch source {
        case .starred: return String(localized: "Starred")
        case .brokenLinks: return String(localized: "Broken Links")
        case .tag(let id): return snapshot.tag(id)?.name ?? String(localized: "History")
        case .collection(let id): return snapshot.collection(id)?.name ?? String(localized: "History")
        default: return String(localized: "History")
        }
    }

    private var alternateSubtitle: String {
        if source == .brokenLinks { return BrokenLinksPage.subtitle(count: brokenCount, lastRun: appState.linkHealth.lastRun) }
        switch layout {
        case .board: return String(localized: "Uploads in each destination")
        case .columns: return String(localized: "Browse what\u{2019}s actually in storage")
        case .collections:
            let count = appState.repository.library.snapshot.collections.count
            return String(localized: "\(count) collections \u{00B7} drag uploads onto a card")
        case .overview: return Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide))
        case .storage: return String(localized: "Where the space goes")
        default:
            let count = filteredRecords.count
            return count == 1 ? String(localized: "1 upload") : String(localized: "\(count) uploads")
        }
    }

    // MARK: - Source list

    /// Broken links still in the list.
    private var brokenCount: Int {
        let broken = appState.linkHealth.brokenIDs
        return records.filter { broken.contains($0.id) }.count
    }

    private var sourceList: some View {
        let library = appState.repository.library
        let snapshot = library.snapshot
        let visible = visibleIDs
        return List(selection: $source) {
            Section("Library") {
                Label("History", systemImage: "clock")
                    .tag(LibrarySource.history)
                Label("Starred", systemImage: "star")
                    .badge(records.filter(\.isStarred).count)
                    .tag(LibrarySource.starred)
                Label("Broken Links", systemImage: "link.badge.plus")
                    .badge(brokenCount)
                    .tag(LibrarySource.brokenLinks)
                Label("Requests", systemImage: "tray.and.arrow.down")
                    .tag(LibrarySource.requests)
                if appState.destinationStore.destinations.contains(where: \.usesTrash) {
                    Label("Trash", systemImage: "trash")
                        .tag(LibrarySource.trash)
                }
                if !library.galleries().isEmpty {
                    Label("Galleries", systemImage: "square.grid.2x2")
                        .tag(LibrarySource.galleries)
                }
                Label("Statistics", systemImage: "chart.bar")
                    .tag(LibrarySource.statistics)
            }
            Section {
                ForEach(snapshot.collections, id: \.id) { collection in
                    Label {
                        Text(verbatim: collection.name)
                    } icon: {
                        Image(systemName: "rectangle.stack")
                    }
                    .badge(snapshot.count(.collection, groupID: collection.id, visible: visible))
                    .tag(LibrarySource.collection(collection.id))
                    .dropDestination(for: String.self) { items, _ in
                        let ids = items.flatMap { $0.split(separator: "\n") }.compactMap { UUID(uuidString: String($0)) }
                        guard !ids.isEmpty else { return false }
                        actions.addToCollection(collection.id, ids: ids)
                        return true
                    }
                    .contextMenu {
                        Button("Rename\u{2026}") { renaming = (.collection, collection.id, collection.name) }
                        Button("Share as Gallery\u{2026}") {
                            let ids = snapshot.memberships(.collection, groupID: collection.id).filter(visible.contains)
                            source = .collection(collection.id)
                            selectedIDs = Set(ids)
                            actions.requestGallery(ids)
                        }
                        Divider()
                        Button("Delete Collection\u{2026}", role: .destructive) { pendingGroupDeletion = (.collection, collection.id) }
                    }
                }
            } header: {
                HStack {
                    Text("Collections")
                    Spacer()
                    Button {
                        isCreatingCollection = true
                    } label: { Image(systemName: "plus") }
                    .buttonStyle(.plain)
                    .help("New Collection")
                }
            }
            if !snapshot.tags.isEmpty {
                Section("Tags", isExpanded: $tagsExpanded) {
                    ForEach(snapshot.tags, id: \.id) { tag in
                        Label {
                            Text(verbatim: tag.name)
                        } icon: {
                            Image(systemName: "tag").foregroundStyle(TagColorSwatch.color(tag.color))
                        }
                        .badge(snapshot.count(.tag, groupID: tag.id, visible: visible))
                        .tag(LibrarySource.tag(tag.id))
                        .contextMenu {
                            Button("Rename\u{2026}") { renaming = (.tag, tag.id, tag.name) }
                            Menu("Color") {
                                Button("None") { library.setColor(nil, for: tag) }
                                ForEach(LibraryTagColor.allCases) { color in
                                    Button(color.label) { library.setColor(color, for: tag) }
                                }
                            }
                            Divider()
                            Button("Delete Tag\u{2026}", role: .destructive) { pendingGroupDeletion = (.tag, tag.id) }
                        }
                    }
                }
            }
            // A custom uploader has nothing to browse.
            if appState.destinationStore.destinations.contains(where: \.capabilities.list) {
                Section("Buckets") {
                    ForEach(appState.destinationStore.destinations.filter(\.capabilities.list)) { destination in
                        Label {
                            Text(verbatim: destination.name)
                        } icon: {
                            Image(systemName: destination.preset.symbolName)
                        }
                        .help(destination.storageLocation)
                        .tag(LibrarySource.bucket(destination.id))
                    }
                }
            }
        }
        .onChange(of: appState.destinationStore.destinations) { _, destinations in
            if case .bucket(let id) = source, !destinations.contains(where: { $0.id == id }) {
                source = .history
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryNavigator.notification)) { notification in
            // Show in Aktar from Finder (docs/checks-and-extras.md, part 5).
            guard let id = notification.object as? UUID else { return }
            source = .history
            selectedIDs = [id]
        }
        .onChange(of: source) { _, new in
            // Another filter: the selection starts over.
            if new?.showsHistory == true { selectedIDs = selectedIDs.filter { id in filteredRecords.contains { $0.id == id } } }
        }
    }

    /// Uploads that count: not trashed (the query), not deleted.
    private var visibleIDs: Set<UUID> {
        Set(records.lazy.filter { $0.remoteDeletedAt == nil }.map(\.id))
    }

    private struct RenameBox: Identifiable {
        let kind: LibraryGroupKind
        let id: UUID
        let name: String
    }

    private func rename(_ kind: LibraryGroupKind, id: UUID, to name: String) {
        do {
            switch try appState.repository.library.rename(kind, id: id, to: name) {
            case .renamed: break
            case .needsMerge(let target): pendingMerge = (kind, id, target)
            }
        } catch {
            groupError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func groupName(_ kind: LibraryGroupKind, _ id: UUID) -> String {
        let snapshot = appState.repository.library.snapshot
        return kind == .tag ? snapshot.tag(id)?.name ?? "" : snapshot.collection(id)?.name ?? ""
    }

    private var mergeTitle: String {
        guard let merge = pendingMerge else { return "" }
        return String(localized: "Merge \u{201C}\(groupName(merge.kind, merge.from))\u{201D} into \u{201C}\(groupName(merge.kind, merge.into))\u{201D}?")
    }

    private var groupDeletionTitle: String {
        guard let deletion = pendingGroupDeletion else { return "" }
        let name = groupName(deletion.kind, deletion.id)
        return deletion.kind == .tag
            ? String(localized: "Delete the tag \u{201C}\(name)\u{201D}?")
            : String(localized: "Delete the collection \u{201C}\(name)\u{201D}?")
    }

    private var groupDeletionMessage: String {
        guard let deletion = pendingGroupDeletion else { return "" }
        let count = appState.repository.library.snapshot.count(deletion.kind, groupID: deletion.id, visible: visibleIDs)
        return deletion.kind == .tag
            ? String(localized: "It\u{2019}s removed from \(count) uploads. The uploads themselves stay.")
            : String(localized: "The \(count) uploads in it stay in your history and storage.")
    }

    /// History with `ids` selected (Select Uploads, Largest Stored Files).
    private func selectUploads(_ ids: [UUID]) {
        source = .history
        searchText = ""
        destinationFilter = nil
        sourceFilter = nil
        selectedIDs = Set(ids.filter { id in records.contains { $0.id == id } })
    }

    private var currentBrowser: BucketBrowserModel? {
        guard case .bucket(let id) = source,
              let destination = appState.destinationStore.destinations.first(where: { $0.id == id }) else { return nil }
        return browserCache.model(for: destination, store: appState.destinationStore)
    }

    // MARK: - History

    @ViewBuilder
    private var sidebar: some View {
        Group {
            if records.isEmpty && activeJobs.isEmpty && source == .history {
                EmptyLibraryView { chooseAndUpload() }
            } else {
                sidebarList
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem {
                LibraryLayoutMenu(layout: layoutBinding, compact: isNarrow)
            }
            ToolbarItem {
                Button("Upload", systemImage: "plus") { chooseAndUpload() }
            }
            ToolbarItem {
                SyncStatusButton()
            }
        }
    }

    @ViewBuilder
    private var sidebarList: some View {
        let list = listBody
            .searchable(text: $searchText, placement: .sidebar, prompt: "Search uploads")
            .searchSuggestions { searchSuggestions }
            .onAppear { selectFirstIfNeeded() }
            .onChange(of: records.map(\.id)) { selectFirstIfNeeded() }

        if #available(macOS 15, *) {
            list.searchFocused($isSearchFocused)
        } else {
            list
        }
    }

    private var listBody: some View {
        List(selection: $selectedIDs) {
            ForEach(activeJobs) { job in
                ActiveUploadRow(job: job)
                    .selectionDisabled()
            }
            if let chip = filterChip {
                chip.selectionDisabled()
            }
            filterRow
                .selectionDisabled()
            if filteredRecords.isEmpty {
                if let unknown = unknownTag {
                    Text("No tag named \u{201C}\(unknown)\u{201D}.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .selectionDisabled()
                } else if !searchText.isEmpty {
                    NoSearchResultsRow { searchText = "" }
                        .selectionDisabled()
                } else {
                    Text(emptyFilterText)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                        .selectionDisabled()
                }
            } else {
                ForEach(groupedSections) { section in
                    if section.title.isEmpty {
                        ForEach(section.records) { record in row(for: record) }
                    } else {
                        Section(section.title) {
                            ForEach(section.records) { record in row(for: record) }
                        }
                    }
                }
            }
        }
        // macOS List sometimes keeps a newly inserted row (like the first
        // upload of the day, which also adds the "Today" section) at the
        // default single-line height, clipping the thumbnail and subtitle.
        // Rows here are all 48pt, so make that the floor.
        .environment(\.defaultMinListRowHeight, 48)
        // S stars the selection while the list has focus (not while
        // typing in a field).
        .onKeyPress(characters: CharacterSet(charactersIn: "sS")) { press in
            guard press.modifiers.isEmpty || press.modifiers == .shift, !isSearchFocused, !selectedIDs.isEmpty else { return .ignored }
            actions.toggleStar(ids: Array(selectedIDs))
            return .handled
        }
    }

    private func row(for record: UploadRecord) -> some View {
        let snapshot = appState.repository.library.snapshot
        return LibraryRowView(
            record: record,
            isDeleting: deletionInFlight.contains(record.id),
            subtitle: rowSubtitle(record),
            tags: snapshot.tags(of: record.id),
            snippet: textSnippet(for: record),
            notHere: isNotHere(record),
            linkHealth: appState.linkHealth.entry(for: record.id)
        )
        .contextMenu { contextMenuContent(for: record) }
        // Drag to a collection in the sidebar: the selection when the row
        // is part of it.
        .draggable(dragPayload(for: record))
    }

    private func dragPayload(for record: UploadRecord) -> String {
        guard selectedIDs.contains(record.id), selectedIDs.count > 1 else { return record.id.uuidString }
        return filteredRecords.filter { selectedIDs.contains($0.id) }.map(\.id.uuidString).joined(separator: "\n")
    }

    /// "Tag: Bug Report" above a filtered list, with an x back to History.
    private var filterChip: AnyView? {
        let snapshot = appState.repository.library.snapshot
        let label: String
        switch source {
        case .starred: label = String(localized: "Starred")
        case .brokenLinks: label = String(localized: "Broken Links")
        case .tag(let id): label = String(localized: "Tag: \(snapshot.tag(id)?.name ?? "")")
        case .collection(let id): label = String(localized: "Collection: \(snapshot.collection(id)?.name ?? "")")
        default: return nil
        }
        return AnyView(
            HStack(spacing: 6) {
                Text(verbatim: label).font(.callout)
                Button { source = .history } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Show all uploads")
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            .listRowSeparator(.hidden)
        )
    }

    private var emptyFilterText: String {
        switch source {
        case .starred: String(localized: "Nothing starred yet. Press S to star the selected uploads.")
        case .brokenLinks: String(localized: "No broken links. Aktar checks the links of the last 90 days once a day; Check Links Now checks them right away.")
        case .tag: String(localized: "No uploads with this tag.")
        case .collection: String(localized: "This collection is empty. Drag uploads here, or use Add to Collection.")
        default: String(localized: "No uploads")
        }
    }

    private var filterRow: some View {
        HStack(spacing: 12) {
            Button {
                showsSearchHelp.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Search help")
            .popover(isPresented: $showsSearchHelp) {
                SearchHelpView { term in
                    let trimmed = searchText.trimmingCharacters(in: .whitespaces)
                    searchText = trimmed.isEmpty ? term + " " : trimmed + " " + term + " "
                }
            }
            Spacer()
            if source == .brokenLinks {
                Button(appState.linkHealth.isRunning
                       ? String(localized: "Checking \(appState.linkHealth.progress.done) of \(appState.linkHealth.progress.total)\u{2026}")
                       : String(localized: "Check Links Now")) {
                    Task { await appState.linkHealth.run() }
                }
                .disabled(appState.linkHealth.isRunning)
                .font(.caption)
            }
            if !availableWatchedFolders.isEmpty {
                Menu(sourceFilterLabel) {
                    Button("All Sources") { sourceFilter = nil }
                    Button("Watched Folders") { sourceFilter = .watched }
                    Divider()
                    ForEach(availableWatchedFolders, id: \.id) { folder in
                        Button(folder.name) { sourceFilter = .folder(folder.id) }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(.caption)
                .fixedSize()
            }
            if appState.sync.isEnabled {
                Menu(onlyHere ? String(localized: "Destinations on This Mac") : String(localized: "All Devices")) {
                    Button("All Devices") { onlyHere = false }
                    Button("Destinations on This Mac") { onlyHere = true }
                }
                .menuStyle(.borderlessButton)
                .font(.caption)
                .fixedSize()
            }
            if availableDestinations.count > 1 {
                Menu(destinationFilterLabel) {
                    Button("All Destinations") { destinationFilter = nil }
                    Divider()
                    ForEach(availableDestinations, id: \.id) { destination in
                        Button(destination.name) { destinationFilter = destination.id }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(.caption)
                .fixedSize()
            }
        }
        .listRowSeparator(.hidden)
    }

    /// Uploads from watched folders, all or one.
    private enum SourceFilter: Equatable {
        case watched
        case folder(UUID)
    }

    private var sourceFilterLabel: String {
        switch sourceFilter {
        case nil:
            return String(localized: "Source: All")
        case .watched:
            return String(localized: "Source: Watched Folders")
        case .folder(let id):
            let name = availableWatchedFolders.first { $0.id == id }?.name ?? ""
            return String(localized: "Source: \(name)")
        }
    }

    private var availableWatchedFolders: [(id: UUID, name: String)] {
        var seen = Set<UUID>()
        var result: [(id: UUID, name: String)] = []
        for record in records {
            guard let id = record.watchedFolderID, !seen.contains(id) else { continue }
            seen.insert(id)
            result.append((id, record.watchedFolderName ?? ""))
        }
        return result
    }

    private var destinationFilterLabel: String {
        guard let destinationFilter,
              let match = availableDestinations.first(where: { $0.id == destinationFilter }) else {
            return String(localized: "Destination: All")
        }
        return String(localized: "Destination: \(match.name)")
    }

    @ViewBuilder
    private func contextMenuContent(for record: UploadRecord) -> some View {
        let targets = selectionTargets(for: record)
        if targets.count > 1 {
            Button("Copy \(targets.count) URLs") {
                ClipboardService.copy(targets.map { appState.uploadManager.copyText(for: $0) }.joined(separator: "\n"))
            }
            Button("Copy \(targets.count) as Markdown") {
                ClipboardService.copy(targets.map { markdown(for: $0) }.joined(separator: "\n"))
            }
            let images = targets.filter { $0.mimeType.hasPrefix("image/") && $0.mimeType != "image/svg+xml" && !$0.isEncrypted }
            if (CombineLayout.minImages...CombineLayout.maxImages).contains(images.count) {
                Button("Combine \(images.count) Images\u{2026}") {
                    CombineWindowController.showRecords(images, appState: appState)
                }
            }
            Divider()
            LibraryBulkMenu(actions: actions, ids: targets.map(\.id), collectionFilter: collectionFilter)
        } else {
            if let health = appState.linkHealth.entry(for: record.id), health.isBroken {
                Section(LinkHealth.label(health.state, reason: health.reason)) {
                    if appState.destinationStore.canAddressByKey(record), !isNotHere(record) {
                        Button("Re-upload\u{2026}") { ReplaceFile.replace(record, using: appState.uploadManager) }
                    }
                    RecordTemporaryLinkMenu(record: record, title: "Copy New Link")
                    Button("Remove from History", role: .destructive) {
                        appState.uploadManager.removeFromHistory(record)
                        appState.linkHealth.forget(record.id)
                        selectedIDs.remove(record.id)
                    }
                }
                Divider()
            }
            // Once the details found a limited upload's own link used up,
            // it's offered nowhere (docs/aktar-edge.md, E2).
            if !EdgeOwnLimitState.shared.isUsedUp(record) {
                RecordShortLinkMenuItems(record: record)
                Button("Copy Markdown") { ClipboardService.copy(appState.uploadManager.formattedLink(for: record, mode: .markdown)) }
                Button("Copy HTML") { ClipboardService.copy(appState.uploadManager.formattedLink(for: record, mode: .html)) }
                RecordTemporaryLinkMenu(record: record)
                RecordLimitedLinkMenuItem(record: record)
                Button("Show QR Code") {
                    QRCodeWindowController.shared.show(for: record, uploadManager: appState.uploadManager)
                }
                Divider()
                Button("Open in Browser") {
                    if let url = record.shareURL { NSWorkspace.shared.open(url) }
                }
            }
            Button("Reveal Details") { selectedIDs = [record.id] }
            Divider()
            if isNotHere(record) {
                // Synced from a destination that isn't on this Mac.
                Button("Replace File\u{2026}") {}.disabled(true)
                Text(NotHereNotice.text(record, sync: appState.sync))
            } else {
                if appState.destinationStore.canAddressByKey(record) {
                    Button("Replace File\u{2026}") { ReplaceFile.replace(record, using: appState.uploadManager) }
                    // docs/capture-editor.md: saving replaces the file at its key.
                    if CaptureCenter.shared.canEditAgain(record) {
                        Button("Edit Again\u{2026}") { CaptureCenter.shared.editAgain(record) }
                    }
                    if GIFTasks.canConvert(record) {
                        Button("Convert to GIF") { GIFTasks.shared.convertAndUpload(record, appState: appState) }
                    }
                }
                PageLinkMenuItem(record: record)
                EditGalleryMenuItem(record: record)
                TranscriptMenuItems(record: record)
            }
            Divider()
            Menu("Library") {
                LibraryBulkMenu(actions: actions, ids: [record.id], collectionFilter: collectionFilter)
            }
            Divider()
            if isNotHere(record) {
                Button("Delete Remote File\u{2026}", role: .destructive) {}.disabled(true)
            } else if appState.destinationStore.canDeleteRemotely(record) {
                Button("Delete Remote File\u{2026}", role: .destructive) { recordsPendingDeletion = [record] }
            }
            Button("Remove from History", role: .destructive) {
                appState.uploadManager.removeFromHistory(record)
                selectedIDs.remove(record.id)
            }
        }
    }

    private var collectionFilter: UUID? {
        if case .collection(let id) = source { return id }
        return nil
    }

    /// A right-click on a row that's part of the current multi-selection
    /// acts on the whole selection; a right-click elsewhere acts on just
    /// that row.
    private func selectionTargets(for record: UploadRecord) -> [UploadRecord] {
        guard selectedIDs.contains(record.id), selectedIDs.count > 1 else { return [record] }
        return filteredRecords.filter { selectedIDs.contains($0.id) }
    }

    private func markdown(for record: UploadRecord) -> String {
        appState.uploadManager.formattedLink(for: record, mode: .markdown)
    }

    /// A record that came by history sync from a destination that isn't on
    /// this Mac: shown greyed, its storage actions off.
    private func isNotHere(_ record: UploadRecord) -> Bool {
        _ = appState.sync.directoryRevision
        return appState.sync.isEnabled && !appState.destinationStore.isAvailable(record)
    }


    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        let selectedRecords = records.filter { selectedIDs.contains($0.id) }
        if selectedRecords.count > 1 {
            MultiSelectionDetailView(records: selectedRecords, actions: actions, collectionFilter: collectionFilter) {
                actions.deleteRemote(selectedRecords.map(\.id))
            }
        } else if let record = selectedRecords.first {
            UploadDetailView(
                record: record,
                isDeleting: deletionInFlight.contains(record.id),
                deletionError: deletionErrors[record.id],
                requestZoom: { zoomedRecord = record },
                requestRemoteDeletion: { recordsPendingDeletion = [record] },
                retryDeletion: { Task { await deleteRemote([record]) } },
                removeFromHistory: {
                    appState.uploadManager.removeFromHistory(record)
                    selectedIDs.remove(record.id)
                }
            )
            .id(record.id)
        } else if records.isEmpty {
            EmptyLibraryView { chooseAndUpload() }
        } else {
            NoSelectionView()
        }
    }

    // MARK: - Data

    private struct RecordSection: Identifiable {
        let id: String
        let title: String
        let records: [UploadRecord]
    }

    private var groupedSections: [RecordSection] {
        let source = filteredRecords
        guard source.count > 1 else {
            return source.isEmpty ? [] : [RecordSection(id: "all", title: "", records: source)]
        }

        var order: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [UploadRecord]] = [:]
        let calendar = Calendar.current

        for record in source {
            let key: String
            let title: String
            if calendar.isDateInToday(record.createdAt) {
                key = "today"; title = String(localized: "Today")
            } else if calendar.isDateInYesterday(record.createdAt) {
                key = "yesterday"; title = String(localized: "Yesterday")
            } else {
                let day = calendar.startOfDay(for: record.createdAt)
                key = ISO8601DateFormatter().string(from: day)
                let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: .now)
                title = sameYear
                    ? day.formatted(.dateTime.month(.wide).day())
                    : day.formatted(.dateTime.month(.wide).day().year())
            }
            if buckets[key] == nil {
                buckets[key] = []
                order.append(key)
                titles[key] = title
            }
            buckets[key]?.append(record)
        }

        return order.map { RecordSection(id: $0, title: titles[$0] ?? "", records: buckets[$0] ?? []) }
    }

    private var availableDestinations: [(id: UUID, name: String)] {
        var seen = Set<UUID>()
        var result: [(id: UUID, name: String)] = []
        for record in records where !seen.contains(record.destinationID) {
            seen.insert(record.destinationID)
            result.append((record.destinationID, record.destinationName))
        }
        return result
    }

    private var filteredRecords: [UploadRecord] {
        let snapshot = appState.repository.library.snapshot
        var result = records
        switch source {
        case .starred:
            result = result.filter(\.isStarred)
        case .brokenLinks:
            let broken = appState.linkHealth.brokenIDs
            result = result.filter { broken.contains($0.id) }
        case .tag(let id):
            let members = Set(snapshot.memberships(.tag, groupID: id))
            result = result.filter { members.contains($0.id) }
        case .collection(let id):
            // Newest added first.
            let order = snapshot.memberships(.collection, groupID: id)
            let byID = Dictionary(result.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            result = order.compactMap { byID[$0] }
        default:
            break
        }
        if let destinationFilter {
            result = result.filter { $0.destinationID == destinationFilter }
        }
        if onlyHere, appState.sync.isEnabled {
            result = result.filter { !isNotHere($0) }
        }
        switch sourceFilter {
        case .watched: result = result.filter { $0.watchedFolderID != nil }
        case .folder(let id): result = result.filter { $0.watchedFolderID == id }
        case nil: break
        }
        let query = parsedQuery
        guard !query.isEmpty else { return result }
        let text = textMatches
        return result.filter { LibrarySearch.matches(LibrarySearchItem(record: $0, snapshot: snapshot), query: query, text: text) }
    }

    private var parsedQuery: LibraryQuery { searchCache.query(searchText) }

    /// Asked once per search text and index revision, not per row.
    private var textMatches: LibraryTextMatches {
        searchCache.matches(searchText, revision: appState.textIndex.revision) { appState.textIndex.matches(for: $0) }
    }

    private var unknownTag: String? {
        let known = Set(appState.repository.library.snapshot.tags.map(\.foldedName))
        return LibrarySearch.unknownTag(in: parsedQuery, known: known)
    }

    /// The matching line under a row that matched only by its image text.
    private func textSnippet(for record: UploadRecord) -> AttributedString? {
        let query = parsedQuery
        guard !query.positiveWords.isEmpty else { return nil }
        let snapshot = appState.repository.library.snapshot
        let item = LibrarySearchItem(record: record, snapshot: snapshot)
        guard LibrarySearch.matchedByTextOnly(item, query: query, text: textMatches),
              let text = appState.textIndex.index.text(record.id) else { return nil }
        return LibrarySearch.snippet(text: text, words: query.positiveWords)
    }

    /// `tag:` and `in:` names while one is being typed.
    @ViewBuilder
    private var searchSuggestions: some View {
        if let context = LibrarySearch.completionContext(searchText) {
            let snapshot = appState.repository.library.snapshot
            let typed = LibraryFolding.fold(context.typed)
            let names = context.term == "tag"
                ? snapshot.tags.filter { typed.isEmpty || $0.foldedName.hasPrefix(typed) }.map(\.name)
                : snapshot.collections.filter { typed.isEmpty || $0.foldedName.hasPrefix(typed) }.map(\.name)
            ForEach(names.prefix(12), id: \.self) { name in
                Text(verbatim: name).searchCompletion(LibrarySearch.complete(searchText, term: context.term, name: name))
            }
        }
    }

    /// Cancelled jobs stay for a moment so the row can say so.
    private var activeJobs: [UploadJob] {
        appState.uploadManager.jobs.filter {
            switch $0.state {
            case .waiting, .uploading, .failed, .offline, .cancelled: return true
            case .succeeded: return false
            }
        }
    }

    private func rowSubtitle(_ record: UploadRecord) -> String {
        let time = record.createdAt.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        let day: String
        if calendar.isDateInToday(record.createdAt) {
            day = String(localized: "Today")
        } else if calendar.isDateInYesterday(record.createdAt) {
            day = String(localized: "Yesterday")
        } else {
            day = record.createdAt.formatted(.dateTime.month(.abbreviated).day())
        }
        if let source = record.sourceLabel {
            return "\(record.destinationName) \u{00B7} \(source) \u{00B7} \(day), \(time)"
        }
        return "\(record.destinationName) \u{00B7} \(day), \(time)"
    }

    private func selectFirstIfNeeded() {
        guard selectedIDs.isEmpty, let first = filteredRecords.first else { return }
        selectedIDs = [first.id]
    }

    // MARK: - Actions

    private var hiddenShortcuts: some View {
        Group {
            Button("") { isSearchFocused = true }
                .keyboardShortcut("f", modifiers: [.command])
            ForEach(LibraryLayout.allCases.filter { $0.shortcutKey != nil }) { option in
                Button("") { sceneLayout = option.rawValue }
                    .keyboardShortcut(KeyEquivalent(option.shortcutKey!), modifiers: [.command])
            }
            Button("") {
                if let record = records.first(where: { selectedIDs == [$0.id] }), !EdgeOwnLimitState.shared.isUsedUp(record) {
                    ClipboardService.copy(appState.uploadManager.copyText(for: record))
                }
            }
            .keyboardShortcut("c", modifiers: [.command])
            .disabled(isSearchFocused || selectedIDs.count != 1)
        }
        .hidden()
        .frame(width: 0, height: 0)
    }

    private func chooseAndUpload() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK {
            let inputs = panel.urls.map {
                UploadInput(fileURL: $0, originalFilename: $0.lastPathComponent, source: .filePicker)
            }
            appState.uploadManager.upload(inputs)
        }
    }

    private var dropOverlay: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .padding(12)
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(Color.accentColor)
                Text("Release to upload").font(.title3.bold())
            }
        }
        .allowsHitTesting(false)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var inputs: [UploadInput] = []
        let group = DispatchGroup()
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    inputs.append(UploadInput(fileURL: url, originalFilename: url.lastPathComponent, source: .dragDrop))
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard !inputs.isEmpty else { return }
            if let browser = currentBrowser {
                browser.upload(inputs.map(\.fileURL), source: .dragDrop, using: appState.uploadManager)
            } else {
                appState.uploadManager.upload(inputs)
            }
        }
        return true
    }

    private var deleteAlertTitle: String {
        if recordsPendingDeletion.count > 1 {
            return String(localized: "Delete \(recordsPendingDeletion.count) files?")
        }
        if let record = recordsPendingDeletion.first {
            return String(localized: "Delete \u{201C}\(record.localFilename)\u{201D} from \(record.destinationName)?")
        }
        return ""
    }

    private var deleteAlertMessage: String {
        // To the trash only when every one's destination keeps one.
        let trash = recordsPendingDeletion.allSatisfy { record in
            appState.destinationStore.destination(for: record)?.usesTrash ?? false
        }
        if recordsPendingDeletion.count > 1 {
            return DeleteCopy.message(count: recordsPendingDeletion.count, trash: trash)
        }
        if let record = recordsPendingDeletion.first, appState.uploadManager.isSuperseded(record) {
            return String(localized: "A newer upload has the same name in the bucket, so only this history entry is removed. The file stays.")
        }
        return DeleteCopy.message(count: 1, trash: trash)
    }

    private func deleteRemote(_ recordsToDelete: [UploadRecord], deleteCopies: Bool = false) async {
        let preDeletionList = filteredRecords
        let anchorIndex = recordsToDelete.count == 1
            ? preDeletionList.firstIndex(where: { $0.id == recordsToDelete[0].id })
            : nil

        for record in recordsToDelete {
            deletionInFlight.insert(record.id)
            deletionErrors[record.id] = nil
            do {
                try await appState.uploadManager.deleteRemote(record, deleteCopies: deleteCopies)
                selectedIDs.remove(record.id)
            } catch {
                deletionErrors[record.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            deletionInFlight.remove(record.id)
        }

        guard recordsToDelete.count == 1, deletionErrors[recordsToDelete[0].id] == nil, let anchorIndex else { return }
        let remaining = preDeletionList.filter { $0.id != recordsToDelete[0].id }
        guard !remaining.isEmpty else { return }
        let nextIndex = min(anchorIndex, remaining.count - 1)
        selectedIDs = [remaining[nextIndex].id]
    }
}

// MARK: - Sidebar rows

private struct LibraryRowView: View {
    let record: UploadRecord
    let isDeleting: Bool
    let subtitle: String
    var tags: [LibraryTag] = []
    /// The image text line that matched the search.
    var snippet: AttributedString?
    /// Synced from a destination that isn't on this Mac.
    var notHere = false
    /// Its link's last check (docs/checks-and-extras.md, part 2).
    var linkHealth: LinkHealthMonitor.Entry? = nil

    var body: some View {
        HStack(spacing: 10) {
            LibraryThumbnail(record: record, size: 44)
                .saturation(notHere ? 0 : 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(record.localFilename)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(record.localFilename)
                    if record.isStarred {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    }
                    if let linkHealth, linkHealth.isBroken {
                        Image(systemName: "exclamationmark.circle.fill").font(.caption2).foregroundStyle(.red)
                            .help(LinkHealth.label(linkHealth.state, reason: linkHealth.reason))
                            .accessibilityLabel(LinkHealth.label(linkHealth.state, reason: linkHealth.reason))
                    } else if linkHealth?.state == .expiring {
                        Image(systemName: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                            .help(LinkHealth.label(.expiring, reason: nil))
                    }
                    if let note = record.note, !note.isEmpty {
                        Image(systemName: "note.text").font(.caption2).foregroundStyle(.secondary)
                            .help(String(note.prefix(200)))
                    }
                    ForEach(tags.prefix(3), id: \.id) { tag in
                        TagChip(name: tag.name, color: tag.color)
                    }
                    if tags.count > 3 {
                        Text(verbatim: "+\(tags.count - 3)").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                if let snippet {
                    Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    if notHere {
                        Label("Not on this device", systemImage: "icloud.slash")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if let linkHealth, linkHealth.isBroken {
                        Text(LinkHealth.brokenRowLabel(linkHealth.state))
                            .foregroundStyle(AktarColor.warning)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    TranscriptRowStatus(recordID: record.id)
                    if let expiresAt = record.expiresAt {
                        Label(UploadExpiry.deletionLabel(for: expiresAt), systemImage: "timer")
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                            .fixedSize()
                            .help(record.expiryByApp == true ? String(localized: "Deleted by Aktar on this Mac when it\u{2019}s running (by Aktar)") : "")
                    }
                }
                .font(.caption)
            }
            if isDeleting {
                Spacer()
                ProgressView().controlSize(.small)
            }
        }
        .opacity(isDeleting || notHere ? 0.6 : 1)
        .padding(.vertical, 2)
    }
}

private struct ActiveUploadRow: View {
    let job: UploadJob
    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: 44, height: 44)
                .overlay(
                    Image(systemName: FileKindIcon.symbolName(for: job.displayName))
                        .foregroundStyle(.secondary)
                )
            VStack(alignment: .leading, spacing: 4) {
                Text(job.displayName).lineLimit(1)
                if let folderName = job.input.watch?.folderName {
                    Text("Watched: \(folderName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                switch job.state {
                case .uploading(let progress):
                    ProgressView(value: progress)
                    if job.isDownloading {
                        Text("Downloading the link\u{2026}").font(.caption).foregroundStyle(.secondary)
                    } else if job.resuming {
                        Text("Resuming upload\u{2026}").font(.caption).foregroundStyle(.secondary)
                    } else if job.earlyLink != nil {
                        Text("Link copied, uploading\u{2026}").font(.caption).foregroundStyle(.secondary)
                    }
                case .waiting:
                    Text("Waiting\u{2026}").font(.caption).foregroundStyle(.secondary)
                case .offline:
                    HStack(spacing: 6) {
                        Label("Waiting for a connection", systemImage: "wifi.slash")
                            .labelStyle(.titleAndIcon)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Retry") { appState.uploadManager.retry(job) }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                    }
                case .failed(let message):
                    HStack(spacing: 6) {
                        Text(message).font(.caption2).foregroundStyle(.red).lineLimit(1)
                        Button("Retry") { appState.uploadManager.retry(job) }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                    }
                case .cancelled:
                    Text("Cancelled").font(.caption).foregroundStyle(.secondary)
                case .succeeded:
                    EmptyView()
                }
            }
            switch job.state {
            case .waiting, .uploading, .failed, .offline:
                Button {
                    appState.uploadManager.cancel(job)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(job.earlyLink != nil ? "Cancel and take back the copied link" : "Cancel")
            case .succeeded, .cancelled:
                EmptyView()
            }
        }
        .padding(.vertical, 2)
    }
}

private struct NoSearchResultsRow: View {
    let clearSearch: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("No matching uploads").foregroundStyle(.secondary)
            Button("Clear Search", action: clearSearch)
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .listRowSeparator(.hidden)
    }
}

/// Square, `aspectFit` thumbnail on a faint checkerboard so transparent PNGs
/// stay legible; falls back to a file-kind glyph (based on the extension)
/// for files with no thumbnail (yet). One this Mac doesn't have is looked
/// for once the row shows; see `RemoteThumbnailLoader`.
private struct LibraryThumbnail: View {
    @Environment(AppState.self) private var appState
    let record: UploadRecord
    let size: CGFloat

    var body: some View {
        ZStack {
            if let thumb = ThumbnailStore.shared.image(for: record.id) {
                CheckerboardBackground()
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Color.secondary.opacity(0.08)
                Image(systemName: FileKindIcon.symbolName(for: record.localFilename))
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18))
        .task(id: record.id) {
            guard let destination = appState.destinationStore.destination(for: record), destination.id == record.destinationID else {
                // Synced from elsewhere: from its links instead.
                if appState.sync.isEnabled { await RemoteThumbnailLoader.shared.loadSyncedThumbnail(for: record) }
                return
            }
            await RemoteThumbnailLoader.shared.loadThumbnail(for: record, destination: destination)
        }
    }
}

/// A drop-in replacement for `AsyncImage` with an explicit request timeout,
/// so a stalled connection resolves to `.failure` instead of spinning
/// forever, and `URLCache.shared` reuse so a preview already loaded
/// elsewhere in the app shows up instantly here too.
enum RemoteImagePhase {
    case empty
    case success(Image)
    case failure
}

struct RemoteImage<Content: View>: View {
    let url: URL?
    /// The link is still being made (a presigned one): stays `.empty`.
    var pending = false
    @ViewBuilder let content: (RemoteImagePhase) -> Content

    @State private var phase: RemoteImagePhase = .empty

    var body: some View {
        content(phase)
            .task(id: [url?.absoluteString ?? "", pending ? "pending" : ""]) { await load() }
    }

    private func load() async {
        phase = .empty
        if pending { return }
        guard let url else { phase = .failure; return }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
        request.timeoutInterval = 15
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                phase = .failure
                return
            }
            // A photo too large to decode safely isn't previewed.
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
               let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
               ImagePixelLimit.isTooLarge(width: width, height: height) {
                phase = .failure
                return
            }
            guard let nsImage = NSImage(data: data) else {
                phase = .failure
                return
            }
            phase = .success(Image(nsImage: nsImage))
        } catch {
            phase = .failure
        }
    }
}

/// Downloads a remote file's raw bytes for preview (PDF, text, markdown).
/// The original upload isn't kept locally, so this fetches on demand each
/// time a non-image detail is viewed. Files over `maxBytes` aren't
/// previewed: `knownSize` (history's or the listing's size) turns them away
/// before anything is downloaded, and the download stops once it gets past
/// the limit anyway. Nothing is cached on disk, and a redirect to another
/// host isn't followed.
enum RemoteFilePhase {
    case loading
    case success(Data)
    case failure
    case tooLarge
}

struct RemoteFileLoader<Content: View>: View {
    static var maxBytes: Int64 { 25 * 1024 * 1024 }

    let url: URL?
    var knownSize: Int64? = nil
    @ViewBuilder let content: (RemoteFilePhase) -> Content

    @State private var phase: RemoteFilePhase = .loading

    var body: some View {
        Group {
            if case .tooLarge = phase {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("Too large to preview (over 25 MB).").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content(phase)
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        phase = .loading
        if let knownSize, knownSize > Self.maxBytes {
            phase = .tooLarge
            return
        }
        guard let url else { phase = .failure; return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 15
        do {
            let (bytes, response) = try await PreviewDownload.session.bytes(for: request, delegate: PreviewDownload.SameHostRedirects())
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                phase = .failure
                return
            }
            if response.expectedContentLength > Self.maxBytes {
                phase = .tooLarge
                return
            }
            var data = Data()
            data.reserveCapacity(Int(max(0, min(response.expectedContentLength, Self.maxBytes))))
            for try await byte in bytes {
                data.append(byte)
                if data.count > Self.maxBytes {
                    phase = .tooLarge
                    return
                }
            }
            phase = .success(data)
        } catch {
            phase = .failure
        }
    }
}

/// The connection previews download through: nothing cached, in memory or
/// on disk.
enum PreviewDownload {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration)
    }()

    /// Follows a redirect only to the same host.
    final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let from = task.originalRequest?.url?.host?.lowercased()
            let to = request.url?.host?.lowercased()
            completionHandler(from != nil && from == to ? request : nil)
        }
    }
}

struct PDFKitView: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        nsView.document = PDFDocument(data: data)
    }
}

struct TextFilePreview: View {
    let data: Data
    let renderMarkdown: Bool

    var body: some View {
        ScrollView {
            content
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var content: some View {
        if let text = String(data: data, encoding: .utf8) {
            if renderMarkdown {
                MarkdownBlocksView(blocks: MarkdownParser.parse(text))
            } else {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            }
        } else {
            Text("Preview unavailable").foregroundStyle(.secondary)
        }
    }
}

/// A minimal Markdown renderer. Foundation's `AttributedString(markdown:)`
/// parses inline styling (bold, links, code spans) fine, but flattening a
/// whole document into one `Text` loses block structure entirely: headings
/// run straight into the next paragraph with no break. This splits the
/// source into blocks by blank lines first, then applies the inline parser
/// within each block, so headings, paragraphs, lists, and code fences each
/// get their own line/style.
private enum MarkdownBlock: Identifiable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case listItem(String)
    case codeBlock(String)
    case rule

    var id: String {
        switch self {
        case .heading(let level, let text): return "h\(level)-\(text)"
        case .paragraph(let text): return "p-\(text)"
        case .listItem(let text): return "l-\(text)"
        case .codeBlock(let text): return "c-\(text)"
        case .rule: return "r-\(UUID().uuidString)"
        }
    }
}

private enum MarkdownParser {
    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraphLines: [String] = []
        var codeLines: [String]?

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            let joined = paragraphLines.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraphLines.removeAll()
        }

        for rawLine in text.components(separatedBy: .newlines) {
            if codeLines != nil {
                if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    blocks.append(.codeBlock(codeLines!.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    codeLines!.append(rawLine)
                }
                continue
            }

            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushParagraph()
                codeLines = []
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.rule)
                continue
            }
            if trimmed.hasPrefix("#") {
                let level = min(trimmed.prefix { $0 == "#" }.count, 6)
                let rest = trimmed.dropFirst(level)
                if rest.hasPrefix(" ") {
                    flushParagraph()
                    blocks.append(.heading(level: level, text: rest.trimmingCharacters(in: .whitespaces)))
                    continue
                }
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flushParagraph()
                blocks.append(.listItem(String(trimmed.dropFirst(2))))
                continue
            }

            paragraphLines.append(trimmed)
        }
        flushParagraph()
        if let codeLines { blocks.append(.codeBlock(codeLines.joined(separator: "\n"))) }
        return blocks
    }
}

private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(blocks) { block in
                blockView(block)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            inlineText(text)
                .font(headingFont(level))
                .padding(.top, level <= 2 ? 6 : 2)
        case .paragraph(let text):
            inlineText(text)
        case .listItem(let text):
            HStack(alignment: .top, spacing: 6) {
                Text(verbatim: "\u{2022}")
                inlineText(text)
            }
        case .codeBlock(let text):
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 6))
        case .rule:
            Divider()
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: return .title2.bold()
        case 2: return .title3.bold()
        default: return .headline
        }
    }

    private func inlineText(_ raw: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: raw, options: options) {
            return Text(attributed)
        }
        return Text(raw)
    }
}

struct CheckerboardBackground: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = max(size.width / 8, 4)
            var y: CGFloat = 0
            var row = 0
            while y < size.height {
                var x: CGFloat = 0
                var col = 0
                while x < size.width {
                    if (row + col).isMultiple(of: 2) {
                        context.fill(
                            Path(CGRect(x: x, y: y, width: step, height: step)),
                            with: .color(.secondary.opacity(0.12))
                        )
                    }
                    x += step
                    col += 1
                }
                y += step
                row += 1
            }
        }
        .background(Color.secondary.opacity(0.06))
    }
}

// MARK: - Empty / placeholder states

private struct EmptyLibraryView: View {
    let upload: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.up")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Your uploads will appear here")
                .font(.title3.bold())
            Button("Upload File\u{2026}", action: upload)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NoSelectionView: View {
    var body: some View {
        Text("Select an upload to view its details")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Single selection detail

private struct UploadDetailView: View {
    let record: UploadRecord
    let isDeleting: Bool
    let deletionError: String?
    let requestZoom: () -> Void
    let requestRemoteDeletion: () -> Void
    let retryDeletion: () -> Void
    let removeFromHistory: () -> Void

    @State private var justCopiedURL = false
    /// Where a WebDAV or SFTP upload's preview loads from, once known
    /// (`BackendPreview`); S3 previews load from the public link as before.
    @State private var resolvedPreview: (id: UUID, url: URL?)?
    @Environment(AppState.self) private var appState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                preview
                if let deletionError {
                    deletionErrorBanner(deletionError)
                }
                if notHere {
                    Label(NotHereNotice.text(record, sync: appState.sync), systemImage: "icloud.slash")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                linkSection
                // A short link would lead to the used-up link.
                if !ownLinkUsedUp {
                    ShortLinkSection(record: record)
                }
                EdgeStatsSection(record: record)
                EdgeLinksSection(record: record)
                EdgeCommentsSection(record: record)
                LibraryDetailSection(record: record)
                detailsSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .toolbar { toolbarContent }
        .task(id: record.id) {
            guard !record.isEncrypted else { return }
            if readsBucket {
                resolvedPreview = (record.id, await appState.uploadManager.ownReadURL(for: record))
                return
            }
            guard let destination = backendDestination else { return }
            let url = await BackendPreview.url(
                for: record.objectKey,
                destination: destination,
                publicURL: record.publicURL,
                size: Int64(record.byteSize),
                modified: record.writtenAt,
                media: MediaPreview.canPlay(filename: record.localFilename)
            )
            resolvedPreview = (record.id, url)
        }
        .task(id: record.id) {
            guard record.edgeLimit != nil else { return }
            do {
                let limit = try await appState.uploadManager.edgeOwnLimit(of: record)
                EdgeOwnLimitState.shared.set(EdgeLimit.isUsedUp(limit), for: record.id)
            } catch {
                // No answer keeps today's row.
            }
        }
    }

    /// The link row says "Used up" instead of Copy, QR code and Open, and
    /// nothing else in the details copies, shares, shows or opens the link.
    private var ownLinkUsedUp: Bool {
        EdgeOwnLimitState.shared.isUsedUp(record)
    }

    /// Synced from a destination that isn't on this Mac.
    private var notHere: Bool {
        _ = appState.sync.directoryRevision
        return appState.sync.isEnabled && !appState.destinationStore.isAvailable(record)
    }

    /// The upload's destination when it's a kind of storage without
    /// temporary links (WebDAV, SFTP).
    private var backendDestination: DestinationConfig? {
        appState.destinationStore.destination(for: record).flatMap { $0.kind != .s3 ? $0 : nil }
    }

    /// With Aktar Edge, previews read the bucket directly, so opening the
    /// details doesn't count a view or a download (`EdgeOwnReads`).
    private var readsBucket: Bool {
        EdgeOwnReads.readsBucket(appState.destinationStore.destination(for: record))
    }

    /// The public link, or for WebDAV and SFTP what `BackendPreview` found,
    /// or with Aktar Edge a presigned link to the bucket.
    private var previewSource: URL? {
        guard backendDestination != nil || readsBucket else { return record.loadableURL }
        return resolvedPreview?.id == record.id ? resolvedPreview?.url : nil
    }

    private var isResolvingPreview: Bool {
        (backendDestination != nil || readsBucket) && !record.isEncrypted && resolvedPreview?.id != record.id
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(record.localFilename).font(.title3.bold())
            Text("\(record.destinationName) \u{00B7} Uploaded \(record.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private enum PreviewKind {
        case image
        case pdf
        case text(markdown: Bool)
        /// A video or audio file AVFoundation can play.
        case media
        case unsupported

        /// Loads the file itself (media load theirs when played).
        var loadsFile: Bool {
            switch self {
            case .image, .pdf, .text: return true
            case .media, .unsupported: return false
            }
        }
    }

    private var previewKind: PreviewKind {
        // The bucket only has noise; the thumbnail made here is all there is.
        if record.isEncrypted { return .unsupported }
        if record.mimeType.hasPrefix("image/") { return .image }
        if record.mimeType == "application/pdf" { return .pdf }
        let ext = (record.localFilename as NSString).pathExtension.lowercased()
        if ext == "md" || ext == "markdown" { return .text(markdown: true) }
        let textExtensions: Set<String> = ["txt", "json", "yml", "yaml", "swift", "js", "ts", "py", "log", "csv", "xml", "html", "css"]
        if record.mimeType.hasPrefix("text/") || textExtensions.contains(ext) {
            return .text(markdown: false)
        }
        if MediaPreview.canPlay(filename: record.localFilename) { return .media }
        return .unsupported
    }

    @ViewBuilder
    private var preview: some View {
        if isResolvingPreview, previewKind.loadsFile {
            ProgressView()
                .frame(maxWidth: .infinity)
                .frame(height: 320)
        } else {
            loadedPreview
        }
    }

    @ViewBuilder
    private var loadedPreview: some View {
        switch previewKind {
        case .image:
            Button(action: requestZoom) {
                ZStack {
                    CheckerboardBackground()
                    RemoteImage(url: previewSource) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fit)
                        case .failure:
                            brokenPreview
                        case .empty:
                            if let thumb = ThumbnailStore.shared.image(for: record.id) {
                                Image(nsImage: thumb)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .opacity(0.6)
                            } else {
                                ProgressView()
                            }
                        }
                    }
                    .padding(8)
                }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 10))

        case .pdf:
            RemoteFileLoader(url: previewSource, knownSize: Int64(record.byteSize)) { phase in
                switch phase {
                case .success(let data):
                    PDFKitView(data: data)
                case .failure, .tooLarge:
                    brokenPreview
                case .loading:
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 420)
            .clipShape(RoundedRectangle(cornerRadius: 10))

        case .text(let markdown):
            RemoteFileLoader(url: previewSource, knownSize: Int64(record.byteSize)) { phase in
                switch phase {
                case .success(let data):
                    TextFilePreview(data: data, renderMarkdown: markdown)
                case .failure, .tooLarge:
                    brokenPreview
                case .loading:
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .background(Color.secondary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 10))

        case .media:
            MediaPreview(filename: record.localFilename, poster: ThumbnailStore.shared.image(for: record.id)) {
                // Presigned, so a private bucket plays too; WebDAV and SFTP
                // play a downloaded copy when the link doesn't load.
                if let destination = backendDestination {
                    return await BackendPreview.url(
                        for: record.objectKey,
                        destination: destination,
                        publicURL: record.publicURL,
                        size: Int64(record.byteSize),
                        modified: record.writtenAt,
                        media: true
                    )
                }
                // With Aktar Edge, never the link through the Worker.
                if readsBucket { return await appState.uploadManager.ownReadURL(for: record) }
                return (try? await appState.uploadManager.signedURL(for: record, validFor: .hour)) ?? record.loadableURL
            }
            .id(record.id)
            .frame(maxWidth: .infinity)
            .frame(height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 10))

        case .unsupported:
            fileKindPreview
                .frame(maxWidth: .infinity)
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }

    private var fileKindPreview: some View {
        Button {
            if !ownLinkUsedUp, let url = record.shareURL { NSWorkspace.shared.open(url) }
        } label: {
            VStack(spacing: 10) {
                // A video's frame, a document's first page and the like.
                if let thumb = ThumbnailStore.shared.image(for: record.id) {
                    // At most half its pixel size (Retina), so it's never
                    // blurry from being scaled up.
                    let pixels = thumb.representations.first.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? thumb.size
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: pixels.width / 2, maxHeight: min(240, pixels.height / 2))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                } else {
                    Image(systemName: FileKindIcon.symbolName(for: record.localFilename))
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                }
                if !ownLinkUsedUp {
                    Text("Open in Browser").font(.caption).foregroundStyle(Color.accentColor)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.06))
        }
        .buttonStyle(.plain)
        .disabled(ownLinkUsedUp)
    }

    private var brokenPreview: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("Preview unavailable").font(.caption).foregroundStyle(.secondary)
            if !ownLinkUsedUp {
                Button("Open in Browser") {
                    if let url = record.publicURL { NSWorkspace.shared.open(url) }
                }
                .font(.caption)
            }
        }
    }

    private func deletionErrorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout)
            Spacer()
            Button("Try Again", action: retryDeletion)
        }
        .padding(10)
        .background(Color.orange.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var linkSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(record.isEncrypted ? LocalizedStringKey("Encrypted Link") : record.sharePageKey != nil ? LocalizedStringKey("Share Page") : LocalizedStringKey("Link"))
                .font(.subheadline.bold()).foregroundStyle(.secondary)
            HStack {
                Text(record.shareURLString)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(record.shareURLString)
                Spacer(minLength: 8)
                if ownLinkUsedUp {
                    Text("Used up").foregroundStyle(.secondary)
                } else {
                    Button {
                        copyURL()
                    } label: {
                        Image(systemName: justCopiedURL ? "checkmark" : "doc.on.doc")
                    }
                    .help("Copy URL")
                    Button {
                        QRCodeWindowController.shared.show(for: record, uploadManager: appState.uploadManager)
                    } label: {
                        Image(systemName: "qrcode")
                    }
                    .help("Show QR Code")
                    Button {
                        if let url = record.shareURL { NSWorkspace.shared.open(url) }
                    } label: {
                        Image(systemName: "arrow.up.forward.square")
                    }
                    .help("Open in Browser")
                }
            }
            .buttonStyle(.plain)
            if record.sharePageKey != nil, !record.isEncrypted {
                Button("Copy File Link") { ClipboardService.copy(record.publicURLString) }
                    .controlSize(.small)
            }
        }
    }

    private var detailsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Details").font(.subheadline.bold()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                DetailRow(label: "Destination", value: record.destinationName)
                if let primary = record.fallbackFrom {
                    Text("Uploaded to \(record.destinationName) because \(primary) failed")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !record.mirrorCopies.isEmpty {
                    MirrorCopiesRow(record: record)
                }
                if let source = record.sourceLabel {
                    DetailRow(label: "Source", value: source)
                }
                if let message = record.requestNote {
                    DetailRow(label: "Message", value: message)
                }
                if record.sharePageClosed == true {
                    DetailRow(label: "Link", value: String(localized: "Closed"))
                }
                DetailRow(
                    label: "File size",
                    value: ByteCountFormatter.string(fromByteCount: Int64(record.byteSize), countStyle: .file)
                )
                DetailRow(
                    label: "Uploaded",
                    value: record.createdAt.formatted(date: .abbreviated, time: .shortened),
                    tooltip: record.createdAt.formatted(date: .complete, time: .standard)
                )
                if let replacedAt = record.replacedAt {
                    DetailRow(
                        label: "Replaced",
                        value: replacedAt.formatted(date: .abbreviated, time: .shortened),
                        tooltip: replacedAt.formatted(date: .complete, time: .standard)
                    )
                }
                if let expiresAt = record.expiresAt {
                    DetailRow(
                        label: "Deletes",
                        value: expiresAt.formatted(date: .abbreviated, time: .shortened) + (record.expiryByApp == true ? " " + String(localized: "(by Aktar)") : ""),
                        tooltip: expiresAt.formatted(date: .complete, time: .standard)
                    )
                }
            }
        }
    }

    private func copyURL() {
        ClipboardService.copy(appState.uploadManager.copyText(for: record))
        justCopiedURL = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            justCopiedURL = false
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            // A used-up own link is offered nowhere (docs/aktar-edge.md, E2).
            if !ownLinkUsedUp {
                Button {
                    copyURL()
                } label: {
                    Label(justCopiedURL ? LocalizedStringKey("Copied") : LocalizedStringKey("Copy URL"), systemImage: justCopiedURL ? "checkmark" : "doc.on.doc")
                }
            }
            Menu {
                if !ownLinkUsedUp {
                    // With the short link when the upload has one.
                    Menu("Copy As") {
                        Button("Markdown") {
                            ClipboardService.copy(appState.uploadManager.formattedLink(for: record, mode: .markdown))
                        }
                        Button("HTML") {
                            ClipboardService.copy(appState.uploadManager.formattedLink(for: record, mode: .html))
                        }
                        Button("Custom") {
                            ClipboardService.copy(appState.uploadManager.formattedLink(for: record, mode: .custom))
                        }
                    }
                    RecordShortLinkMenuItems(record: record)
                }
                Button("Copy Object Key") { ClipboardService.copy(record.objectKey) }
                if !ownLinkUsedUp {
                    RecordTemporaryLinkMenu(record: record)
                    RecordLimitedLinkMenuItem(record: record)
                    Button("Show QR Code") {
                        QRCodeWindowController.shared.show(for: record, uploadManager: appState.uploadManager)
                    }
                    Divider()
                    Button("Open in Browser") {
                        if let url = record.shareURL { NSWorkspace.shared.open(url) }
                    }
                }
                Divider()
                if notHere {
                    Button("Replace File\u{2026}") {}.disabled(true)
                    Text(NotHereNotice.text(record, sync: appState.sync))
                } else {
                    if appState.destinationStore.canAddressByKey(record) {
                        Button("Replace File\u{2026}") { ReplaceFile.replace(record, using: appState.uploadManager) }
                        if CaptureCenter.shared.canEditAgain(record) {
                            Button("Edit Again\u{2026}") { CaptureCenter.shared.editAgain(record) }
                        }
                        if GIFTasks.canConvert(record) {
                            Button("Convert to GIF") { GIFTasks.shared.convertAndUpload(record, appState: appState) }
                        }
                    }
                    PageLinkMenuItem(record: record)
                    EditGalleryMenuItem(record: record)
                    TranscriptMenuItems(record: record)
                }
                Divider()
                if isDeleting {
                    Label("Deleting\u{2026}", systemImage: "hourglass")
                } else if notHere {
                    Button("Delete Remote File\u{2026}", role: .destructive) {}.disabled(true)
                } else if appState.destinationStore.canDeleteRemotely(record) {
                    Button("Delete Remote File\u{2026}", role: .destructive, action: requestRemoteDeletion)
                }
                Button("Remove from History", role: .destructive, action: removeFromHistory)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
        }
    }
}

struct DetailRow: View {
    let label: LocalizedStringKey
    let value: String
    var tooltip: String?

    var body: some View {
        let content = HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 96, alignment: .leading)
            Text(value).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.callout)

        if let tooltip {
            content.help(tooltip)
        } else {
            content
        }
    }
}

// MARK: - Zoomed preview

private struct ZoomedPreviewView: View {
    let record: UploadRecord
    let dismiss: () -> Void

    @Environment(AppState.self) private var appState
    @State private var source: URL??

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(record.localFilename).font(.headline)
                Spacer()
                Button("Done", action: dismiss)
            }
            .padding()
            // With Aktar Edge nothing loads before the presigned link is
            // there: the public one would count a view.
            let readsBucket = EdgeOwnReads.readsBucket(appState.destinationStore.destination(for: record))
            RemoteImage(url: source ?? (readsBucket ? nil : record.loadableURL), pending: source == nil && readsBucket) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fit)
                case .failure:
                    VStack(spacing: 8) {
                        Text("Preview unavailable").foregroundStyle(.secondary)
                        if let url = record.publicURL, !EdgeOwnLimitState.shared.isUsedUp(record) {
                            Button("Open in Browser") { NSWorkspace.shared.open(url) }
                        }
                    }
                case .empty:
                    if let thumb = ThumbnailStore.shared.image(for: record.id) {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .opacity(0.6)
                    } else {
                        ProgressView()
                    }
                }
            }
            .padding()
        }
        .frame(minWidth: 480, idealWidth: 760, minHeight: 360, idealHeight: 600)
        .task(id: record.id) {
            // As in the detail view: with Aktar Edge the bucket itself,
            // WebDAV and SFTP may need a copy.
            if EdgeOwnReads.readsBucket(appState.destinationStore.destination(for: record)) {
                source = .some(await appState.uploadManager.ownReadURL(for: record))
                return
            }
            guard let destination = appState.destinationStore.destination(for: record).flatMap({ $0.kind != .s3 ? $0 : nil }) else {
                source = .some(record.loadableURL)
                return
            }
            source = .some(await BackendPreview.url(
                for: record.objectKey,
                destination: destination,
                publicURL: record.publicURL,
                size: Int64(record.byteSize),
                modified: record.writtenAt
            ))
        }
    }
}

// MARK: - Multi selection detail

private struct MultiSelectionDetailView: View {
    let records: [UploadRecord]
    let actions: LibraryActions
    let collectionFilter: UUID?
    let requestRemoteDeletion: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 96, maximum: 96), spacing: 12)]

    /// The records whose links Copy URLs and Copy Markdown copy: not one
    /// whose own link is known to be used up.
    private var copyable: [UploadRecord] {
        records.filter { !EdgeOwnLimitState.shared.isUsedUp($0) }
    }

    var body: some View {
        VStack(spacing: 12) {
            Text("\(records.count) items selected").font(.title3.bold())

            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(records) { record in
                        VStack(spacing: 4) {
                            LibraryThumbnail(record: record, size: 96)
                            Text(record.localFilename)
                                .font(.caption2)
                                .lineLimit(1)
                                .frame(width: 96)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            HStack {
                Button("Copy URLs") {
                    ClipboardService.copy(copyable.map(\.shareURLString).joined(separator: "\n"))
                }
                .disabled(copyable.isEmpty)
                Button("Copy Markdown") {
                    let lines = copyable.map {
                        OutputFormatter.format(
                            publicURL: $0.publicURL ?? URL(string: $0.publicURLString)!,
                            mode: .markdown,
                            filename: $0.localFilename
                        )
                    }
                    ClipboardService.copy(lines.joined(separator: "\n"))
                }
                .disabled(copyable.isEmpty)
                Menu("More") {
                    LibraryBulkMenu(actions: actions, ids: records.map(\.id), collectionFilter: collectionFilter)
                }
                .fixedSize()
                Button("Delete Remote Files\u{2026}", role: .destructive, action: requestRemoteDeletion)
            }
        }
        .padding()
    }
}

/// The parsed search and its image text matches, kept while the text and
/// the index don't change.
@MainActor
private final class SearchCache {
    private var text: String?
    private var parsed = LibraryQuery()
    private var matchesKey: (String, Int)?
    private var cachedMatches = LibraryTextMatches.none

    func query(_ text: String) -> LibraryQuery {
        if self.text != text {
            self.text = text
            parsed = LibraryQuery.parse(text)
        }
        return parsed
    }

    func matches(_ text: String, revision: Int, compute: (LibraryQuery) -> LibraryTextMatches) -> LibraryTextMatches {
        if let key = matchesKey, key.0 == text, key.1 == revision { return cachedMatches }
        cachedMatches = compute(query(text))
        matchesKey = (text, revision)
        return cachedMatches
    }
}

/// What a record synced from a destination that isn't on this Mac says
/// about its disabled actions (docs/history-sync.md, "Records whose
/// destination isn't here").
enum NotHereNotice {
    @MainActor
    static func text(_ record: UploadRecord, sync: SyncService) -> String {
        let destination = record.destinationName.isEmpty ? String(localized: "its destination") : record.destinationName
        let origin = sync.originName(record.origin) ?? String(localized: "the device that uploaded it")
        return String(localized: "Add \(destination) to this device to manage this file. Use Share to Another Device on \(origin).")
    }
}
