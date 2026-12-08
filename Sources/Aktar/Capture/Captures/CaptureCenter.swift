import AppKit
import Observation
import UniformTypeIdentifiers

extension Notification.Name {
    /// A capture's upload is in history; `userInfo` has `captureID` and
    /// `recordID` (UUIDs).
    static let aktarCaptureUploaded = Notification.Name("aktarCaptureUploaded")
}

/// What can be done with a capture in the captures folder, from the
/// overlay's toolbar, the quick access card, a pin, Recent Captures and
/// the editor (docs/capture-editor.md). Also runs "Keep captures for".
@MainActor
@Observable
final class CaptureCenter {
    static let shared = CaptureCenter()

    @ObservationIgnored weak var appState: AppState?
    let folder = CapturesFolder.standard
    /// The last 20, newest first, for Recent Captures.
    private(set) var recent: [CapturesFolder.Capture] = []
    @ObservationIgnored private var sweeping = false

    /// At launch: the retention sweep now and once a day.
    func start(appState: AppState) {
        self.appState = appState
        refresh()
        guard !sweeping else { return }
        sweeping = true
        Task { [weak self] in
            while let self {
                self.sweep()
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
    }

    func refresh() {
        recent = folder.recent(limit: 20)
    }

    /// "Keep captures for": older captures go, except ones behind a
    /// starred record.
    func sweep() {
        let starred = appState?.repository.starredCaptureIDs() ?? []
        folder.purge(days: CaptureSettings.retentionDays, starred: starred)
        refresh()
    }

    // MARK: - Adding

    /// Saves a new capture (PNG, with its scale as DPI) and returns it.
    func add(_ image: CGImage, scale: Double) -> CapturesFolder.Capture? {
        guard let png = CaptureImageIO.data(image, scale: scale) else { return nil }
        let capture = try? folder.add(png: png)
        refresh()
        return capture
    }

    /// An image file opened in the editor gets a capture of its own.
    func add(fileAt url: URL) -> CapturesFolder.Capture? {
        guard let image = CaptureImageIO.load(url), let normalized = CaptureImageIO.normalized(image) else { return nil }
        return add(normalized, scale: CaptureImageIO.scale(of: url))
    }

    func capture(_ id: UUID) -> CapturesFolder.Capture? { folder.capture(id) }

    /// What the capture looks like now (its last export, else the original).
    func currentImage(_ id: UUID) -> CGImage? {
        guard let capture = folder.capture(id) else { return nil }
        return CaptureImageIO.load(capture.currentImageURL)
    }

    /// Pixels per point of the capture (2 for a Retina one).
    func scale(_ id: UUID) -> Double {
        guard let capture = folder.capture(id) else { return 1 }
        return CaptureImageIO.scale(of: capture.originalURL)
    }

    /// The newest record made from the capture, if it was uploaded.
    func uploadedRecord(_ id: UUID) -> UploadRecord? {
        appState?.repository.records(captureID: id).first
    }

    // MARK: - Actions

    /// Uploads the capture as it looks now, named like every capture.
    /// `checked`: reviewed after the sensitive info check, not asked again.
    func upload(_ id: UUID, paste: PasteRequest? = nil, checked: Bool = false) {
        guard let appState, let capture = folder.capture(id) else { return }
        guard var input = Self.uploadInput(from: capture.currentImageURL, captureID: id, date: capture.createdAt) else { return }
        input.skipsSensitiveCheck = checked
        let canPaste = paste != nil && PasteService.ensurePermission()
        appState.uploadManager.upload([input], paste: canPaste ? paste : nil)
    }

    /// A temporary copy (deleted after the upload), so editing the capture
    /// again can't change the file on its way up.
    static func uploadInput(from source: URL, captureID: UUID?, date: Date) -> UploadInput? {
        let filename = CaptureImageFiles.filename(for: date)
        guard let folder = try? TempFiles.newFolder(in: TempFiles.clipboard) else { return nil }
        let url = folder.appendingPathComponent(filename)
        do {
            try FileManager.default.copyItem(at: source, to: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        var input = UploadInput(fileURL: url, originalFilename: filename, source: .capture)
        input.captureID = captureID
        return input
    }

    func copy(_ id: UUID) {
        guard let image = currentImage(id) else { return }
        Self.copy(image)
    }

    static func copy(_ image: CGImage) {
        guard let png = CaptureImageIO.data(image) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    func saveAs(_ id: UUID) {
        guard let capture = folder.capture(id), let image = currentImage(id) else { return }
        Self.saveAs(image, suggestedName: CaptureImageFiles.filename(for: capture.createdAt, fileExtension: "png"))
    }

    /// Save As with a PNG / JPEG choice.
    static func saveAs(_ image: CGImage, suggestedName: String) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        let format = NSPopUpButton(frame: .zero, pullsDown: false)
        format.addItems(withTitles: ["PNG", "JPEG"])
        let label = NSTextField(labelWithString: String(localized: "Format:"))
        let accessory = NSStackView(views: [label, format])
        accessory.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        panel.accessoryView = accessory
        let handler = FormatHandler(panel: panel)
        format.target = handler
        format.action = #selector(FormatHandler.changed(_:))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let type: UTType = format.indexOfSelectedItem == 1 ? .jpeg : .png
        do {
            try CaptureImageIO.write(image, to: url, type: type)
        } catch {
            NSAlert(error: error).runModal()
        }
        _ = handler
    }

    @MainActor
    private final class FormatHandler: NSObject {
        weak var panel: NSSavePanel?
        init(panel: NSSavePanel) { self.panel = panel }

        @objc func changed(_ sender: NSPopUpButton) {
            guard let panel else { return }
            let type: UTType = sender.indexOfSelectedItem == 1 ? .jpeg : .png
            panel.allowedContentTypes = [type]
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = base + "." + (type == .jpeg ? "jpg" : "png")
        }
    }

    /// `frame`: where it was on screen (Cocoa coordinates), else centred.
    func pin(_ id: UUID, at frame: CGRect? = nil) {
        guard let capture = folder.capture(id), let image = currentImage(id) else { return }
        PinWindowController.show(image: image, captureID: capture.id, scale: scale(id), at: frame)
    }

    /// Opens the editor; with `record`, saving replaces that upload.
    /// `sensitiveReviewed`: opened from the sensitive info sheet, so its
    /// Upload isn't checked again.
    func edit(_ id: UUID, replacing record: UploadRecord? = nil, sensitiveReviewed: Bool = false) {
        guard let appState else { return }
        EditorWindowController.open(captureID: id, replacing: record, sensitiveReviewed: sensitiveReviewed, appState: appState)
    }

    /// Edit Again in the Library: the record's capture in the editor,
    /// saving replaces the file at the same key.
    func canEditAgain(_ record: UploadRecord) -> Bool {
        guard let id = record.captureId.flatMap(UUID.init(uuidString:)) else { return false }
        return folder.exists(id)
    }

    func editAgain(_ record: UploadRecord) {
        guard let id = record.captureId.flatMap(UUID.init(uuidString:)), folder.exists(id) else { return }
        edit(id, replacing: record)
    }

    /// Runs what "After a capture" says (and what Enter does in the
    /// overlay's toolbar).
    func runDefaultAction(_ id: UUID, paste: PasteRequest?, frame: CGRect?) {
        switch CaptureSettings.afterCapture {
        case .upload:
            upload(id, paste: paste)
        case .quickAccess:
            QuickAccessController.shared.show(captureID: id)
        case .editor:
            edit(id)
        }
    }
}
