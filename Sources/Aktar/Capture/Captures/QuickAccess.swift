import AppKit
import Observation
import SwiftUI

/// The quick access overlay (docs/capture-editor.md, AKT-60): a card in
/// the bottom-left corner with the capture's thumbnail and its actions.
/// It stays while hovered, else hides after 6 seconds; Esc closes it.
/// Several stack, at most 4.
@MainActor
final class QuickAccessController {
    static let shared = QuickAccessController()
    static let maximum = 4
    static let hideAfter: TimeInterval = 6

    private var cards: [QuickAccessCard] = []
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .aktarCaptureUploaded, object: nil, queue: .main) { [weak self] note in
            guard let captureID = note.userInfo?["captureID"] as? UUID, let recordID = note.userInfo?["recordID"] as? UUID else { return }
            MainActor.assumeIsolated {
                for card in self?.cards ?? [] where card.model.captureID == captureID {
                    card.model.recordID = recordID
                    card.model.isUploading = false
                }
            }
        }
    }

    func show(captureID: UUID) {
        guard let capture = CaptureCenter.shared.capture(captureID) else { return }
        if let existing = cards.first(where: { $0.model.captureID == captureID }) {
            existing.restartTimer()
            return
        }
        let model = QuickAccessModel(capture: capture)
        model.recordID = CaptureCenter.shared.uploadedRecord(captureID)?.id
        let card = QuickAccessCard(model: model, controller: self)
        cards.insert(card, at: 0)
        while cards.count > Self.maximum {
            cards.removeLast().panel.orderOut(nil)
        }
        layout()
        card.panel.orderFrontRegardless()
        card.restartTimer()
    }

    func remove(_ card: QuickAccessCard) {
        card.panel.orderOut(nil)
        cards.removeAll { $0 === card }
        layout()
    }

    /// Newest at the bottom, the others above it.
    private func layout() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        var y = visible.minY + 16
        for card in cards {
            let size = card.size
            card.panel.setFrame(CGRect(x: visible.minX + 16, y: y, width: size.width, height: size.height), display: true, animate: card.panel.isVisible)
            y += size.height + 10
        }
    }
}

@MainActor
@Observable
final class QuickAccessModel {
    let captureID: UUID
    let fileURL: URL
    let thumbnail: NSImage?
    var recordID: UUID?
    var isUploading = false
    /// A screen recording: dragged out as the MP4; Edit opens the trim
    /// editor, More has Convert to GIF, no Pin.
    let isRecording: Bool

    init(capture: CapturesFolder.Capture) {
        captureID = capture.id
        isRecording = capture.isRecording
        fileURL = capture.isRecording ? capture.outputURL : capture.currentImageURL
        thumbnail = CaptureImageIO.thumbnail(capture.currentImageURL, maxPixels: 480).map { NSImage(cgImage: $0, size: .zero) }
    }
}

@MainActor
final class QuickAccessCard {
    let model: QuickAccessModel
    let panel: QuickAccessPanel
    let size = CGSize(width: 260, height: 210)
    private weak var controller: QuickAccessController?
    private var hideTask: Task<Void, Never>?
    private(set) var isHovered = false

    init(model: QuickAccessModel, controller: QuickAccessController) {
        self.model = model
        self.controller = controller
        panel = QuickAccessPanel(contentRect: CGRect(origin: .zero, size: size))
        let view = QuickAccessView(model: model, card: self)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(origin: .zero, size: size)
        panel.contentView = hosting
        panel.onEscape = { [weak self] in self?.close() }
    }

    func setHovered(_ hovered: Bool) {
        isHovered = hovered
        if hovered {
            hideTask?.cancel()
            panel.makeKey()
        } else {
            restartTimer()
        }
    }

    func restartTimer() {
        hideTask?.cancel()
        guard !isHovered else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(QuickAccessController.hideAfter))
            guard !Task.isCancelled, let self, !self.isHovered else { return }
            self.close()
        }
    }

    func close() {
        hideTask?.cancel()
        controller?.remove(self)
    }

    // MARK: - Actions

    func upload() {
        model.isUploading = true
        CaptureCenter.shared.upload(model.captureID)
    }

    func copyLink() {
        guard let id = model.recordID, let appState = CaptureCenter.shared.appState,
              let record = appState.repository.record(id: id) else { return }
        ClipboardService.copy(appState.uploadManager.copyText(for: record))
    }

    func copy() { CaptureCenter.shared.copy(model.captureID) }

    func edit() {
        CaptureCenter.shared.edit(model.captureID)
        close()
    }

    func pin() {
        CaptureCenter.shared.pin(model.captureID)
        close()
    }

    func save() { CaptureCenter.shared.saveAs(model.captureID) }

    func convertToGIF() {
        CaptureCenter.shared.convertToGIF(model.captureID)
        close()
    }
}

final class QuickAccessPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(contentRect: CGRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}

private struct QuickAccessView: View {
    let model: QuickAccessModel
    let card: QuickAccessCard

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumbnail = model.thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "photo")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: 130)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                // Dragged out as the PNG (or MP4) file.
                .onDrag { NSItemProvider(contentsOf: model.fileURL) ?? NSItemProvider() }
                .overlay(alignment: .bottomLeading) {
                    if model.isRecording {
                        Image(systemName: "video.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(5)
                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                            .padding(6)
                    }
                }
                .help(model.isRecording ? "Drag the recording into another app" : "Drag the image into another app")

                Button { card.close() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .padding(4)
                .help("Close")
            }
            HStack(spacing: 6) {
                if model.recordID != nil {
                    Button("Copy Link") { card.copyLink() }
                } else {
                    Button(model.isUploading ? LocalizedStringKey("Uploading\u{2026}") : LocalizedStringKey("Upload")) { card.upload() }
                        .disabled(model.isUploading)
                }
                Button("Copy") { card.copy() }
                Spacer(minLength: 0)
                if model.isRecording {
                    Button { card.edit() } label: { Image(systemName: "timeline.selection") }
                        .help("Edit")
                    Menu {
                        Button("Convert to GIF") { card.convertToGIF() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
                } else {
                    Button { card.edit() } label: { Image(systemName: "pencil.tip.crop.circle") }
                        .help("Edit")
                    Button { card.pin() } label: { Image(systemName: "pin") }
                        .help("Pin")
                }
                Button { card.save() } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Save\u{2026}")
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(width: card.size.width, height: card.size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onHover { card.setHovered($0) }
    }
}
