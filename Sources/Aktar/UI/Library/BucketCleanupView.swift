import AppKit
import Observation
import SwiftData
import SwiftUI

/// Clean Up for the bucket being browsed (docs/bucket-cleanup.md): lists
/// the whole bucket once, then shows duplicates, files no history knows,
/// history records whose files are gone, and the largest files. Deletes go
/// through the bucket browser's own delete, so Trash and history follow.
@MainActor
@Observable
final class BucketCleanupModel {
    enum Phase: Equatable {
        case idle
        case scanning(Int)
        case done
        case failed(String)
    }

    enum Section: Hashable, CaseIterable {
        case filters
        case duplicates
        case orphans
        case missing
        case largest
    }

    let browser: BucketBrowserModel
    private let appState: AppState
    var destination: DestinationConfig { browser.destination }

    private(set) var phase = Phase.idle
    var section = Section.filters

    // MARK: Filters (folder, age, size, Library)

    /// What the Library knows about a file: starred ones are never picked
    /// for you; a link pasted in notes is worth a warning.
    struct LibraryInfo {
        let name: String
        let starred: Bool
        let noteLinks: Int
    }

    private(set) var library: [String: LibraryInfo] = [:] { didSet { version += 1 } }
    var folderFilter: String? { didSet { selectFiltered() } }
    var olderThanDays: Int? { didSet { selectFiltered() } }
    var largerThanMB: Int? { didSet { selectFiltered() } }
    var kindFilter: LibraryViewKind? { didSet { selectFiltered() } }
    var onlyNotInLibrary = false { didSet { selectFiltered() } }
    /// Set when another window asked for this cleanup ("Opened from Storage map").
    var openedFrom: String?

    var topFolders: [String] {
        Array(Set(files.compactMap { file -> String? in
            guard let slash = file.key.firstIndex(of: "/") else { return nil }
            return String(file.key[...slash])
        })).sorted()
    }

    private struct FilterKey: Equatable {
        let filter: BucketCleanup.Filter
        let kind: LibraryViewKind?
        let version: Int
    }

    /// `linked`: the ones a note in the Library has a link to.
    private typealias Filtered = (rows: [BucketObject], linked: [BucketObject])

    /// Worked out once: the view asks several times each time it's drawn,
    /// and a file ticked draws it.
    @ObservationIgnored private let filterMemo = LibraryMemo<FilterKey, Filtered>()
    /// Bumped with `files` and `library`.
    private var version = 0

    private var filteredRows: Filtered {
        let filter = BucketCleanup.Filter(folder: folderFilter, olderThanDays: olderThanDays, largerThanMB: largerThanMB, onlyNotInLibrary: onlyNotInLibrary)
        let kind = kindFilter
        return filterMemo.value(for: FilterKey(filter: filter, kind: kind, version: version)) {
            let library = library
            var rows = filter.matches(files) { library[$0] != nil }
            if let kind { rows.removeAll { LibraryViewKind.of(filename: $0.name) != kind } }
            return (rows, rows.filter { (library[$0.key]?.noteLinks ?? 0) > 0 })
        }
    }

    var filtered: [BucketObject] { filteredRows.rows }

    /// The first selected file whose link is in a note.
    var firstLinkedSelection: BucketObject? {
        filteredRows.linked.first { selectedKeys.contains($0.key) }
    }

    /// The filter's matches, starred ones left out.
    func selectFiltered() {
        guard phase == .done, section == .filters else { return }
        selectedKeys = Set(filtered.filter { library[$0.key]?.starred != true }.map(\.key))
    }

    private func libraryInfos() -> [String: LibraryInfo] {
        let id = destination.id
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.destinationID == id && $0.trashedAt == nil })
        let records = (try? appState.repository.modelContext.fetch(descriptor)) ?? []
        let notes = ((try? appState.repository.modelContext.fetch(FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.note != nil }))) ?? [])
            .compactMap(\.note).filter { $0.contains("://") }
        var result: [String: LibraryInfo] = [:]
        for record in records {
            let link = record.shareURLString
            let count = link.isEmpty ? 0 : notes.filter { $0.contains(link) }.count
            result[record.objectKey] = LibraryInfo(name: record.localFilename, starred: record.isStarred, noteLinks: count)
        }
        return result
    }
    private(set) var files: [BucketObject] = [] { didSet { version += 1 } }
    private(set) var groups: [BucketCleanup.DuplicateGroup] = []
    private(set) var orphans: [BucketObject] = []
    private(set) var missing: [BucketCleanup.RecordInfo] = []
    private(set) var largest: [BucketObject] = []
    /// Keys history uses, with the file name it shows.
    private(set) var usedKeys: [String: String] = [:]
    private(set) var checking: Set<String> = []
    private(set) var isDeleting = false
    private(set) var deleteErrors: [(key: String, message: String)] = []
    var selectedKeys: Set<String> = []
    var selectedMissing: Set<UUID> = []

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var knownHashes: [String: String] = [:]
    /// Pages and captions no record knows, by the file they belong to:
    /// deleted with it, so none is left behind unseen.
    @ObservationIgnored private var sidecars: [String: [String]] = [:]

    init(browser: BucketBrowserModel, appState: AppState) {
        self.browser = browser
        self.appState = appState
    }

    var totalSize: Int64 { BucketCleanup.totalSize(files) }

    /// Files and the lone share pages under Orphans, by key, for the
    /// selected total.
    @ObservationIgnored private var sizes: [String: Int64] = [:]

    var selectedSize: Int64 {
        selectedKeys.reduce(0) { $0 + (sizes[$1] ?? 0) }
    }

    // MARK: - Scan

    func scan() {
        scanTask?.cancel()
        reset()
        phase = .scanning(0)
        scanTask = Task { [weak self] in
            await self?.runScan()
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        if case .scanning = phase { phase = .idle }
    }

    private func reset() {
        files = []
        groups = []
        orphans = []
        missing = []
        largest = []
        selectedKeys = []
        selectedMissing = []
        deleteErrors = []
    }

    private func runScan() async {
        var listed: [BucketObject] = []
        do {
            let backend = try browser.backend()
            var token: String?
            repeat {
                let page = try await backend.listRecursively(prefix: "", continuationToken: token)
                guard !Task.isCancelled else { return }
                listed += page.objects
                phase = .scanning(listed.count)
                token = page.nextContinuationToken
            } while token != nil
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(BucketBrowserModel.errorMessage(error))
            return
        }
        let records = recordInfos()
        let known = BucketCleanup.knownKeys(records, mirrorKeys: mirrorKeys())
        let prefixes = browser.thumbnailPrefixes() + [SyncLayout.rootPrefix]
        let split = BucketCleanup.split(listed, thumbnailPrefixes: prefixes, known: known)
        files = split.files
        sidecars = split.sidecars
        sizes = Dictionary((split.files + split.pages).map { ($0.key, $0.size) }, uniquingKeysWith: { first, _ in first })
        usedKeys = BucketCleanup.usedKeys(records)
        knownHashes = BucketCleanup.knownHashes(records)
        groups = BucketCleanup.duplicateGroups(split.files)
        orphans = BucketCleanup.orphans(files: split.files, pages: split.pages, known: known)
        missing = BucketCleanup.missing(records, listed: Set(listed.map(\.key)))
        largest = BucketCleanup.largest(split.files)
        library = libraryInfos()
        phase = .done
        selectFiltered()
    }

    /// Every record of this destination on this Mac, synced ones too.
    private func recordInfos() -> [BucketCleanup.RecordInfo] {
        let id = destination.id
        let descriptor = FetchDescriptor<UploadRecord>(predicate: #Predicate { $0.destinationID == id })
        let records = (try? appState.repository.modelContext.fetch(descriptor)) ?? []
        return records.map {
            BucketCleanup.RecordInfo(
                id: $0.id, objectKey: $0.objectKey, filename: $0.localFilename, sharePageKey: $0.sharePageKey,
                contentHash: $0.contentHash, trashKey: $0.trashKey, isGone: $0.trashedAt != nil || $0.remoteDeletedAt != nil,
                transcriptKey: $0.transcriptKey
            )
        }
    }

    /// Copies on this destination of uploads that went elsewhere
    /// (docs/mirror-destinations.md).
    private func mirrorKeys() -> Set<String> {
        let id = destination.id.uuidString
        var keys = Set<String>()
        for record in appState.repository.recordsWithMirrorCopies() {
            for copy in record.mirrorCopies where copy.destinationId.caseInsensitiveCompare(id) == .orderedSame {
                if let key = copy.objectKey { keys.insert(key) }
            }
        }
        return keys
    }

    // MARK: - Duplicates

    /// Compares a "same size" group's files by SHA-256: from history where
    /// a record kept it, else downloaded (each at most 200 MB).
    func check(_ group: BucketCleanup.DuplicateGroup) {
        guard group.match == .sameSize, !checking.contains(group.id) else { return }
        checking.insert(group.id)
        let known = knownHashes
        Task {
            var hashes: [String: String] = [:]
            if let backend = try? browser.backend() {
                for object in group.objects {
                    if let hash = known[object.key] {
                        hashes[object.key] = hash
                        continue
                    }
                    guard object.size <= BucketCleanup.hashCheckLimit else { continue }
                    hashes[object.key] = await Self.downloadHash(object.key, backend: backend)
                }
            }
            checking.remove(group.id)
            guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
            groups.replaceSubrange(index...index, with: BucketCleanup.resolve(group, hashes: hashes))
        }
    }

    private static func downloadHash(_ key: String, backend: any StorageBackend) async -> String? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AktarCleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("file")
        guard (try? await backend.download(key: key, to: file, maxBytes: BucketCleanup.hashCheckLimit)) == true else { return nil }
        return await Task.detached(priority: .utility) {
            try? ContentHasher.hashes(of: file, md5: false, sha256: true).sha256
        }.value
    }

    func selectAllButNewest(_ group: BucketCleanup.DuplicateGroup) {
        selectedKeys.formUnion(BucketCleanup.allButNewest(group, usedKeys: Set(usedKeys.keys)))
    }

    func selectAllButNewestEverywhere() {
        for group in groups { selectAllButNewest(group) }
    }

    // MARK: - Delete

    /// Deletes the selected files one by one; one that fails is listed with
    /// why and the rest go on.
    func deleteSelected() async {
        let keys = Array(selectedKeys).sorted()
        guard !keys.isEmpty else { return }
        isDeleting = true
        defer { isDeleting = false }
        deleteErrors = []
        var deleted = Set<String>()
        await appState.uploadManager.galleries.together {
            await BucketBrowserModel.eachOf(keys) { [self] key in
                do {
                    try await browser.deleteObject(key, repository: appState.repository, shortLinks: appState.uploadManager.shortLinks)
                    deleted.insert(key)
                    for sidecar in sidecars[key] ?? [] {
                        do {
                            try await browser.deleteObject(sidecar, repository: appState.repository, shortLinks: appState.uploadManager.shortLinks)
                        } catch {
                            deleteErrors.append((sidecar, BucketBrowserModel.errorMessage(error)))
                        }
                    }
                    sidecars[key] = nil
                } catch {
                    deleteErrors.append((key, BucketBrowserModel.errorMessage(error)))
                }
            }
        }
        selectedKeys.subtract(deleted)
        files.removeAll { deleted.contains($0.key) }
        orphans.removeAll { deleted.contains($0.key) }
        largest.removeAll { deleted.contains($0.key) }
        groups = groups.compactMap { group in
            var group = group
            group.objects.removeAll { deleted.contains($0.key) }
            return group.objects.count > 1 ? group : nil
        }
        // Records of a deleted key are gone (or in the trash) now.
        for key in deleted { usedKeys[key] = nil }
    }

    /// Remove from History for records whose file is gone: no bucket call.
    func removeSelectedFromHistory() {
        let manager = appState.uploadManager
        for id in selectedMissing {
            if let record = appState.repository.record(id: id) { manager.removeFromHistory(record) }
        }
        missing.removeAll { selectedMissing.contains($0.id) }
        selectedMissing = []
    }
}

struct BucketCleanupView: View {
    @Bindable var model: BucketCleanupModel
    @State private var isConfirmingDelete = false
    @State private var isConfirmingRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            switch model.phase {
            case .idle:
                Spacer()
                Text("Scan lists every file in the bucket and looks for duplicates, files no history knows, records whose files are gone, and the largest files.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
                Spacer()
            case .scanning(let count):
                Spacer()
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Listed \(count) files\u{2026}")
                }
                .frame(maxWidth: .infinity)
                Spacer()
            case .failed(let message):
                Spacer()
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity)
                Spacer()
            case .done:
                Picker("Section", selection: $model.section) {
                    Text("Filters").tag(BucketCleanupModel.Section.filters)
                    Text("Duplicates (\(model.groups.count))").tag(BucketCleanupModel.Section.duplicates)
                    Text("Not in History (\(model.orphans.count))").tag(BucketCleanupModel.Section.orphans)
                    Text("Missing Files (\(model.missing.count))").tag(BucketCleanupModel.Section.missing)
                    Text("Largest Files").tag(BucketCleanupModel.Section.largest)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onChange(of: model.section) { _, new in
                    model.selectedKeys = []
                    if new == .filters { model.selectFiltered() }
                }
                sectionContent
                footer
            }
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 480)
        .confirmationDialog(
            model.selectedKeys.count == 1
                ? Text("Delete 1 file (\(ByteCountFormatter.string(fromByteCount: model.selectedSize, countStyle: .file)))?")
                : Text("Delete \(model.selectedKeys.count) files (\(ByteCountFormatter.string(fromByteCount: model.selectedSize, countStyle: .file)))?"),
            isPresented: $isConfirmingDelete
        ) {
            Button("Delete", role: .destructive) {
                Task { await model.deleteSelected() }
            }
        } message: {
            Text(DeleteCopy.message(keys: Array(model.selectedKeys), trash: model.destination.usesTrash))
        }
        .confirmationDialog(Text("Remove \(model.selectedMissing.count) records from history?"), isPresented: $isConfirmingRemove) {
            Button("Remove from History", role: .destructive) { model.removeSelectedFromHistory() }
        } message: {
            Text("The files are already gone from the bucket. Nothing else changes.")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "paintbrush")
                .font(.title2)
                .foregroundStyle(AktarColor.signal)
                .frame(width: 48, height: 48)
                .background(AktarColor.signalSoft, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                if model.phase == .done {
                    Text("Free up \(ByteCountFormatter.string(fromByteCount: model.selectedSize, countStyle: .file)) in \(model.destination.name)")
                        .font(.title3.weight(.semibold))
                    if model.section == .filters {
                        Text("\(model.selectedKeys.count) of \(model.filtered.count) files selected \u{00B7} starred files are never selected for you")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(model.files.count) files, \(ByteCountFormatter.string(fromByteCount: model.totalSize, countStyle: .file))")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Clean Up \(model.destination.name)").font(.title3.weight(.semibold))
                }
            }
            Spacer()
            switch model.phase {
            case .scanning:
                Button("Cancel") { model.cancelScan() }
            case .idle:
                Button("Scan") { model.scan() }
                    .keyboardShortcut(.defaultAction)
            case .done, .failed:
                Button("Rescan") { model.scan() }
            }
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch model.section {
        case .filters: filters
        case .duplicates: duplicates
        case .orphans: orphans
        case .missing: missing
        case .largest: largest
        }
    }

    // MARK: - Sections

    private var filters: some View {
        let rows = model.filtered
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                chip(model.folderFilter.map { String(localized: "Folder: \($0)") } ?? String(localized: "Folder: All"), active: model.folderFilter != nil) {
                    Button("All Folders") { model.folderFilter = nil }
                    Divider()
                    ForEach(model.topFolders, id: \.self) { folder in Button(folder) { model.folderFilter = folder } }
                }
                chip(model.olderThanDays.map { String(localized: "Older than \($0) days") } ?? String(localized: "Any age"), active: model.olderThanDays != nil) {
                    Button("Any age") { model.olderThanDays = nil }
                    ForEach([30, 90, 180, 365], id: \.self) { days in Button("Older than \(days) days") { model.olderThanDays = days } }
                }
                chip(model.largerThanMB.map { String(localized: "Larger than \($0) MB") } ?? String(localized: "Any size"), active: model.largerThanMB != nil) {
                    Button("Any size") { model.largerThanMB = nil }
                    ForEach([10, 50, 100, 500], id: \.self) { size in Button("Larger than \(size) MB") { model.largerThanMB = size } }
                }
                chip(model.kindFilter?.titleString ?? String(localized: "Type: All"), active: model.kindFilter != nil) {
                    Button("All") { model.kindFilter = nil }
                    Divider()
                    ForEach(LibraryViewKind.allCases) { kind in Button(kind.title) { model.kindFilter = kind } }
                }
                Toggle("Not in Library", isOn: $model.onlyNotInLibrary)
                    .toggleStyle(.button)
                    .buttonBorderShape(.capsule)
                Spacer()
                if let openedFrom = model.openedFrom {
                    Text(verbatim: openedFrom).font(.callout).foregroundStyle(.secondary)
                }
            }
            List {
                ForEach(rows) { object in filterRow(object) }
            }
            .overlay { if rows.isEmpty { emptyText("Nothing matches these filters.") } }
            if let first = model.firstLinkedSelection {
                let notes = model.library[first.key]?.noteLinks ?? 0
                Label(notes == 1
                      ? String(localized: "Deleting breaks these links for good. \(first.name) is linked from a note in your Library.")
                      : String(localized: "Deleting breaks these links for good. \(first.name) is linked from \(notes) notes in your Library."),
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AktarColor.warning)
            }
        }
    }

    private func chip<Content: View>(_ title: String, active: Bool, @ViewBuilder content: () -> Content) -> some View {
        Menu {
            content()
        } label: {
            Text(verbatim: title)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(active ? .accentColor : nil)
        .fixedSize()
    }

    private func filterRow(_ object: BucketObject) -> some View {
        let info = model.library[object.key]
        let folder = object.key.contains("/") ? String(object.key[...object.key.lastIndex(of: "/")!]) : ""
        return Toggle(isOn: Binding(
            get: { model.selectedKeys.contains(object.key) },
            set: { isOn in
                if isOn { model.selectedKeys.insert(object.key) } else { model.selectedKeys.remove(object.key) }
            }
        )) {
            HStack(spacing: 10) {
                Image(systemName: FileKindIcon.symbolName(for: object.name))
                    .frame(width: 24)
                    .foregroundStyle(.secondary)
                Text(verbatim: object.name).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: folder).font(AktarFont.mono).foregroundStyle(.secondary).lineLimit(1)
                    .frame(width: 150, alignment: .leading)
                Text(verbatim: ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file))
                    .frame(width: 80, alignment: .trailing)
                Text(object.lastModified.map { $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "")
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .trailing)
                libraryStatus(info)
                    .frame(width: 190, alignment: .leading)
            }
        }
        .toggleStyle(.checkbox)
        .opacity(info?.starred == true ? 0.6 : 1)
    }

    private func libraryStatus(_ info: BucketCleanupModel.LibraryInfo?) -> some View {
        Group {
            if let info {
                if info.starred {
                    Text("Starred \u{00B7} kept").foregroundStyle(.secondary)
                } else if info.noteLinks > 0 {
                    Text(info.noteLinks == 1 ? String(localized: "In Library \u{00B7} link in a note") : String(localized: "In Library \u{00B7} link in \(info.noteLinks) notes"))
                        .foregroundStyle(AktarColor.warning)
                } else {
                    Text("In Library")
                }
            } else {
                Text("Not in Library").foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }

    private var duplicates: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.groups.isEmpty {
                HStack {
                    Spacer()
                    Button("Select All but Newest") { model.selectAllButNewestEverywhere() }
                }
            }
            List {
                ForEach(model.groups) { group in
                    Section {
                        ForEach(group.objects) { object in
                            objectRow(object)
                        }
                    } header: {
                        HStack {
                            Text(group.match == .identical ? "Identical" : "Same size, not checked")
                            Text(verbatim: ByteCountFormatter.string(fromByteCount: group.size, countStyle: .file))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if group.match == .sameSize {
                                if model.checking.contains(group.id) {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button("Check") { model.check(group) }
                                        .controlSize(.small)
                                }
                            }
                            Button("Select All but Newest") { model.selectAllButNewest(group) }
                                .controlSize(.small)
                        }
                    }
                }
            }
            .overlay { if model.groups.isEmpty { emptyText("No duplicates found.") } }
        }
    }

    private var orphans: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Files uploaded by other apps, by other devices without History Sync, or before you installed Aktar show here too. Check before deleting.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List(model.orphans) { object in
                objectRow(object)
            }
            .overlay { if model.orphans.isEmpty { emptyText("Every file is in your history.") } }
        }
    }

    private var missing: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(model.missing, id: \.id) { record in
                Toggle(isOn: Binding(
                    get: { model.selectedMissing.contains(record.id) },
                    set: { isOn in
                        if isOn { model.selectedMissing.insert(record.id) } else { model.selectedMissing.remove(record.id) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: record.filename)
                        Text(verbatim: record.objectKey)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .overlay { if model.missing.isEmpty { emptyText("Every record\u{2019}s file is in the bucket.") } }
        }
    }

    private var largest: some View {
        List(model.largest) { object in
            objectRow(object)
        }
        .overlay { if model.largest.isEmpty { emptyText("The bucket is empty.") } }
    }

    private func objectRow(_ object: BucketObject) -> some View {
        Toggle(isOn: Binding(
            get: { model.selectedKeys.contains(object.key) },
            set: { isOn in
                if isOn { model.selectedKeys.insert(object.key) } else { model.selectedKeys.remove(object.key) }
            }
        )) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: object.key)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: object.size, countStyle: .file))
                        if let date = object.lastModified {
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let name = model.usedKeys[object.key] {
                            Label {
                                Text("In history as \(name)")
                            } icon: {
                                Image(systemName: "clock.arrow.circlepath")
                            }
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .toggleStyle(.checkbox)
    }

    private func emptyText(_ text: LocalizedStringKey) -> some View {
        Text(text).foregroundStyle(.secondary)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.deleteErrors.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.deleteErrors, id: \.key) { failure in
                            Text(verbatim: "\(failure.key): \(failure.message)")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .frame(maxHeight: 60)
            }
            HStack {
                if model.section == .filters {
                    Spacer()
                    if model.isDeleting {
                        ProgressView().controlSize(.small)
                    }
                    Button("Cancel") { NSApp.keyWindow?.close() }
                        .keyboardShortcut(.cancelAction)
                    Button(model.selectedKeys.count == 1 ? String(localized: "Delete 1 File\u{2026}") : String(localized: "Delete \(model.selectedKeys.count) Files\u{2026}"), role: .destructive) {
                        isConfirmingDelete = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(model.selectedKeys.isEmpty || model.isDeleting)
                } else if model.section == .missing {
                    Spacer()
                    Button("Remove from History\u{2026}") { isConfirmingRemove = true }
                        .disabled(model.selectedMissing.isEmpty)
                } else {
                    if !model.selectedKeys.isEmpty {
                        Button("Deselect All") { model.selectedKeys = [] }
                    }
                    Spacer()
                    if model.isDeleting {
                        ProgressView().controlSize(.small)
                    }
                    Button("Delete Selected\u{2026}", role: .destructive) { isConfirmingDelete = true }
                        .disabled(model.selectedKeys.isEmpty || model.isDeleting)
                }
            }
        }
    }
}

/// The Clean Up window, one at a time; its results stay until it closes.
@MainActor
final class BucketCleanupWindowController: NSObject, NSWindowDelegate {
    static let shared = BucketCleanupWindowController()
    private var window: NSWindow?

    /// Clean Up needs a full listing and keys; Nextcloud shares and pCloud
    /// links are made per file by the service, so they're left out too.
    static func isAvailable(for destination: DestinationConfig) -> Bool {
        let capabilities = destination.capabilities
        return capabilities.keys && capabilities.list && destination.preset != .nextcloud && destination.preset != .pcloud
    }

    func show(browser: BucketBrowserModel, appState: AppState, kind: LibraryViewKind? = nil, olderThanDays: Int? = nil, openedFrom: String? = nil) {
        window?.close()
        let model = BucketCleanupModel(browser: browser, appState: appState)
        model.kindFilter = kind
        model.olderThanDays = olderThanDays
        model.openedFrom = openedFrom
        if openedFrom != nil { model.scan() }
        let view = BucketCleanupView(model: model).environment(appState)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = String(localized: "Clean Up \(browser.destination.name)")
        window.setContentSize(NSSize(width: 860, height: 640))
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}
