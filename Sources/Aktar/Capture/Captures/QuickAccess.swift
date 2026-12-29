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
    /// Nil until it's read (or made, right after the capture).
    private(set) var thumbnail: NSImage?
    private(set) var isLoading = true
    var recordID: UUID?
    var isUploading = false
    /// A screen recording: dragged out as the MP4; Edit opens the trim
    /// editor, More has Convert to GIF, no Pin.
    let isRecording: Bool

    init(capture: CapturesFolder.Capture) {
        captureID = capture.id
        isRecording = capture.isRecording
        fileURL = capture.isRecording ? capture.outputURL : capture.currentImageURL
        Task { [weak self] in
            let image = await CaptureCenter.shared.thumbnail(capture)
            self?.thumbnail = image.map { NSImage(cgImage: $0, size: .zero) }
            self?.isLoading = false
        }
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
    @State private var hovering = false

    var body: some View {
        ZStack {
            thumbnail
            if hovering {
                Color.black.opacity(0.45)
                    .allowsHitTesting(false)
                centerActions
                cornerActions
            }
        }
        .frame(width: card.size.width, height: card.size.height)
        .background(Color.black.opacity(0.85))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.14), lineWidth: 1))
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { inside in
            hovering = inside
            card.setHovered(inside)
        }
    }

    private var thumbnail: some View {
        Group {
            if let thumbnail = model.thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if model.isLoading {
                Color.clear.contentShape(Rectangle())
            } else {
                Image(systemName: model.isRecording ? "video" : "photo")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: card.size.width, height: card.size.height)
        .clipped()
        // Dragged out as the PNG (or MP4) file.
        .onDrag { NSItemProvider(contentsOf: model.fileURL) ?? NSItemProvider() }
        .overlay(alignment: .bottomLeading) {
            if model.isRecording && !hovering {
                Image(systemName: "video.fill")
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                    .padding(8)
            }
        }
        .help(model.isRecording ? "Drag the recording into another app" : "Drag the image into another app")
    }

    private var centerActions: some View {
        VStack(spacing: 8) {
            if model.recordID != nil {
                pill("Copy Link", symbol: "link", primary: true) { card.copyLink() }
            } else {
                pill(model.isUploading ? "Uploading\u{2026}" : "Upload", symbol: "arrow.up", primary: true) { card.upload() }
                    .disabled(model.isUploading)
            }
            pill("Copy", symbol: nil, primary: false) { card.copy() }
        }
    }

    private var cornerActions: some View {
        VStack {
            HStack {
                corner("xmark", help: "Close") { card.close() }
                Spacer()
                corner(model.isRecording ? "timeline.selection" : "pencil", help: "Edit") { card.edit() }
            }
            Spacer()
            HStack {
                corner("square.and.arrow.down", help: "Save\u{2026}") { card.save() }
                Spacer()
                if model.isRecording {
                    Menu {
                        Button("Convert to GIF") { card.convertToGIF() }
                    } label: {
                        cornerLabel("ellipsis")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More")
                } else {
                    corner("pin", help: "Pin") { card.pin() }
                }
            }
        }
        .padding(8)
    }

    private func pill(_ title: LocalizedStringKey, symbol: String?, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).fontWeight(.semibold) }
                Text(title).fontWeight(primary ? .semibold : .regular)
            }
            .font(.system(size: 13))
            .foregroundStyle(.white)
            .frame(width: 124, height: 30)
            .background(primary ? AktarColor.signal : Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func corner(_ symbol: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) { cornerLabel(symbol) }
            .buttonStyle(.plain)
            .help(help)
    }

    private func cornerLabel(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Color.black.opacity(0.7), in: Circle())
            .contentShape(Circle())
    }
}
