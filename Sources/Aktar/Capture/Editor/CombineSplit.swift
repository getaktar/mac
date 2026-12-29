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
    /// the file through its public link, or with Aktar Edge from the
    /// bucket so it isn't counted (encrypted ones can't be read).
    static func image(for record: UploadRecord, uploads: UploadManager) async -> CGImage? {
        if let id = record.captureId.flatMap(UUID.init(uuidString:)), let image = CaptureCenter.shared.currentImage(id) {
            return image
        }
        guard !record.isEncrypted, record.mimeType.hasPrefix("image/") else { return nil }
        let readsBucket = EdgeOwnReads.readsBucket(uploads.destinationStore.destination(for: record))
        guard let url = readsBucket ? await uploads.ownReadURL(for: record) : URL(string: record.publicURLString) else { return nil }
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
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Combine Images")
        window.minSize = CGSize(width: 760, height: 480)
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
    /// The candidates' ids in the order they're combined (drag to change).
    @State private var order: [String]
    /// Loaded for the preview.
    @State private var images: [String: CGImage] = [:]

    init(candidates: [CombineCandidate], selected: Set<String>, combine: @escaping ([CombineCandidate], CombineLayout.Options) -> Void, cancel: @escaping () -> Void) {
        self.candidates = candidates
        _selected = State(initialValue: selected)
        _order = State(initialValue: candidates.map(\.id))
        self.combine = combine
        self.cancel = cancel
    }

    private var byID: [String: CombineCandidate] { Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) }) }
    private var chosen: [CombineCandidate] { order.filter(selected.contains).compactMap { byID[$0] } }
    private var canCombine: Bool { (CombineLayout.minImages...CombineLayout.maxImages).contains(chosen.count) && !isWorking }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                imageList
                    .frame(width: 250)
                Divider()
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                settings
                    .frame(width: 260)
            }
            Divider()
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Combine") {
                    isWorking = true
                    combine(chosen, options)
                }
                .buttonStyle(.borderedProminent)
                .tint(AktarColor.signal)
                .keyboardShortcut(.defaultAction)
                .disabled(!canCombine)
            }
            .controlSize(.large)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 760, minHeight: 480)
        .task(id: chosen.map(\.id)) { await loadChosen() }
    }

    private var imageList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(chosen.count) images \u{00B7} drag to reorder")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 12)
            List {
                ForEach(order, id: \.self) { id in
                    if let candidate = byID[id] {
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { selected.contains(id) },
                                set: { on in if on { selected.insert(id) } else { selected.remove(id) } }
                            ))
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                            Group {
                                if let thumbnail = candidate.thumbnail ?? images[id] {
                                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                                } else {
                                    Image(systemName: "photo").foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: 40, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            Text(verbatim: candidate.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .onMove { from, to in order.move(fromOffsets: from, toOffset: to) }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Text("Images (\(chosen.count) of 2 to 20)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(14)
        }
        .background(SettingsColor.page)
    }

    /// The images as they'll be placed, scaled to fit.
    private var preview: some View {
        let loaded = chosen.compactMap { images[$0.id] }
        let placement = CombineLayout.layout(loaded.map { (width: $0.width, height: $0.height) }, options: options)
        return VStack(spacing: 12) {
            if loaded.count >= CombineLayout.minImages, placement.width > 0, placement.height > 0 {
                GeometryReader { geometry in
                    let fit = min(geometry.size.width / CGFloat(placement.width), geometry.size.height / CGFloat(placement.height), 1)
                    let size = CGSize(width: CGFloat(placement.width) * fit, height: CGFloat(placement.height) * fit)
                    Canvas { context, _ in
                        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: CaptureColor.nsColor(options.background) ?? .white)))
                        for (index, image) in loaded.enumerated() where placement.frames.indices.contains(index) {
                            let frame = placement.frames[index]
                            let rect = CGRect(x: frame.minX * fit, y: frame.minY * fit, width: frame.width * fit, height: frame.height * fit)
                            context.draw(Image(decorative: image, scale: 1), in: rect)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(verbatim: "\(placement.width) \u{00D7} \(placement.height) px \u{00B7} PNG")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Spacer()
                Text("Pick at least two images.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(24)
        .background(Color.secondary.opacity(0.08))
    }

    private var settings: some View {
        Form {
            Section("Direction") {
                Picker("Direction", selection: $options.arrangement) {
                    Text("Down").tag(CombineLayout.Arrangement.vertical)
                    Text("Across").tag(CombineLayout.Arrangement.horizontal)
                    Text("Grid").tag(CombineLayout.Arrangement.grid)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Section {
                Picker("Gap", selection: $options.gap) {
                    ForEach([0, 4, 8, 16, 24, 32, 48, 64], id: \.self) { gap in
                        Text(verbatim: "\(gap) px").tag(gap)
                    }
                    if ![0, 4, 8, 16, 24, 32, 48, 64].contains(options.gap) {
                        Text(verbatim: "\(options.gap) px").tag(options.gap)
                    }
                }
                ColorPicker("Background", selection: Binding(
                    get: { Color(nsColor: CaptureColor.nsColor(options.background) ?? .white) },
                    set: { options.background = CaptureColor.hex(NSColor($0)) }
                ), supportsOpacity: false)
                Picker("Align", selection: $options.align) {
                    Text(options.arrangement == .vertical ? LocalizedStringKey("Left") : LocalizedStringKey("Top")).tag(CombineLayout.Align.start)
                    Text("Center").tag(CombineLayout.Align.center)
                    Text(options.arrangement == .vertical ? LocalizedStringKey("Right") : LocalizedStringKey("Bottom")).tag(CombineLayout.Align.end)
                }
            } footer: {
                Label("Smaller images are aligned, not stretched. Each one stays a layer you can move in the editor.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(SettingsColor.page)
    }

    private func loadChosen() async {
        for candidate in chosen where images[candidate.id] == nil {
            if let image = await candidate.load() { images[candidate.id] = image }
        }
    }
}

extension CombineWindowController {
    /// Recent Captures (images only), none ticked.
    static func showRecentCaptures(appState: AppState) {
        let captures = CaptureCenter.shared.folder.recent(limit: 20).filter { !$0.isRecording }
        Task {
            var candidates: [CombineCandidate] = []
            for capture in captures {
                candidates.append(CombineCandidate(
                    id: capture.id.uuidString,
                    name: CaptureImageFiles.filename(for: capture.createdAt),
                    thumbnail: await CaptureCenter.shared.thumbnail(capture),
                    load: { CaptureCenter.shared.currentImage(capture.id) }
                ))
            }
            show(candidates: candidates, selected: [], appState: appState)
        }
    }

    /// A Library selection of images, all ticked.
    static func showRecords(_ records: [UploadRecord], appState: AppState) {
        let candidates = records.filter { $0.mimeType.hasPrefix("image/") }.prefix(CombineLayout.maxImages).map { record in
            CombineCandidate(id: record.id.uuidString, name: record.localFilename, thumbnail: nil, load: { await CaptureCombiner.image(for: record, uploads: appState.uploadManager) })
        }
        show(candidates: Array(candidates), selected: Set(candidates.map(\.id)), appState: appState)
    }

    /// The editor's image with files (picked or dropped), all ticked.
    static func showEditor(current: CGImage, name: String, files: [URL], appState: AppState) {
        Task {
            var candidates = [CombineCandidate(id: "current", name: name, thumbnail: current, load: { current })]
            for url in files.prefix(CombineLayout.maxImages - 1) {
                candidates.append(CombineCandidate(id: url.path, name: url.lastPathComponent,
                                                   thumbnail: await Task.detached { CaptureImageIO.thumbnail(url, maxPixels: 120) }.value,
                                                   load: { CaptureImageIO.load(url).flatMap(CaptureImageIO.normalized) }))
            }
            show(candidates: candidates, selected: Set(candidates.map(\.id)), appState: appState)
        }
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
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "Split Image")
        window.subtitle = "\(name) \u{00B7} \(image.width) \u{00D7} \(image.height) px"
        window.minSize = CGSize(width: 760, height: 480)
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
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                canvas
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.secondary.opacity(0.08))
                Divider()
                sidebar
                    .frame(width: 300)
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(parts.count < 2 ? LocalizedStringKey("Save to Folder\u{2026}") : LocalizedStringKey("Save \(parts.count) Files\u{2026}")) { finish(parts, false) }
                    .disabled(parts.count < 2)
                Button {
                    finish(parts, true)
                } label: {
                    Label("Upload as Gallery", systemImage: "arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .tint(AktarColor.signal)
                .keyboardShortcut(.defaultAction)
                .disabled(parts.count < 2)
            }
            .controlSize(.large)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 760, minHeight: 480)
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let fit = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                ForEach(xGuides.indices, id: \.self) { index in
                    guide(vertical: true, position: xGuides[index], length: size.height, span: size.width, label: nil) { value in
                        xGuides[index] = value
                    }
                }
                ForEach(yGuides.indices, id: \.self) { index in
                    guide(vertical: false, position: yGuides[index], length: size.width, span: size.height, label: String(localized: "cut \(index + 1)")) { value in
                        yGuides[index] = value
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sidebar: some View {
        Form {
            Section("Split") {
                Stepper(value: $rows, in: 1...CombineLayout.maxParts) {
                    LabeledContent("Rows") { Text(verbatim: "\(rows)") }
                }
                .onChange(of: rows) { yGuides = Self.even(rows) }
                Stepper(value: $columns, in: 1...CombineLayout.maxParts) {
                    LabeledContent("Columns") { Text(verbatim: "\(columns)") }
                }
                .onChange(of: columns) { xGuides = Self.even(columns) }
            }
            Section {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    HStack {
                        Text(verbatim: part.filename)
                            .font(AktarFont.mono)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(verbatim: "\(Int(part.rect.width)) \u{00D7} \(Int(part.rect.height))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Result")
            } footer: {
                Text("Drag the lines to move the cuts.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(SettingsColor.page)
    }

    /// A line across the image that can be dragged along `span`.
    private func guide(vertical: Bool, position: Double, length: CGFloat, span: CGFloat, label: String?, set: @escaping (Double) -> Void) -> some View {
        DashedLine(vertical: vertical)
            .stroke(AktarColor.signal, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            .frame(width: vertical ? 2 : length, height: vertical ? length : 2)
            .overlay(alignment: .trailing) {
                if let label, !vertical {
                    Text(verbatim: label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(AktarColor.signal, in: Capsule())
                        .fixedSize()
                        .padding(.trailing, 8)
                }
            }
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

/// A straight line through the middle of its frame, for a dashed stroke.
private struct DashedLine: Shape {
    let vertical: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if vertical {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
        return path
    }
}
