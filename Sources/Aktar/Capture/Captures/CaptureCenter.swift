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
        // Thumbnails still missing, for the next time Recent Captures opens.
        Task.detached(priority: .utility) { [folder, recent] in
            for capture in recent { autoreleasepool { folder.makeThumbnail(capture) } }
        }
    }

    /// The capture's thumbnail, made first when there's none yet.
    func thumbnail(_ capture: CapturesFolder.Capture) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { [folder] in folder.thumbnail(capture, making: true) }.value
    }

    /// "Keep captures for": older captures go, except ones behind a
    /// starred record.
    func sweep() {
        Task { await removeOld() }
    }

    private func removeOld() async {
        let starred = appState?.repository.starredCaptureIDs() ?? []
        let days = CaptureSettings.retentionDays
        guard days > 0 else { return }
        // Looking at every capture takes a while; the old ones are looked
        // at again here, where nothing can change them meanwhile.
        let old = await Task.detached(priority: .utility) { [folder] in
            CapturesFolder.expired(folder.all(), days: days, starred: starred, now: .now).map(\.id)
        }.value
        let starredNow = appState?.repository.starredCaptureIDs() ?? []
        let gone = CapturesFolder.expired(old.compactMap(folder.capture), days: days, starred: starredNow, now: .now)
        guard !gone.isEmpty else { return }
        for capture in gone { folder.remove(capture.id) }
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
    /// `multipartSession`: a recording's parts already sent while it ran.
    func upload(_ id: UUID, paste: PasteRequest? = nil, checked: Bool = false, multipartSession: MultipartSession? = nil) {
        guard let appState, let capture = folder.capture(id) else { return }
        let input: UploadInput?
        if capture.isRecording {
            input = Self.uploadInput(from: capture.outputURL, captureID: id, filename: Self.outputFilename(capture))
        } else {
            input = Self.uploadInput(from: capture.currentImageURL, captureID: id, date: capture.createdAt)
        }
        guard var input else { return }
        input.skipsSensitiveCheck = checked
        input.multipartSession = multipartSession
        let canPaste = paste != nil && PasteService.ensurePermission()
        appState.uploadManager.upload([input], paste: canPaste ? paste : nil)
    }

    /// A temporary copy (deleted after the upload), so editing the capture
    /// again can't change the file on its way up.
    static func uploadInput(from source: URL, captureID: UUID?, date: Date) -> UploadInput? {
        uploadInput(from: source, captureID: captureID, filename: CaptureImageFiles.filename(for: date))
    }

    /// A temporary copy under `filename` (an APFS clone, so a long
    /// recording costs no time or space).
    static func uploadInput(from source: URL, captureID: UUID?, filename: String) -> UploadInput? {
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
        if let capture = folder.capture(id), capture.isRecording {
            // The file itself, as Finder's Copy does.
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([capture.outputURL as NSURL])
            return
        }
        guard let capture = folder.capture(id), let image = CaptureImageIO.load(capture.currentImageURL) else { return }
        Self.copy(image, savedAt: capture.currentImageURL)
    }

    /// `savedAt`: a capture's PNG of this very image, whose pixels then
    /// aren't compressed a second time.
    static func copy(_ image: CGImage, savedAt url: URL? = nil) {
        let saved = url.flatMap { try? Data(contentsOf: $0) }.flatMap(CaptureImageIO.pngWithoutScale)
        guard let png = saved ?? CaptureImageIO.data(image) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
    }

    func saveAs(_ id: UUID) {
        if let capture = folder.capture(id), capture.isRecording {
            Self.saveRecording(capture)
            return
        }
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

    /// A recording's upload name: `Screen Recording <date>.mp4`, or `.gif`
    /// when it was recorded as a GIF.
    static func outputFilename(_ capture: CapturesFolder.Capture) -> String {
        let name = RecordingMath.filename(for: capture.createdAt)
        return capture.hasGIF ? GIFOptions.filename(forVideo: name) : name
    }

    /// Save As for a recording: a copy of the MP4 (as edited), or of its
    /// GIF when it was recorded as one (unless `video`).
    static func saveRecording(_ capture: CapturesFolder.Capture, video: Bool = false) {
        let gif = capture.hasGIF && !video
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        let name = RecordingMath.filename(for: capture.createdAt)
        panel.nameFieldStringValue = gif ? GIFOptions.filename(forVideo: name) : name
        panel.allowedContentTypes = [gif ? .gif : .mpeg4Movie]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            try FileManager.default.copyItem(at: gif ? capture.gifURL : capture.currentVideoURL, to: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    // MARK: - GIF (docs/recording-tools.md, part 1)

    /// Convert to GIF: the recording as it is now, uploaded as a new
    /// upload; the recording stays.
    func convertToGIF(_ id: UUID) {
        guard let appState, let capture = folder.capture(id), capture.isRecording else { return }
        let name = GIFOptions.filename(forVideo: RecordingMath.filename(for: capture.createdAt))
        Task { _ = await GIFTasks.shared.convertAndUpload(video: capture.currentVideoURL, name: name, appState: appState) }
    }

    /// Record as GIF: the capture's `recording.gif`, made from its video
    /// as it is now (again after a trim).
    func makeCaptureGIF(_ id: UUID) async throws {
        guard let capture = folder.capture(id), capture.isRecording else { throw CocoaError(.fileNoSuchFile) }
        let temporary = capture.folder.appendingPathComponent("making-\(UUID().uuidString).gif")
        do {
            _ = try await GIFTasks.shared.make(video: capture.currentVideoURL, name: GIFOptions.filename(forVideo: RecordingMath.filename(for: capture.createdAt)), to: temporary)
            try? FileManager.default.removeItem(at: capture.gifURL)
            try FileManager.default.moveItem(at: temporary, to: capture.gifURL)
            refresh()
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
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
        guard let capture = folder.capture(id), !capture.isRecording, let image = currentImage(id) else { return }
        PinWindowController.show(image: image, captureID: capture.id, scale: scale(id), at: frame)
    }

    /// Opens the editor; with `record`, saving replaces that upload.
    /// `sensitiveReviewed`: opened from the sensitive info sheet, so its
    /// Upload isn't checked again.
    /// A recording opens the trim editor (docs/recording-tools.md, part 3).
    func edit(_ id: UUID, replacing record: UploadRecord? = nil, sensitiveReviewed: Bool = false) {
        guard let appState else { return }
        if folder.capture(id)?.isRecording == true {
            TrimEditorController.open(captureID: id, replacing: record, appState: appState)
            return
        }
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
            // A recording opens the trim editor.
            edit(id)
        }
    }
}
