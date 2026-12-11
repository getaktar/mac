import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Combine and Split (docs/checks-and-extras.md, part 4): the windows and
/// the captures they make. The geometry is `CombineLayout`.
@MainActor
enum CaptureCombiner {
    /// A new capture from the images, opened in the editor: its original
    /// is the background alone and every image is an `image` item (a layer
    /// that can be moved) whose file is `layers/<id>.png`.
    @discardableResult
    static func combine(_ images: [CGImage], options: CombineLayout.Options, appState: AppState) -> UUID? {
        guard (CombineLayout.minImages...CombineLayout.maxImages).contains(images.count) else { return nil }
        var sizes = images.map { (width: $0.width, height: $0.height) }
        let factor = CombineLayout.fitScale(sizes, options: options)
        if factor < 1 {
            sizes = sizes.map { (width: max(Int(Double($0.width) * factor), 1), height: max(Int(Double($0.height) * factor), 1)) }
        }
        let placement = CombineLayout.layout(sizes, options: options)
        guard placement.width > 0, placement.height > 0,
              let context = CaptureImageIO.context(width: placement.width, height: placement.height) else { return nil }
        context.setFillColor(CaptureColor.cgColor(options.background) ?? CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: placement.width, height: placement.height))
        guard let background = context.makeImage(), let png = CaptureImageIO.data(background) else { return nil }

        let folder = CaptureCenter.shared.folder
        guard let capture = try? folder.add(png: png) else { return nil }
        let layersFolder = capture.folder.appendingPathComponent("layers", isDirectory: true)
        var document = CaptureDocument(width: placement.width, height: placement.height, scale: 1)
        var layers: [String: CGImage] = [:]
        do {
            try FileManager.default.createDirectory(at: layersFolder, withIntermediateDirectories: true)
            for (index, image) in images.enumerated() {
                let id = "i\(index + 1)"
                let src = "layers/\(id).png"
                try CaptureImageIO.write(image, to: capture.folder.appendingPathComponent(src))
                layers[src] = image
                var item = CaptureItem(id: id, kind: .image, fields: ["src": .string(src)])
                item.box = placement.frames[index]
                document.items.append(item)
            }
            guard let rendered = CaptureRenderer.render(document, image: background, layers: layers),
                  let renderedPNG = CaptureImageIO.data(rendered) else { throw CocoaError(.fileWriteUnknown) }
            try folder.save(document: document, rendered: renderedPNG, for: capture.id)
        } catch {
            folder.remove(capture.id)
            return nil
        }
        CaptureCenter.shared.refresh()
        CaptureCenter.shared.edit(capture.id)
        return capture.id
    }

    /// The image of a Library upload: its capture as it looks now, else
    /// the file through its public link (encrypted ones can't be read).
    static func image(for record: UploadRecord) async -> CGImage? {
        if let id = record.captureId.flatMap(UUID.init(uuidString:)), let image = CaptureCenter.shared.currentImage(id) {
            return image
        }
        guard !record.isEncrypted, record.mimeType.hasPrefix("image/"), let url = URL(string: record.publicURLString) else { return nil }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 100_000_000 else { return nil }
        return CaptureImageIO.load(data).flatMap(CaptureImageIO.normalized)
    }
}

// MARK: - Combine window

/// One image Combine can use.
struct CombineCandidate: Identifiable {
    let id: String
    let name: String
    let thumbnail: CGImage?
    let load: @MainActor () async -> CGImage?
}

@MainActor
final class CombineWindowController: NSWindowController, NSWindowDelegate {
    private static var current: CombineWindowController?

    /// `selected`: the candidates ticked to start with (all of a Library
    /// selection; none of Recent Captures).
    static func show(candidates: [CombineCandidate], selected: Set<String>, appState: AppState) {
        current?.close()
        let controller = CombineWindowController(candidates: candidates, selected: selected, appState: appState)
        current = controller
        controller.showWindow(nil)
        controller.window?.center()
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init(candidates: [CombineCandidate], selected: Set<String>, appState: AppState) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = String(localized: "Combine Images")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: CombineView(candidates: candidates, selected: selected) { [weak self] chosen, options in
            Task { @MainActor in
                var images: [CGImage] = []
                for candidate in chosen {
                    if let image = await candidate.load() { images.append(image) }
                }
                guard images.count >= CombineLayout.minImages, CaptureCombiner.combine(images, options: options, appState: appState) != nil else {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Couldn\u{2019}t combine the images")
                    alert.informativeText = String(localized: "At least two of them have to be readable images.")
                    alert.runModal()
                    return
                }
                self?.close()
            }
        } cancel: { [weak self] in
            self?.close()
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
    }
}

private struct CombineView: View {
    let candidates: [CombineCandidate]
    @State var selected: Set<String>
    let combine: ([CombineCandidate], CombineLayout.Options) -> Void
    let cancel: () -> Void
    @State private var options = CombineLayout.Options()
    @State private var isWorking = false

    init(candidates: [CombineCandidate], selected: Set<String>, combine: @escaping ([CombineCandidate], CombineLayout.Options) -> Void, cancel: @escaping () -> Void) {
        self.candidates = candidates
        _selected = State(initialValue: selected)
        self.combine = combine
        self.cancel = cancel
    }

    private var chosen: [CombineCandidate] { candidates.filter { selected.contains($0.id) } }
    private var canCombine: Bool { (CombineLayout.minImages...CombineLayout.maxImages).contains(chosen.count) && !isWorking }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(candidates) { candidate in
                        Toggle(isOn: Binding(
                            get: { selected.contains(candidate.id) },
                            set: { on in if on { selected.insert(candidate.id) } else { selected.remove(candidate.id) } }
                        )) {
                            HStack {
                                if let thumbnail = candidate.thumbnail {
                                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFit().frame(width: 40, height: 30)
                                }
                                Text(verbatim: candidate.name).lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }
                } header: {
                    Text("Images (\(chosen.count) of 2 to 20)")
                }
                Section {
                    Picker("Arrange", selection: $options.arrangement) {
                        Text("Side by Side").tag(CombineLayout.Arrangement.horizontal)
                        Text("Stacked").tag(CombineLayout.Arrangement.vertical)
                        Text("Grid").tag(CombineLayout.Arrangement.grid)
                    }
                    Picker("Align", selection: $options.align) {
                        Text(options.arrangement == .vertical ? LocalizedStringKey("Left") : LocalizedStringKey("Top")).tag(CombineLayout.Align.start)
                        Text("Center").tag(CombineLayout.Align.center)
                        Text(options.arrangement == .vertical ? LocalizedStringKey("Right") : LocalizedStringKey("Bottom")).tag(CombineLayout.Align.end)
                    }
                    LabeledContent("Gap") {
                        HStack {
                            Slider(value: Binding(get: { Double(options.gap) }, set: { options.gap = Int($0) }), in: 0...200)
                            Text(verbatim: "\(options.gap) px").monospacedDigit().frame(width: 52, alignment: .trailing)
                        }
                    }
                    ColorPicker("Background", selection: Binding(
                        get: { Color(nsColor: CaptureColor.nsColor(options.background) ?? .white) },
                        set: { options.background = CaptureColor.hex(NSColor($0)) }
                    ), supportsOpacity: false)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Combine") {
                    isWorking = true
                    combine(chosen, options)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCombine)
            }
            .padding()
        }
        .frame(width: 520, height: 560)
    }
}

extension CombineWindowController {
    /// Recent Captures (images only), none ticked.
    static func showRecentCaptures(appState: AppState) {
        let captures = CaptureCenter.shared.folder.recent(limit: 20).filter { !$0.isRecording }
        let candidates = captures.map { capture in
            CombineCandidate(
                id: capture.id.uuidString,
                name: CaptureImageFiles.filename(for: capture.createdAt),
                thumbnail: CaptureImageIO.thumbnail(capture.currentImageURL, maxPixels: 120),
                load: { CaptureCenter.shared.currentImage(capture.id) }
            )
        }
        show(candidates: candidates, selected: [], appState: appState)
    }

    /// A Library selection of images, all ticked.
    static func showRecords(_ records: [UploadRecord], appState: AppState) {
        let candidates = records.filter { $0.mimeType.hasPrefix("image/") }.prefix(CombineLayout.maxImages).map { record in
            CombineCandidate(id: record.id.uuidString, name: record.localFilename, thumbnail: nil, load: { await CaptureCombiner.image(for: record) })
        }
        show(candidates: Array(candidates), selected: Set(candidates.map(\.id)), appState: appState)
    }

    /// The editor's image with files (picked or dropped), all ticked.
    static func showEditor(current: CGImage, name: String, files: [URL], appState: AppState) {
        var candidates = [CombineCandidate(id: "current", name: name, thumbnail: current, load: { current })]
        for url in files.prefix(CombineLayout.maxImages - 1) {
            candidates.append(CombineCandidate(id: url.path, name: url.lastPathComponent,
                                               thumbnail: CaptureImageIO.thumbnail(url, maxPixels: 120),
                                               load: { CaptureImageIO.load(url).flatMap(CaptureImageIO.normalized) }))
        }
        show(candidates: candidates, selected: Set(candidates.map(\.id)), appState: appState)
    }
}

// MARK: - Split

@MainActor
final class SplitWindowController: NSWindowController, NSWindowDelegate {
    private static var current: SplitWindowController?

    static func show(image: CGImage, name: String, scale: Double, appState: AppState) {
        current?.close()
        let controller = SplitWindowController(image: image, name: name, scale: scale, appState: appState)
        current = controller
        controller.showWindow(nil)
        controller.window?.center()
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private init(image: CGImage, name: String, scale: Double, appState: AppState) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 600), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Split Image")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: SplitView(image: image, name: name) { [weak self] parts, upload in
            let files = Self.write(parts, image: image, scale: scale)
            guard !files.isEmpty else { return }
            if upload {
                let inputs = files.map { UploadInput(fileURL: $0, originalFilename: $0.lastPathComponent, source: .capture) }
                appState.uploadManager.uploadGallery(inputs, name: name)
            } else {
                Self.saveToFolder(files)
            }
            self?.close()
        } cancel: { [weak self] in
            self?.close()
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
    }

    /// The parts as PNGs, each in its own temporary folder: an upload that
    /// finishes removes its file's folder (`TempFiles.removeIfOwned`).
    private static func write(_ parts: [(rect: CGRect, filename: String)], image: CGImage, scale: Double) -> [URL] {
        var urls: [URL] = []
        for part in parts {
            guard let folder = try? TempFiles.newFolder(in: TempFiles.clipboard),
                  let cropped = image.cropping(to: part.rect) else { continue }
            let url = folder.appendingPathComponent(part.filename)
            if (try? CaptureImageIO.write(cropped, to: url, scale: scale)) != nil { urls.append(url) }
        }
        return urls
    }

    private static func saveToFolder(_ files: [URL]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Save Here")
        guard panel.runModal() == .OK, let target = panel.url else { return }
        for file in files {
            var destination = target.appendingPathComponent(file.lastPathComponent)
            var number = 2
            while FileManager.default.fileExists(atPath: destination.path) {
                let base = (file.lastPathComponent as NSString).deletingPathExtension
                destination = target.appendingPathComponent("\(base) (\(number)).png")
                number += 1
            }
            try? FileManager.default.copyItem(at: file, to: destination)
        }
        try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent())
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }
}

private struct SplitView: View {
    let image: CGImage
    let name: String
    let finish: ([(rect: CGRect, filename: String)], Bool) -> Void
    let cancel: () -> Void
    @State private var rows = 2
    @State private var columns = 2
    /// The guides inside the image (not its edges), as fractions.
    @State private var xGuides: [Double] = [0.5]
    @State private var yGuides: [Double] = [0.5]

    init(image: CGImage, name: String, finish: @escaping ([(rect: CGRect, filename: String)], Bool) -> Void, cancel: @escaping () -> Void) {
        self.image = image
        self.name = name
        self.finish = finish
        self.cancel = cancel
    }

    private static func even(_ parts: Int) -> [Double] {
        parts <= 1 ? [] : (1..<parts).map { Double($0) / Double(parts) }
    }

    private var parts: [(rect: CGRect, filename: String)] {
        let xs = xGuides.map { Int((Double(image.width) * $0).rounded()) }
        let ys = yGuides.map { Int((Double(image.height) * $0).rounded()) }
        return CombineLayout.parts(width: image.width, height: image.height, xs: xs, ys: ys, name: name)
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Stepper(value: $rows, in: 1...CombineLayout.maxParts) { Text("Rows: \(rows)") }
                    .onChange(of: rows) { yGuides = Self.even(rows) }
                Stepper(value: $columns, in: 1...CombineLayout.maxParts) { Text("Columns: \(columns)") }
                    .onChange(of: columns) { xGuides = Self.even(columns) }
                Spacer()
                Text("\(parts.count) parts").foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let fit = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
                let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
                    ForEach(xGuides.indices, id: \.self) { index in
                        guide(vertical: true, position: xGuides[index], length: size.height, span: size.width) { value in
                            xGuides[index] = value
                        }
                    }
                    ForEach(yGuides.indices, id: \.self) { index in
                        guide(vertical: false, position: yGuides[index], length: size.width, span: size.height) { value in
                            yGuides[index] = value
                        }
                    }
                }
                .frame(width: size.width, height: size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text("Drag the lines to move the cuts. Parts are named \u{201C}\(name) 1-1.png\u{201D} and so on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save to Folder\u{2026}") { finish(parts, false) }
                    .disabled(parts.count < 2)
                Button("Upload as Gallery") { finish(parts, true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(parts.count < 2)
            }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 520)
    }

    /// A line across the image that can be dragged along `span`.
    private func guide(vertical: Bool, position: Double, length: CGFloat, span: CGFloat, set: @escaping (Double) -> Void) -> some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(width: vertical ? 2 : length, height: vertical ? length : 2)
            .overlay(Rectangle().fill(Color.clear).frame(width: vertical ? 12 : length, height: vertical ? length : 12).contentShape(Rectangle()))
            .offset(x: vertical ? CGFloat(position) * span - 1 : 0, y: vertical ? 0 : CGFloat(position) * span - 1)
            .gesture(DragGesture().onChanged { drag in
                let value = Double((vertical ? drag.location.x : drag.location.y) / span)
                set(min(max(value, 0.01), 0.99))
            })
            .onHover { inside in
                if inside { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
            }
    }
}
