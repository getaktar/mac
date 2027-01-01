import AppKit
import SwiftUI

/// What the Trash view shows (docs/trash.md, "Restoring"): per destination
/// with Trash on, what's under its `.aktar-trash/`.
@MainActor
@Observable
final class TrashModel {
    struct Item: Identifiable, Hashable {
        let destinationID: UUID
        let entry: Trash.Entry
        let size: Int64
        /// When its record went to the Trash, if the history has it.
        var deletedAt: Date?
        var id: String { destinationID.uuidString + "|" + entry.trashKey }

        static func == (lhs: Item, rhs: Item) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    struct Group: Identifiable {
        let destination: DestinationConfig
        var items: [Item]
        /// Every key under its trash, pages included (Empty Trash).
        var allKeys: [String]
        var error: String?
        var id: UUID { destination.id }
    }

    private(set) var groups: [Group] = []
    private(set) var isLoading = false
    /// Listed at least once: until then there's nothing to say about it.
    private(set) var hasLoaded = false
    var selection: Set<String> = []
    var busy = false
    var error: String?

    var selectedItems: [Item] {
        groups.flatMap(\.items).filter { selection.contains($0.id) }
    }

    func load(_ appState: AppState) async {
        isLoading = true
        defer { isLoading = false }
        let destinations = appState.destinationStore.destinations.filter { $0.usesTrash && $0.capabilities.list }
        // All at once: one slow or unreachable destination doesn't hold up
        // the others' listings.
        let loaded = await withTaskGroup(of: (Int, Group).self) { tasks in
            for (index, destination) in destinations.enumerated() {
                tasks.addTask { (index, await Self.list(destination, appState: appState)) }
            }
            var listed: [(Int, Group)] = []
            for await group in tasks { listed.append(group) }
            return listed
        }
        // Another page was picked meanwhile: what was known stays.
        guard !Task.isCancelled else { return }
        groups = loaded.sorted { $0.0 < $1.0 }.map(\.1)
        hasLoaded = true
        let ids = Set(groups.flatMap(\.items).map(\.id))
        selection = selection.filter(ids.contains)
    }

    private static func list(_ destination: DestinationConfig, appState: AppState) async -> Group {
        do {
            let objects = try await appState.uploadManager.listTrash(destination)
            var trashedAt: [String: Date] = [:]
            var galleries: Set<String> = []
            for record in appState.uploadManager.trashedUploads(on: destination) {
                if let gallery = record.ownGallery { galleries.insert(gallery.pageKey) }
                if let key = record.trashKey, let date = record.trashedAt { trashedAt[key] = date }
            }
            let items = Trash.listed(objects, galleries: galleries).map {
                Item(destinationID: destination.id, entry: $0.entry, size: $0.size, deletedAt: trashedAt[$0.entry.trashKey])
            }
            return Group(destination: destination, items: items, allKeys: objects.map(\.key))
        } catch {
            return Group(destination: destination, items: [], allKeys: [], error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    /// Restore, asking first for each one whose key is taken.
    func restore(_ items: [Item], appState: AppState) async {
        busy = true
        defer { busy = false }
        error = nil
        await appState.uploadManager.galleries.together {
            for item in items {
                guard let destination = appState.destinationStore.destinations.first(where: { $0.id == item.destinationID }) else { continue }
                do {
                    let target = try await appState.uploadManager.restoreTarget(item.entry, destination: destination)
                    if target.renamed {
                        let newName = String(target.key.split(separator: "/").last ?? "")
                        let alert = NSAlert()
                        alert.messageText = String(localized: "A file named \(item.entry.name) is already there. Restore it as \(newName)?")
                        alert.informativeText = String(localized: "Its link changes to the new name.")
                        alert.addButton(withTitle: String(localized: "Restore"))
                        alert.addButton(withTitle: String(localized: "Cancel"))
                        guard alert.runModal() == .alertFirstButtonReturn else { continue }
                    }
                    try await appState.uploadManager.restoreFromTrash(item.entry, to: target.key, destination: destination)
                } catch {
                    self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    break
                }
            }
        }
        await load(appState)
    }

    /// Delete for Good: the items and the pages that went with them.
    func deleteForGood(_ items: [Item], appState: AppState) async {
        guard confirm(count: items.count) else { return }
        busy = true
        defer { busy = false }
        error = nil
        for group in groups {
            let chosen = Set(items.filter { $0.destinationID == group.id }.map(\.entry.trashKey))
            guard !chosen.isEmpty else { continue }
            let keys = group.allKeys.filter { key in chosen.contains(key) || chosen.contains { Trash.isCompanion(key, of: $0) } }
            do {
                try await appState.uploadManager.deleteFromTrash(keys, destination: group.destination)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        await load(appState)
    }

    /// Empty Trash: everything under one destination's `.aktar-trash/`.
    func empty(_ group: Group, appState: AppState) async {
        guard confirm(count: group.items.count) else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await appState.uploadManager.deleteFromTrash(group.allKeys, destination: group.destination)
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        await load(appState)
    }

    private func confirm(count: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = count == 1
            ? String(localized: "Delete 1 file for good?")
            : String(localized: "Delete \(count) files for good?")
        alert.informativeText = String(localized: "This can't be undone.")
        alert.addButton(withTitle: String(localized: "Delete for Good"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        return alert.runModal() == .alertFirstButtonReturn
    }
}

struct TrashListView: View {
    @Bindable var model: TrashModel
    @Environment(AppState.self) private var appState

    var body: some View {
        Group {
            // A destination with nothing in its trash has nothing to list.
            let groups = model.groups.filter { !$0.items.isEmpty || $0.error != nil }
            if groups.isEmpty, !model.hasLoaded {
                ProgressView("Loading\u{2026}")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if groups.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text("The trash is empty").font(.headline)
                    Text("Deleted files stay here for 30 days. Restoring one brings back its link.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $model.selection) {
                    ForEach(groups) { group in
                        Section {
                            if let error = group.error {
                                Text(error).font(.caption).foregroundStyle(.red)
                            }
                            ForEach(group.items) { item in
                                TrashRow(item: item)
                                    .tag(item.id)
                                    .contextMenu {
                                        let targets = model.selection.contains(item.id) ? model.selectedItems : [item]
                                        Button("Restore") { Task { await model.restore(targets, appState: appState) } }
                                        Button("Delete for Good\u{2026}", role: .destructive) { Task { await model.deleteForGood(targets, appState: appState) } }
                                    }
                            }
                        } header: {
                            HStack {
                                Text(verbatim: group.destination.name)
                                Spacer()
                                if !group.allKeys.isEmpty {
                                    Button("Empty Trash\u{2026}") { Task { await model.empty(group, appState: appState) } }
                                        .buttonStyle(.link)
                                        .font(.caption)
                                        .disabled(model.busy)
                                }
                            }
                        }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            LibraryListFooter {
                if model.isLoading, model.hasLoaded { ProgressView().controlSize(.mini) }
                Spacer()
                Button("Reload", systemImage: "arrow.clockwise") { Task { await model.load(appState) } }
                    .labelStyle(.iconOnly)
                    .help("Reload")
                    .disabled(model.isLoading)
            }
        }
        .task { await model.load(appState) }
    }
}

private struct TrashRow: View {
    let item: TrashModel.Item

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: item.entry.name).lineLimit(1).truncationMode(.middle)
            Text(verbatim: [
                item.entry.folder.isEmpty ? "/" : item.entry.folder,
                ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file),
            ].joined(separator: " \u{00B7} "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            // As docs/trash.md lists it, so the list says when each goes for good.
            let days = Trash.daysLeft(deletedOn: item.entry.deletedOn)
            Text(days == 1 ? String(localized: "Deleted for good in 1 day") : String(localized: "Deleted for good in \(days) days"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct TrashDetailView: View {
    @Bindable var model: TrashModel
    @Environment(AppState.self) private var appState

    var body: some View {
        let items = model.selectedItems
        VStack(alignment: .leading, spacing: 16) {
            if items.isEmpty {
                Text("Select a file to restore it")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if items.count == 1, let item = items.first {
                    Text(verbatim: item.entry.name).font(.title3.bold())
                    VStack(alignment: .leading, spacing: 8) {
                        DetailRow(label: "Folder", value: item.entry.folder.isEmpty ? "/" : item.entry.folder)
                        DetailRow(label: "Deleted", value: Trash.deletedDate(deletedOn: item.entry.deletedOn, deletedAt: item.deletedAt))
                        DetailRow(label: "File size", value: ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    }
                    let days = Trash.daysLeft(deletedOn: item.entry.deletedOn)
                    Text(days == 1 ? String(localized: "Deleted for good in 1 day") : String(localized: "Deleted for good in \(days) days"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(items.count) files selected").font(.title3.bold())
                }
                HStack {
                    Button("Restore") { Task { await model.restore(items, appState: appState) } }
                        .keyboardShortcut(.defaultAction)
                    Button("Delete for Good\u{2026}", role: .destructive) { Task { await model.deleteForGood(items, appState: appState) } }
                }
                .disabled(model.busy)
                if let error = model.error {
                    Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
    }
}

/// The delete confirmation's message: the trash keeps the file (docs/trash.md),
/// but not one with a download limit.
enum DeleteCopy {
    /// For bucket keys: a key under `aktar-limited/` is deleted for good,
    /// never trashed (docs/aktar-edge.md, E2).
    static func message(keys: [String], trash: Bool) -> String {
        message(count: keys.count, trash: trash, limited: keys.filter(EdgeLimits.isLimited).count)
    }

    /// `limited`: how many of the `count` files have a download limit.
    /// Those never go to the trash, they're deleted for good
    /// (docs/aktar-edge.md, E2), and the message says so.
    static func message(count: Int, trash: Bool, limited: Int = 0) -> String {
        if trash, limited > 0 {
            if limited < count {
                return String(localized: "Files with a download limit are deleted for good and their links stop working. The others go to the trash in your bucket; for 30 days you can restore them from the Library\u{2019}s Trash.")
            }
            return count > 1
                ? String(localized: "These files have a download limit, so they don\u{2019}t go to the trash: they\u{2019}re deleted for good and their links stop working. This can\u{2019}t be undone.")
                : String(localized: "This file has a download limit, so it doesn\u{2019}t go to the trash: it\u{2019}s deleted for good and its link stops working. This can\u{2019}t be undone.")
        }
        if trash {
            return count > 1
                ? String(localized: "The files go to the trash in your bucket. For 30 days you can restore them from the Library's Trash, with the same links.")
                : String(localized: "The file goes to the trash in your bucket. For 30 days you can restore it from the Library's Trash, with the same link.")
        }
        return count > 1
            ? String(localized: "The remote files will be removed and their links may stop working. This can\u{2019}t be undone.")
            : String(localized: "The remote file will be removed and its link may stop working. This can\u{2019}t be undone.")
    }
}
