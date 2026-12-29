import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The editor's window (docs/capture-editor.md, "Editor"): the canvas, the
/// tools, the style bar, the backdrop panel and the actions. One window
/// per capture.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    private static var openEditors: [UUID: EditorWindowController] = [:]

    let captureID: UUID
    let model: EditorModel
    let image: CGImage
    /// Edit Again: saving replaces this upload at its key.
    let record: UploadRecord?
    private weak var appState: AppState?
    private let canvas: EditorCanvasView
    private var keyMonitor: Any?

    /// Opened from the sensitive info sheet: Upload isn't checked again.
    private var sensitiveReviewed = false

    static func open(captureID: UUID, replacing record: UploadRecord? = nil, sensitiveReviewed: Bool = false, appState: AppState) {
        if let existing = openEditors[captureID] {
            if sensitiveReviewed {
                existing.sensitiveReviewed = true
                // The pixelate items were added on disk: show them.
                if let document = CaptureCenter.shared.folder.document(captureID) { existing.model.markSaved(document) }
            }
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let folder = CaptureCenter.shared.folder
        guard let capture = folder.capture(captureID), let image = CaptureImageIO.load(capture.originalURL) else {
            NSSound.beep()
            return
        }
        let scale = CaptureImageIO.scale(of: capture.originalURL)
        let document = folder.document(captureID) ?? CaptureDocument(width: image.width, height: image.height, scale: scale)
        let controller = EditorWindowController(captureID: captureID, document: document, image: image, record: record, appState: appState)
        controller.sensitiveReviewed = sensitiveReviewed
        openEditors[captureID] = controller
        controller.showWindow(nil)
        controller.window?.center()
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init(captureID: UUID, document: CaptureDocument, image: CGImage, record: UploadRecord?, appState: AppState) {
        self.captureID = captureID
        self.image = image
        self.record = record
        self.appState = appState
        model = EditorModel(document: document)
        canvas = EditorCanvasView(model: model, image: image)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = String(localized: "Edit Capture")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CGSize(width: 860, height: 520)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        canvas.layers = CaptureCenter.shared.folder.layers(captureID, document: document)
        canvas.onDropImages = { [weak self] urls in self?.combine(with: urls) }
        model.measureText = { CaptureRenderer.textSize($0) }
        window.delegate = self
        let actions = EditorActions(controller: self)
        let root = EditorView(model: model, canvas: canvas, actions: actions, isReplacing: record != nil)
        window.contentView = NSHostingView(rootView: root)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleShortcut(event) == true ? nil : event
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Undo, Redo, Duplicate and zoom, wherever the focus is in the window
    /// (except while typing a text).
    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.window === window, model.editingTextID == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command) else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z":
            if flags.contains(.shift) { model.redo() } else { model.undo() }
        case "d":
            model.duplicateSelected()
        case "=", "+":
            canvas.zoomIn()
        case "-":
            canvas.zoomOut()
        case "0":
            canvas.setZoom(nil)
        case "c" where flags == .command && model.selectedID == nil:
            actions.copy()
        default:
            return false
        }
        return true
    }

    private var actions: EditorActions { EditorActions(controller: self) }

    // MARK: - Saving

    /// Writes the document and the export to the capture's folder; the
    /// export, or nil when it couldn't be made.
    @discardableResult
    func save() -> CGImage? {
        canvas.commitText()
        guard let rendered = CaptureRenderer.render(model.document, image: image, layers: canvas.layers) else {
            NSSound.beep()
            return nil
        }
        guard !model.isReadOnly else { return rendered }
        var document = model.document
        if model.hasChanges { document.touch() }
        let scale = document.imageScale
        do {
            if let png = CaptureImageIO.data(rendered, scale: scale) {
                try CaptureCenter.shared.folder.save(document: document, rendered: png, for: captureID)
            }
            model.markSaved(document)
            CaptureCenter.shared.refresh()
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
        return rendered
    }

    func upload() {
        guard save() != nil else { return }
        if let record {
            replace(record)
        } else {
            CaptureCenter.shared.upload(captureID, checked: sensitiveReviewed)
        }
        closeWithoutAsking()
    }

    /// Save and Replace: the export goes to the record's key, in the
    /// format its extension says (JPEG for .jpg/.jpeg, else PNG).
    private func replace(_ record: UploadRecord) {
        guard let manager = appState?.uploadManager,
              let capture = CaptureCenter.shared.folder.capture(captureID), capture.hasRendered else { return }
        let ext = (record.objectKey as NSString).pathExtension.lowercased()
        let type: UTType = ext == "jpg" || ext == "jpeg" ? .jpeg : .png
        let base = (record.localFilename as NSString).deletingPathExtension
        guard let folder = try? TempFiles.newFolder(in: TempFiles.clipboard) else { return }
        let url = folder.appendingPathComponent((base.isEmpty ? "capture" : base) + "." + (type == .jpeg ? (ext.isEmpty ? "jpg" : ext) : "png"))
        do {
            if type == .png {
                // The export as it was saved a moment ago.
                try FileManager.default.copyItem(at: capture.renderedURL, to: url)
            } else {
                guard let rendered = CaptureImageIO.load(capture.renderedURL) else { throw CocoaError(.fileReadCorruptFile) }
                try CaptureImageIO.write(rendered, to: url, type: type, scale: model.document.imageScale)
            }
            // The record keeps its captureId; the temporary file goes after
            // the upload.
            try manager.replace(record, with: url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            let alert = NSAlert()
            alert.messageText = String(localized: "Couldn\u{2019}t replace the file")
            alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            alert.runModal()
        }
    }

    func copy() {
        guard let rendered = save() else { return }
        // A read-only document (from a newer version) isn't saved.
        let folder = CaptureCenter.shared.folder.folder(for: captureID)
        CaptureCenter.copy(rendered, savedAt: model.isReadOnly ? nil : folder.appendingPathComponent(CapturesFolder.renderedName))
    }

    func saveAs() {
        guard let rendered = save(), let capture = CaptureCenter.shared.folder.capture(captureID) else { return }
        CaptureCenter.saveAs(rendered, suggestedName: CaptureImageFiles.filename(for: capture.createdAt))
    }

    func pin() {
        guard let rendered = save() else { return }
        PinWindowController.show(image: rendered, captureID: captureID, scale: model.document.imageScale, at: nil)
    }

    func cancel() {
        window?.performClose(nil)
    }

    // MARK: - Split and Combine (docs/checks-and-extras.md, part 4)

    private var exportName: String {
        guard let capture = CaptureCenter.shared.folder.capture(captureID) else { return "Screenshot" }
        return (CaptureImageFiles.filename(for: capture.createdAt) as NSString).deletingPathExtension
    }

    /// The image as it exports now, cut into parts.
    func split() {
        guard let appState, let rendered = save() else { return }
        SplitWindowController.show(image: rendered, name: exportName, scale: model.document.imageScale, appState: appState)
    }

    /// The image as it exports now with picked image files.
    func combineWithFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = String(localized: "Combine")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        combine(with: panel.urls)
    }

    /// Image files dropped on the canvas.
    func combine(with files: [URL]) {
        guard let appState, let rendered = save() else { return }
        CombineWindowController.showEditor(current: rendered, name: exportName, files: files, appState: appState)
    }

    // MARK: - Closing

    private var closing = false

    private func closeWithoutAsking() {
        closing = true
        window?.close()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        canvas.commitText()
        guard !closing, model.hasChanges, !model.isReadOnly else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Keep your changes to this capture?")
        alert.informativeText = String(localized: "Save keeps the changes on this Mac, so you can edit the capture again later. Nothing is uploaded.")
        alert.addButton(withTitle: String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Discard"))
        alert.addButton(withTitle: String(localized: "Keep Editing"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return save() != nil
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        Self.openEditors[captureID] = nil
    }
}

/// The buttons' way to the controller, without SwiftUI holding it.
@MainActor
struct EditorActions {
    weak var controller: EditorWindowController?

    func upload() { controller?.upload() }
    func copy() { controller?.copy() }
    func saveAs() { controller?.saveAs() }
    func pin() { controller?.pin() }
    func cancel() { controller?.cancel() }
    func split() { controller?.split() }
    func combineWithFiles() { controller?.combineWithFiles() }
}

// MARK: - SwiftUI around the canvas

struct EditorView: View {
    @Bindable var model: EditorModel
    let canvas: EditorCanvasView
    let actions: EditorActions
    let isReplacing: Bool
    @State private var showsBackdrop = false
    @State private var zoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            toolBar
            Divider()
            StyleRow(model: model, canvas: canvas, zoom: zoom, showsBackdrop: $showsBackdrop)
            Divider()
            HStack(spacing: 0) {
                CanvasHost(canvas: canvas, zoom: $zoom)
                if showsBackdrop {
                    Divider()
                    BackdropPanel(model: model)
                        .frame(width: 260)
                }
            }
            Divider()
            bottomBar
        }
        .background(Color(white: 0.13))
        .ignoresSafeArea(edges: .top)
    }

    // Its own function: inline in toolBar, Xcode 26.3's type checker gave up.
    private func toolButton(_ tool: EditorTool) -> some View {
        let isOn = model.tool == tool
        let help: String = "\(tool.title) (\(String(tool.key).uppercased()))"
        return Button {
            model.tool = tool
            canvas.window?.makeFirstResponder(canvas)
        } label: {
            Image(systemName: tool.systemImage)
                .font(.system(size: 14))
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .frame(width: 30, height: 28)
                .background(isOn ? AktarColor.signal : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .disabled(model.isReadOnly)
    }

    /// The tools in a pill in the title bar's middle; Undo and Redo on the
    /// right.
    private var toolBar: some View {
        ZStack {
            HStack(spacing: 2) {
                ForEach(EditorTool.allCases) { tool in
                    toolButton(tool)
                    if tool == .highlight || tool == .pixelate {
                        Divider().frame(height: 18).padding(.horizontal, 4)
                    }
                }
                Divider().frame(height: 18).padding(.horizontal, 4)
                Menu {
                    Button("Split\u{2026}") { actions.split() }
                    Button("Combine with Images\u{2026}") { actions.combineWithFiles() }
                } label: {
                    Image(systemName: "square.split.2x2")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Image")
                .disabled(model.isReadOnly)
            }
            .padding(4)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Spacer()
                Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help("Undo")
                    .disabled(!model.canUndo)
                Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help("Redo")
                    .disabled(!model.canRedo)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 14))
            .padding(.trailing, 16)
        }
        .frame(height: 52)
    }

    /// "1392 × 808 · 2 steps · 1 blur · 1 pixelate"
    private var summary: String {
        let canvas = model.document.canvas
        var parts = ["\(canvas.width) \u{00D7} \(canvas.height)"]
        let items = model.document.items
        let steps = items.filter { $0.kind == .step }.count
        let blurs = items.filter { $0.kind == .blur }.count
        let pixelates = items.filter { $0.kind == .pixelate }.count
        if steps == 1 { parts.append(String(localized: "1 step")) } else if steps > 1 { parts.append(String(localized: "\(steps) steps")) }
        if blurs == 1 { parts.append(String(localized: "1 blur")) } else if blurs > 1 { parts.append(String(localized: "\(blurs) blurs")) }
        if pixelates == 1 { parts.append(String(localized: "1 pixelate")) } else if pixelates > 1 { parts.append(String(localized: "\(pixelates) pixelates")) }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            if model.isReadOnly {
                Text("Made by a newer version of Aktar: it can be copied or saved, not changed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // Esc; the window's close button does the same.
            Button("Cancel") { actions.cancel() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            Button { actions.copy() } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button { actions.saveAs() } label: { Label("Save\u{2026}", systemImage: "square.and.arrow.down") }
            Button { actions.pin() } label: { Label("Pin", systemImage: "pin") }
            Button {
                actions.upload()
            } label: {
                Label(isReplacing ? LocalizedStringKey("Save and Replace") : LocalizedStringKey("Upload"), systemImage: "arrow.up")
            }
            .buttonStyle(.borderedProminent)
            .tint(AktarColor.signal)
            .keyboardShortcut(.defaultAction)
            .disabled(model.isReadOnly)
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// The second row: the style of the tool or selection, Backdrop, and the
/// zoom on the right.
private struct StyleRow: View {
    @Bindable var model: EditorModel
    let canvas: EditorCanvasView
    let zoom: CGFloat
    @Binding var showsBackdrop: Bool

    var body: some View {
        HStack(spacing: 12) {
            StyleBar(model: model)
            Divider().frame(height: 22)
            Toggle(isOn: $showsBackdrop) {
                Label("Backdrop", systemImage: "square.on.square.dashed")
            }
            .toggleStyle(.button)
            .help("Backdrop, border and shadow")
            Spacer()
            Menu {
                Button("Fit") { canvas.setZoom(nil) }
                Button("50%" as String) { canvas.setZoom(0.5) }
                Button("100%" as String) { canvas.setZoom(1) }
                Button("200%" as String) { canvas.setZoom(2) }
                Divider()
                Button("Zoom In") { canvas.zoomIn() }
                Button("Zoom Out") { canvas.zoomOut() }
            } label: {
                Text(verbatim: "\(Int((zoom * 100).rounded()))%")
                    .monospacedDigit()
            }
            .fixedSize()
            .help("Zoom")
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }
}

private struct CanvasHost: NSViewRepresentable {
    let canvas: EditorCanvasView
    @Binding var zoom: CGFloat

    func makeNSView(context: Context) -> EditorCanvasView {
        canvas.onZoomChange = { value in
            Task { @MainActor in zoom = value }
        }
        return canvas
    }

    func updateNSView(_ nsView: EditorCanvasView, context: Context) {}
}

/// Colour, width, fill, font size, text box and stamp, for the tool or
/// the selected item.
private struct StyleBar: View {
    @Bindable var model: EditorModel
    @State private var custom = Color.red

    private var kind: CaptureItem.Kind? { model.selectedItem?.kind ?? model.tool.itemKind }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(CaptureColor.presets, id: \.self) { hex in
                Button {
                    set { $0.color = hex }
                } label: {
                    Circle()
                        .fill(Color(nsColor: CaptureColor.nsColor(hex) ?? .red))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(model.style.color == hex ? 0.9 : 0.2), lineWidth: model.style.color == hex ? 2 : 1))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
            }
            ColorPicker("", selection: Binding(
                get: { Color(nsColor: CaptureColor.nsColor(model.style.color) ?? .red) },
                set: { color in set { $0.color = CaptureColor.hex(NSColor(color)) } }
            ), supportsOpacity: false)
            .labelsHidden()
            .help("Custom color")

            if kind != .text && kind != .stamp && kind != .blur && kind != .pixelate {
                HStack(spacing: 2) {
                    ForEach(Array(CaptureColor.widths.enumerated()), id: \.offset) { index, width in
                        Button {
                            set { $0.width = width }
                        } label: {
                            Capsule()
                                .fill(Color.primary)
                                .frame(width: 18, height: CGFloat(2 + index * 2))
                                .frame(width: 30, height: 26)
                                .background(model.style.width == width ? Color.white.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(Text(verbatim: "\(Int(width)) px"))
                    }
                }
            }
            if kind == .rect || kind == .ellipse {
                Toggle("Fill", isOn: Binding(get: { model.style.filled }, set: { value in set { $0.filled = value } }))
                    .toggleStyle(.checkbox)
            }
            if kind == .text {
                Picker("Size", selection: Binding(get: { model.style.fontSize }, set: { value in set { $0.fontSize = value } })) {
                    ForEach([16.0, 24, 32, 48, 64, 96], id: \.self) { size in
                        Text(verbatim: "\(Int(size))").tag(size)
                    }
                }
                .labelsHidden()
                .frame(width: 64)
                .help("Font size")
                Toggle("Box", isOn: Binding(get: { model.style.textBackground }, set: { value in set { $0.textBackground = value } }))
                    .toggleStyle(.checkbox)
                    .help("A box behind the text")
            }
            if kind == .stamp {
                Picker("Stamp", selection: Binding(get: { model.style.stamp }, set: { value in set { $0.stamp = value } })) {
                    ForEach(CaptureItem.stampSymbols, id: \.name) { symbol in
                        Text(verbatim: symbol.glyph).tag(symbol.name)
                    }
                }
                .labelsHidden()
                .frame(width: 64)
            }
        }
    }

    private func set(_ change: (inout EditorStyle) -> Void) {
        change(&model.style)
        model.applyStyleToSelection()
    }
}

/// AKT-58: the backdrop, applied at export.
private struct BackdropPanel: View {
    @Bindable var model: EditorModel

    private enum Choice: String, CaseIterable, Identifiable {
        case off, solid, gradient, blurred
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .off: "Off"
            case .solid: "Solid Color"
            case .gradient: "Gradient"
            case .blurred: "Blurred Edges"
            }
        }
    }

    private var backdrop: Backdrop { model.document.backdrop ?? Backdrop() }

    private var choice: Binding<Choice> {
        Binding(
            get: {
                guard let backdrop = model.document.backdrop else { return .off }
                return Choice(rawValue: backdrop.kind.rawValue) ?? .off
            },
            set: { newValue in
                guard newValue != .off, let kind = Backdrop.Kind(rawValue: newValue.rawValue) else {
                    model.setBackdrop(nil)
                    return
                }
                var next = backdrop
                next.kind = kind
                if kind == .solid, next.colors.isEmpty { next.colors = ["#F2F2F7"] }
                if kind == .gradient, next.colors.count < 2 { next.colors = Backdrop.gradients[0] }
                model.setBackdrop(next)
            }
        )
    }

    private func update(coalescing: Bool = true, _ change: (inout Backdrop) -> Void) {
        var next = backdrop
        change(&next)
        model.setBackdrop(next, coalescing: coalescing)
    }

    private func colorBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: {
                let colors = backdrop.colors
                return Color(nsColor: CaptureColor.nsColor(colors.indices.contains(index) ? colors[index] : nil) ?? .gray)
            },
            set: { color in
                update { backdrop in
                    var colors = backdrop.colors
                    while colors.count <= index { colors.append("#888888") }
                    colors[index] = CaptureColor.hex(NSColor(color))
                    backdrop.colors = colors
                }
            }
        )
    }

    var body: some View {
        Form {
            Picker("Backdrop", selection: choice) {
                ForEach(Choice.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            if let current = model.document.backdrop {
                switch current.kind {
                case .solid:
                    ColorPicker("Color", selection: colorBinding(0), supportsOpacity: false)
                case .gradient:
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(30)), count: 6)) {
                        ForEach(Backdrop.gradients, id: \.self) { colors in
                            Button {
                                update(coalescing: false) { $0.colors = colors }
                            } label: {
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(LinearGradient(colors: colors.map { Color(nsColor: CaptureColor.nsColor($0) ?? .gray) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .frame(width: 26, height: 26)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    ColorPicker("From", selection: colorBinding(0), supportsOpacity: false)
                    ColorPicker("To", selection: colorBinding(1), supportsOpacity: false)
                    LabeledContent("Angle") {
                        Slider(value: Binding(get: { current.angle }, set: { value in update { $0.angle = value.rounded() } }), in: 0...360)
                    }
                case .blurred:
                    EmptyView()
                }
                LabeledContent("Padding") {
                    Slider(value: Binding(get: { Double(current.padding) }, set: { value in update { $0.padding = Int(value) } }), in: 0...200)
                }
                LabeledContent("Corner radius") {
                    Slider(value: Binding(get: { Double(current.cornerRadius) }, set: { value in update { $0.cornerRadius = Int(value) } }), in: 0...40)
                }
                Toggle("Shadow", isOn: Binding(get: { current.shadow }, set: { value in update(coalescing: false) { $0.shadow = value } }))
                Picker("Aspect ratio", selection: Binding(get: { current.aspect }, set: { value in update(coalescing: false) { $0.aspect = value } })) {
                    Text("Auto").tag(Backdrop.Aspect.auto)
                    ForEach(Backdrop.Aspect.allCases.filter { $0 != .auto }, id: \.self) { aspect in
                        Text(verbatim: aspect.rawValue).tag(aspect)
                    }
                }
            }
            BorderShadowSection(model: model)
        }
        .formStyle(.grouped)
        .disabled(model.isReadOnly)
    }
}

/// Border, and a shadow without a backdrop (docs/checks-and-extras.md,
/// part 4).
private struct BorderShadowSection: View {
    @Bindable var model: EditorModel

    private var border: CaptureBorder { model.document.border ?? CaptureBorder() }
    private var shadow: CaptureShadow { model.document.shadow ?? CaptureShadow() }

    private func updateBorder(coalescing: Bool = true, _ change: (inout CaptureBorder) -> Void) {
        var next = border
        change(&next)
        model.setBorder(next, coalescing: coalescing)
    }

    private func updateShadow(coalescing: Bool = true, _ change: (inout CaptureShadow) -> Void) {
        var next = shadow
        change(&next)
        model.setShadow(next, coalescing: coalescing)
    }

    var body: some View {
        Section("Border") {
            Toggle("Border", isOn: Binding(get: { model.document.border != nil },
                                          set: { on in model.setBorder(on ? CaptureBorder() : nil) }))
            if let current = model.document.border {
                LabeledContent("Width") {
                    HStack {
                        Slider(value: Binding(get: { current.width }, set: { value in updateBorder { $0.width = value.rounded() } }), in: 1...CaptureBorder.maxWidth)
                        Text(verbatim: "\(current.pixels) px").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                ColorPicker("Color", selection: Binding(
                    get: { Color(nsColor: CaptureColor.nsColor(current.color) ?? .black) },
                    set: { color in updateBorder { $0.color = CaptureColor.hex(NSColor(color)) } }
                ), supportsOpacity: false)
                Picker("Position", selection: Binding(get: { current.position }, set: { value in updateBorder(coalescing: false) { $0.position = value } })) {
                    Text("Inside").tag(CaptureBorder.Position.inside)
                    Text("Outside").tag(CaptureBorder.Position.outside)
                }
                .pickerStyle(.segmented)
                if model.document.backdrop == nil {
                    LabeledContent("Corner radius") {
                        Slider(value: Binding(get: { current.cornerRadius }, set: { value in updateBorder { $0.cornerRadius = value.rounded() } }), in: 0...40)
                    }
                } else {
                    Text("Uses the backdrop\u{2019}s corner radius.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        Section("Shadow") {
            if model.document.backdrop != nil {
                Text("The backdrop has its own shadow, above.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Toggle("Shadow", isOn: Binding(get: { model.document.shadow != nil },
                                              set: { on in model.setShadow(on ? CaptureShadow() : nil) }))
                if let current = model.document.shadow {
                    LabeledContent("Offset X") {
                        Slider(value: Binding(get: { current.offsetX }, set: { value in updateShadow { $0.offsetX = value } }), in: -60...60)
                    }
                    LabeledContent("Offset Y") {
                        Slider(value: Binding(get: { current.offsetY }, set: { value in updateShadow { $0.offsetY = value } }), in: -60...60)
                    }
                    LabeledContent("Blur") {
                        Slider(value: Binding(get: { current.blur }, set: { value in updateShadow { $0.blur = value } }), in: 0...100)
                    }
                    LabeledContent("Opacity") {
                        Slider(value: Binding(get: { current.opacity }, set: { value in updateShadow { $0.opacity = value } }), in: 0...1)
                    }
                }
            }
        }
    }
}
