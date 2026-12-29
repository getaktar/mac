import AppKit
import SwiftUI

/// Library > Galleries (docs/library.md, 3.4): pages made with Share as
/// Gallery from existing uploads.
struct GalleriesView: View {
    /// Select Uploads: History with them selected.
    let selectUploads: ([UUID]) -> Void

    @Environment(AppState.self) private var appState
    @State private var deleting: LibraryGallery?
    @State private var error: String?

    var body: some View {
        let galleries = appState.repository.library.galleries()
        Group {
            if galleries.isEmpty {
                Text("Galleries you share from your uploads appear here.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(galleries, id: \.id) { gallery in
                    row(gallery)
                        .contextMenu { menu(gallery) }
                }
                .environment(\.defaultMinListRowHeight, 48)
            }
        }
        .navigationTitle("Galleries")
        .alert("Delete this gallery page?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { gallery in
            Button("Cancel", role: .cancel) {}
            Button("Delete Page", role: .destructive) {
                Task {
                    do { try await appState.uploadManager.deleteGalleryPage(gallery) } catch { self.error = BulkReport.shortReason(error) }
                }
            }
        } message: { _ in
            Text("Its link stops working. The files stay.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") {}
        } message: {
            Text(error ?? "")
        }
    }

    private func row(_ gallery: LibraryGallery) -> some View {
        let first = gallery.members.first.flatMap { appState.repository.record(id: $0) }
        let host = appState.destinationStore.destinations.first { $0.id == gallery.destinationID }?.name ?? ""
        return HStack(spacing: 10) {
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
                HStack(spacing: 6) {
                    Text("\(host) \u{00B7} \(gallery.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    if let expires = gallery.expiresAt {
                        Label(UploadExpiry.deletionLabel(for: expires), systemImage: "timer").foregroundStyle(.orange)
                    }
                    if gallery.closed == true {
                        Label("Closed", systemImage: "lock").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var galleryIcon: some View {
        Image(systemName: "square.grid.2x2").foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func menu(_ gallery: LibraryGallery) -> some View {
        Button("Copy Link") {
            Task { if let url = await appState.uploadManager.galleryLink(gallery) { ClipboardService.copy(url.absoluteString) } }
        }
        Button("Open in Browser") {
            Task { if let url = await appState.uploadManager.galleryLink(gallery) { NSWorkspace.shared.open(url) } }
        }
        Button("Show QR Code") {
            Task {
                if let url = await appState.uploadManager.galleryLink(gallery) {
                    QRCodeWindowController.shared.show(link: url, filename: gallery.title)
                }
            }
        }
        Divider()
        Button(gallery.closed == true ? LocalizedStringKey("Reopen Link") : LocalizedStringKey("Close Link")) {
            Task {
                do { try await appState.uploadManager.setGalleryClosed(gallery, closed: gallery.closed != true) } catch { self.error = BulkReport.shortReason(error) }
            }
        }
        Button("Edit Gallery\u{2026}") {
            EditGalleryWindowController.shared.show(appState.uploadManager.galleryEditTarget(for: gallery), appState: appState)
        }
        Button("Select Uploads") { selectUploads(gallery.members) }
        Divider()
        Button("Delete Page\u{2026}", role: .destructive) { deleting = gallery }
    }
}
