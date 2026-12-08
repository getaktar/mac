import AppKit
import SwiftUI

/// Edit Gallery... (docs/share-pages.md, part 7, "Edit a gallery"): the
/// gallery's files in order, moved, removed, added from the destination's
/// other uploads, and one set as the cover. Save writes the page again at
/// the same link.
struct EditGalleryView: View {
    let target: GalleryEditTarget
    var onDone: () -> Void

    @Environment(AppState.self) private var appState
    @State private var members: [UUID] = []
    @State private var selection: UUID?
    @State private var isAdding = false
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Edit Gallery").font(.headline)
                Text("The first file is the gallery\u{2019}s cover: the picture link previews show.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            Divider()
            List(selection: $selection) {
                ForEach(members, id: \.self) { id in
                    row(id).tag(id)
                }
                .onMove { from, to in members.move(fromOffsets: from, toOffset: to) }
            }
            .environment(\.defaultMinListRowHeight, 40)
            HStack(spacing: 8) {
                Button { move(-1) } label: { Image(systemName: "arrow.up") }
                    .help("Move Up")
                    .disabled(selection == nil || selection == members.first)
                Button { move(1) } label: { Image(systemName: "arrow.down") }
                    .help("Move Down")
                    .disabled(selection == nil || selection == members.last)
                Button("Set as Cover") {
                    if let selection { members = GalleryEdit.settingCover(members, selection) }
                }
                .disabled(selection == nil || selection == members.first)
                Button("Remove") {
                    if let selection {
                        members.removeAll { $0 == selection }
                        self.selection = nil
                    }
                }
                .disabled(selection == nil)
                Spacer()
                Button("Add Uploads\u{2026}") { isAdding = true }
                    .disabled(members.count >= BulkAction.maxGalleryItems)
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            if members.isEmpty {
                Text("A gallery without files is closed when you save: its link says it\u{2019}s no longer available.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if isSaving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { onDone() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || members == target.members)
            }
            .padding()
        }
        .frame(width: 480, height: 520)
        .onAppear { members = target.members }
        .sheet(isPresented: $isAdding) {
            AddGalleryUploadsView(
                candidates: appState.uploadManager.galleryAddCandidates(target, excluding: members),
                room: BulkAction.maxGalleryItems - members.count
            ) { picked in
                members = GalleryEdit.adding(picked, to: members, limit: BulkAction.maxGalleryItems)
            }
        }
    }

    private func row(_ id: UUID) -> some View {
        let record = appState.repository.record(id: id)
        return HStack(spacing: 10) {
            GalleryThumbnail(id: id)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: record?.localFilename ?? "").lineLimit(1).truncationMode(.middle)
                if id == members.first {
                    Text("Cover").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func move(_ offset: Int) {
        guard let selection else { return }
        members = GalleryEdit.moved(members, selection, by: offset)
    }

    private func save() {
        isSaving = true
        error = nil
        let members = members
        Task {
            defer { isSaving = false }
            do {
                try await appState.uploadManager.saveGallery(target, members: members)
                onDone()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// A file's local thumbnail, or its kind's icon.
private struct GalleryThumbnail: View {
    let id: UUID

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            if let image = ThumbnailStore.shared.image(for: id) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "doc").foregroundStyle(.secondary)
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Add Uploads...: other uploads of the gallery's destination.
private struct AddGalleryUploadsView: View {
    let candidates: [UploadRecord]
    let room: Int
    let onAdd: ([UUID]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<UUID> = []
    @State private var search = ""

    var body: some View {
        let shown = search.isEmpty ? candidates : candidates.filter { $0.localFilename.localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 10) {
            Text("Add Uploads").font(.headline)
            TextField("Search", text: $search)
            if candidates.isEmpty {
                Text("No other uploads of this destination can be added.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(shown, id: \.id) { record in
                    Toggle(isOn: Binding(
                        get: { picked.contains(record.id) },
                        set: { on in if on { picked.insert(record.id) } else { picked.remove(record.id) } }
                    )) {
                        HStack(spacing: 8) {
                            GalleryThumbnail(id: record.id)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: record.localFilename).lineLimit(1).truncationMode(.middle)
                                Text(record.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(!picked.contains(record.id) && picked.count >= room)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    onAdd(candidates.map(\.id).filter(picked.contains))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(picked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420, height: 440)
    }
}

/// The "Edit Gallery" window, from the Library. One at a time.
@MainActor
final class EditGalleryWindowController: NSObject, NSWindowDelegate {
    static let shared = EditGalleryWindowController()
    private var window: NSWindow?

    func show(_ target: GalleryEditTarget, appState: AppState) {
        window?.close()
        let view = EditGalleryView(target: target) { [weak self] in self?.window?.close() }.environment(appState)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.title = String(localized: "Edit Gallery")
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

/// Edit Gallery... for an upload whose link is a gallery.
struct EditGalleryMenuItem: View {
    let record: UploadRecord
    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.uploadManager.isEditableGallery(record) {
            Button("Edit Gallery\u{2026}") {
                let manager = appState.uploadManager
                let appState = appState
                Task {
                    if let target = await manager.galleryEditTarget(for: record) {
                        EditGalleryWindowController.shared.show(target, appState: appState)
                    }
                }
            }
        }
    }
}
