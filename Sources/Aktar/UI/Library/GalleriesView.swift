import AppKit
import SwiftUI

/// Library > Galleries (docs/library.md, 3.4): pages made with Share as
/// Gallery from existing uploads.
struct GalleriesView: View {
    @Binding var selection: UUID?
    /// Select Uploads: History with them selected.
    let selectUploads: ([UUID]) -> Void

    @Environment(AppState.self) private var appState

    var body: some View {
        let galleries = appState.repository.library.galleries()
        if galleries.isEmpty {
            Text("Galleries you share from your uploads appear here.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(galleries, id: \.id, selection: $selection) { gallery in
                GalleryRow(gallery: gallery)
                    .modifier(GalleryActions(gallery: gallery, selectUploads: selectUploads))
            }
            .environment(\.defaultMinListRowHeight, 48)
            // The newest one's details rather than an empty pane, also when
            // the one shown is deleted.
            .onChange(of: galleries.map(\.id), initial: true) { _, ids in
                if selection.map(ids.contains) != true { selection = ids.first }
            }
        }
    }
}

private struct GalleryRow: View {
    let gallery: LibraryGallery
    @Environment(AppState.self) private var appState

    var body: some View {
        let first = gallery.members.first.flatMap { appState.repository.record(id: $0) }
        HStack(spacing: 10) {
            ZStack {
                Color.secondary.opacity(0.08)
                if let first {
                    StoredThumbnail(id: first.id, size: .small) { phase in
                        switch phase {
                        case .image(let image): image.resizable().aspectRatio(contentMode: .fit)
                        case .loading: Color.clear
                        case .none: galleryIcon
                        }
                    }
                } else {
                    galleryIcon
                }
            }
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: gallery.title).lineLimit(1).truncationMode(.middle)
                GalleryStatusLine(gallery: gallery)
                    .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }

    private var galleryIcon: some View {
        Image(systemName: "square.grid.2x2").foregroundStyle(.secondary)
    }
}

/// "Backblaze · Dec 7, 14:02", when it's deleted and whether it's closed.
private struct GalleryStatusLine: View {
    let gallery: LibraryGallery
    @Environment(AppState.self) private var appState

    var body: some View {
        let host = appState.destinationStore.destinations.first { $0.id == gallery.destinationID }?.name ?? ""
        HStack(spacing: 6) {
            Text("\(host) \u{00B7} \(gallery.createdAt.formatted(date: .abbreviated, time: .shortened))").lineLimit(1)
            if let expires = gallery.expiresAt {
                Label(UploadExpiry.deletionLabel(for: expires), systemImage: "timer").foregroundStyle(.orange).lineLimit(1)
            }
            if gallery.closed == true {
                Label("Closed", systemImage: "lock").lineLimit(1)
            }
        }
        .foregroundStyle(.secondary)
    }
}

/// One gallery: its files and what can be done with its page.
struct GalleryDetailView: View {
    let gallery: LibraryGallery
    let selectUploads: ([UUID]) -> Void
    let zoom: (UploadRecord) -> Void

    @Environment(AppState.self) private var appState

    var body: some View {
        let records = appState.repository.records(ids: gallery.members)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: gallery.title).font(.title3.bold()).textSelection(.enabled)
                    GalleryStatusLine(gallery: gallery).font(.callout)
                }
                GalleryButtons(gallery: gallery, selectUploads: selectUploads)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 180), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    ForEach(records, id: \.id) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Color.clear
                                .aspectRatio(4 / 3, contentMode: .fit)
                                .overlay { LibraryFillThumbnail(record: record, side: 180) }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
                            Text(verbatim: record.localFilename).font(.caption).lineLimit(1).truncationMode(.middle)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { zoom(record) }
                        .help(record.localFilename)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }
}

/// The page's actions as buttons, the rest in a menu.
private struct GalleryButtons: View {
    let gallery: LibraryGallery
    let selectUploads: ([UUID]) -> Void
    @Environment(AppState.self) private var appState
    @State private var deleting = false
    @State private var error: String?

    var body: some View {
        let perform = GalleryPerformer(gallery: gallery, appState: appState, selectUploads: selectUploads, fail: { error = $0 })
        FlowLayout(spacing: 8) {
            Button("Copy Link", systemImage: "doc.on.doc", action: perform.copyLink)
                .buttonStyle(.borderedProminent)
            Button("Open in Browser", action: perform.open)
            Button("Edit Gallery\u{2026}", action: perform.edit)
            Menu {
                OnOpenMenu { GalleryMenuItems(perform: perform, delete: { deleting = true }) }
            } label: {
                Text("More")
            }
            .fixedSize()
        }
        .galleryAlerts(gallery, deleting: $deleting, error: $error)
    }
}

/// A row's menu, with the alerts it opens.
private struct GalleryActions: ViewModifier {
    let gallery: LibraryGallery
    let selectUploads: ([UUID]) -> Void
    @Environment(AppState.self) private var appState
    @State private var deleting = false
    @State private var error: String?

    func body(content: Content) -> some View {
        content
            .contextMenu {
                GalleryMenuItems(
                    perform: GalleryPerformer(gallery: gallery, appState: appState, selectUploads: selectUploads, fail: { error = $0 }),
                    delete: { deleting = true }
                )
            }
            .galleryAlerts(gallery, deleting: $deleting, error: $error)
    }
}

@MainActor
private struct GalleryPerformer {
    let gallery: LibraryGallery
    let appState: AppState
    let selectUploads: ([UUID]) -> Void
    let fail: (String) -> Void

    func copyLink() {
        Task { if let url = await appState.uploadManager.galleryLink(gallery) { ClipboardService.copy(url.absoluteString) } }
    }

    func open() {
        Task { if let url = await appState.uploadManager.galleryLink(gallery) { NSWorkspace.shared.open(url) } }
    }

    func showQRCode() {
        Task {
            if let url = await appState.uploadManager.galleryLink(gallery) {
                QRCodeWindowController.shared.show(link: url, filename: gallery.title)
            }
        }
    }

    func toggleClosed() {
        Task {
            do { try await appState.uploadManager.setGalleryClosed(gallery, closed: gallery.closed != true) } catch { fail(BulkReport.shortReason(error)) }
        }
    }

    func edit() {
        EditGalleryWindowController.shared.show(appState.uploadManager.galleryEditTarget(for: gallery), appState: appState)
    }

    func select() { selectUploads(gallery.members) }
}

private struct GalleryMenuItems: View {
    let perform: GalleryPerformer
    let delete: () -> Void

    var body: some View {
        Button("Copy Link", action: perform.copyLink)
        Button("Open in Browser", action: perform.open)
        Button("Show QR Code", action: perform.showQRCode)
        Divider()
        Button(perform.gallery.closed == true ? LocalizedStringKey("Reopen Link") : LocalizedStringKey("Close Link"), action: perform.toggleClosed)
        Button("Edit Gallery\u{2026}", action: perform.edit)
        Button("Select Uploads", action: perform.select)
        Divider()
        Button("Delete Page\u{2026}", role: .destructive, action: delete)
    }
}

private extension View {
    func galleryAlerts(_ gallery: LibraryGallery, deleting: Binding<Bool>, error: Binding<String?>) -> some View {
        modifier(GalleryAlerts(gallery: gallery, deleting: deleting, error: error))
    }
}

private struct GalleryAlerts: ViewModifier {
    let gallery: LibraryGallery
    @Binding var deleting: Bool
    @Binding var error: String?
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content
            .alert("Delete this gallery page?", isPresented: $deleting) {
                Button("Cancel", role: .cancel) {}
                Button("Delete Page", role: .destructive) {
                    Task {
                        do { try await appState.uploadManager.deleteGalleryPage(gallery) } catch { self.error = BulkReport.shortReason(error) }
                    }
                }
            } message: {
                Text("Its link stops working. The files stay.")
            }
            .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") {}
            } message: {
                Text(error ?? "")
            }
    }
}
