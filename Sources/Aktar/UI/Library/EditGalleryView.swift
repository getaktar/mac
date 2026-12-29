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
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit Gallery").font(.title2.weight(.bold))
                Text("The first file is the gallery\u{2019}s cover: the picture link previews show.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 8)
            Text("\(members.count) items \u{00B7} drag to reorder")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 120), spacing: 10)], spacing: 10) {
                    ForEach(Array(members.enumerated()), id: \.element) { index, id in
                        tile(id, number: index + 1)
                    }
                    Button { isAdding = true } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "plus").font(.title3)
                            Text("Add")
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 104, height: 104)
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4])).foregroundStyle(.tertiary))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(members.count >= BulkAction.maxGalleryItems)
                }
                .padding(20)
            }
            HStack(spacing: 8) {
                Button { move(-1) } label: { Image(systemName: "arrow.left") }
                    .help("Move Up")
                    .disabled(selection == nil || selection == members.first)
                Button { move(1) } label: { Image(systemName: "arrow.right") }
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
                    .buttonStyle(.borderedProminent)
                    .tint(AktarColor.signal)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || members == target.members)
            }
            .controlSize(.large)
            .padding()
        }
        .frame(width: 640, height: 560)
        .background(SettingsColor.page)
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

    /// A numbered thumbnail; click selects, drag onto another moves it there.
    private func tile(_ id: UUID, number: Int) -> some View {
        GalleryThumbnail(id: id, side: 104)
            .overlay(alignment: .topLeading) {
                Text(verbatim: "\(number)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(.black.opacity(0.6)))
                    .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                if number == 1 {
                    Text("Cover")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.black.opacity(0.6)))
                        .padding(6)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AktarColor.signal, lineWidth: selection == id ? 3 : 0))
            .help(appState.repository.record(id: id)?.localFilename ?? "")
            .onTapGesture { selection = id }
            .draggable(id.uuidString)
            .dropDestination(for: String.self) { dropped, _ in
                guard let raw = dropped.first, let moving = UUID(uuidString: raw), moving != id,
                      let from = members.firstIndex(of: moving), let to = members.firstIndex(of: id) else { return false }
                members.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
                return true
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
    var side: CGFloat = 32

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.08)
            StoredThumbnail(id: id, size: ThumbnailSize(side: side, fills: side > 40)) { phase in
                switch phase {
                case .image(let image): image.resizable().aspectRatio(contentMode: side > 40 ? .fill : .fit)
                case .loading: Color.clear
                case .none: Image(systemName: "doc").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 40 ? 10 : 6))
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
                    do {
                        guard let target = try await manager.galleryEditTarget(for: record) else { return }
                        EditGalleryWindowController.shared.show(target, appState: appState)
                    } catch {
                        let alert = NSAlert()
                        alert.messageText = String(localized: "Edit Gallery")
                        alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                        alert.runModal()
                    }
                }
            }
        }
    }
}
