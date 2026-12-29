import AppKit
import Observation
import SwiftUI

/// Step capture (docs/capture-editor.md, "Step capture"): Start Steps
/// begins a session in which every Aktar capture is a step instead of an
/// upload, listed in a small floating window (thumbnail, caption, reorder,
/// delete, Edit). Finish asks for the guide's title and uploads the steps
/// as one numbered gallery with the captions as notes.
@MainActor
@Observable
final class StepSession {
    static let shared = StepSession()

    struct Step: Identifiable, Equatable {
        let id: UUID
        /// The capture in the captures folder.
        let captureID: UUID
        var caption = ""
        /// Bumped when the capture was edited, so the thumbnail reloads.
        var revision = 0
    }

    private(set) var isActive = false
    var steps: [Step] = []
    @ObservationIgnored weak var appState: AppState?
    @ObservationIgnored private var window: NSPanel?
    @ObservationIgnored private var editObserver: Any?

    // MARK: - Session

    func start() {
        guard !isActive else {
            showList()
            return
        }
        isActive = true
        steps = []
        showList()
        editObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            // An editor closed: its capture may look different now.
            MainActor.assumeIsolated {
                guard let self else { return }
                for index in self.steps.indices { self.steps[index].revision += 1 }
            }
        }
    }

    /// Start Steps, or Finish when a session runs (the shortcut).
    func toggle() {
        if isActive { finish() } else { start() }
    }

    func add(_ captureID: UUID) {
        if !isActive { start() }
        steps.append(Step(id: UUID(), captureID: captureID))
        showList()
    }

    func remove(_ step: Step) {
        steps.removeAll { $0.id == step.id }
    }

    func move(from source: IndexSet, to destination: Int) {
        steps.move(fromOffsets: source, toOffset: destination)
    }

    func move(_ step: Step, by offset: Int) {
        guard let index = steps.firstIndex(of: step) else { return }
        let target = index + offset
        guard steps.indices.contains(target) else { return }
        steps.swapAt(index, target)
    }

    func edit(_ step: Step) {
        CaptureCenter.shared.edit(step.captureID)
    }

    /// Another capture for the session.
    func captureNext() {
        guard let appState else { return }
        AktarCapture.start(paste: nil, appState: appState)
    }

    /// Ends the session without uploading (the captures stay in the
    /// captures folder).
    func discard() {
        if !steps.isEmpty {
            let alert = NSAlert()
            alert.messageText = String(localized: "Discard these steps?")
            alert.informativeText = String(localized: "Nothing is uploaded. The captures stay in Recent Captures.")
            alert.addButton(withTitle: String(localized: "Discard"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        end()
    }

    private func end() {
        isActive = false
        steps = []
        window?.orderOut(nil)
        window = nil
        if let editObserver { NotificationCenter.default.removeObserver(editObserver) }
        editObserver = nil
    }

    // MARK: - Finish

    /// Asks for the title (default "Steps <date>") and whether to copy the
    /// Markdown, then uploads the steps as one guide.
    func finish() {
        guard let appState else { return }
        guard !steps.isEmpty else {
            end()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "Upload \(steps.count) steps as a guide")
        alert.informativeText = appState.uploadManager.stepsDestination?.writesSharePages == true
            ? String(localized: "One page with every step, numbered, its caption under it. Its link is copied.")
            : String(localized: "This destination doesn\u{2019}t make share pages, so the steps\u{2019} links are copied together instead of one page.")
        let field = NSTextField(string: StepsGuide.defaultTitle())
        field.placeholderString = String(localized: "Title")
        let markdown = NSButton(checkboxWithTitle: String(localized: "Copy as Markdown"), target: nil, action: nil)
        markdown.state = UserDefaults.standard.bool(forKey: Self.markdownKey) ? .on : .off
        // Plain frames: NSAlert sizes its accessory view by its frame, and a
        // stack view laid out by constraints there lost the checkbox.
        markdown.sizeToFit()
        let accessory = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 24 + 8 + markdown.frame.height))
        field.frame = CGRect(x: 0, y: accessory.frame.height - 24, width: 300, height: 24)
        markdown.frame.origin = .zero
        accessory.addSubview(field)
        accessory.addSubview(markdown)
        alert.accessoryView = accessory
        alert.addButton(withTitle: String(localized: "Upload"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let copyMarkdown = markdown.state == .on
        UserDefaults.standard.set(copyMarkdown, forKey: Self.markdownKey)
        let guide = StepsGuide(title: field.stringValue, notes: steps.map(\.caption), copyMarkdown: copyMarkdown)
        var inputs: [UploadInput] = []
        for step in steps {
            guard let capture = CaptureCenter.shared.capture(step.captureID),
                  let input = CaptureCenter.uploadInput(from: capture.currentImageURL, captureID: step.captureID, date: capture.createdAt) else { continue }
            inputs.append(input)
        }
        end()
        guard !inputs.isEmpty else {
            NSSound.beep()
            return
        }
        appState.uploadManager.uploadSteps(inputs, guide: guide)
    }

    static let markdownKey = "stepsCopyMarkdown"

    // MARK: - The list

    func showList() {
        if let window {
            window.orderFrontRegardless()
            return
        }
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 340, height: 460),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = String(localized: "Steps")
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Not in the captures themselves.
        panel.sharingType = .none
        panel.minSize = CGSize(width: 300, height: 240)
        panel.contentView = NSHostingView(rootView: StepListView(session: self))
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: screen.maxX - 360, y: screen.maxY - 480))
        }
        panel.orderFrontRegardless()
        window = panel
    }
}

extension UploadManager {
    /// Where Finish sends the steps: where "Use for" sends a capture.
    var stepsDestination: DestinationConfig? {
        let probe = UploadInput(fileURL: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("steps-probe.png"),
                                originalFilename: "Screenshot.png", source: .capture)
        return routedDestination(for: probe) ?? destinationStore.defaultDestination
    }
}

/// The floating step list.
private struct StepListView: View {
    @Bindable var session: StepSession

    var body: some View {
        VStack(spacing: 0) {
            if session.steps.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "list.number").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("Every capture is added here as a step until you finish.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .padding()
            } else {
                List {
                    ForEach(Array(session.steps.enumerated()), id: \.element.id) { index, step in
                        StepRow(session: session, step: step, number: index + 1, isFirst: index == 0, isLast: index == session.steps.count - 1)
                    }
                    .onMove { session.move(from: $0, to: $1) }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
            Button {
                session.captureNext()
            } label: {
                Label("Capture Step", systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .foregroundStyle(.secondary)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4])).foregroundStyle(.tertiary))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(10)
            Divider()
            HStack {
                Button("Discard") { session.discard() }
                Spacer()
                Button("Upload Guide\u{2026}") { session.finish() }
                    .buttonStyle(.borderedProminent)
                    .tint(AktarColor.signal)
                    .keyboardShortcut(.defaultAction)
                    .disabled(session.steps.isEmpty)
            }
            .controlSize(.large)
            .padding(10)
        }
    }
}

private struct StepRow: View {
    let session: StepSession
    let step: StepSession.Step
    let number: Int
    let isFirst: Bool
    let isLast: Bool
    @State private var caption = ""
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(verbatim: "\(number)")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(minWidth: 22, minHeight: 22)
                .background(Circle().fill(AktarColor.signal))
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                } else {
                    Color.secondary.opacity(0.15)
                }
            }
            .frame(width: 72, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 4) {
                TextField("Caption", text: $caption)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: caption) { _, value in
                        if let index = session.steps.firstIndex(where: { $0.id == step.id }) {
                            session.steps[index].caption = StepsGuide.caption(value)
                        }
                    }
                HStack(spacing: 6) {
                    Button("Edit") { session.edit(step) }
                    Button { session.move(step, by: -1) } label: { Image(systemName: "arrow.up") }
                        .disabled(isFirst)
                        .help("Move Up")
                    Button { session.move(step, by: 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(isLast)
                        .help("Move Down")
                    Button { session.remove(step) } label: { Image(systemName: "trash") }
                        .help("Delete")
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
        .onAppear { caption = step.caption }
        .task(id: step.revision) { await loadThumbnail() }
    }

    private func loadThumbnail() async {
        guard let capture = CaptureCenter.shared.capture(step.captureID),
              let image = await CaptureCenter.shared.thumbnail(capture), !Task.isCancelled else { return }
        thumbnail = NSImage(cgImage: image, size: .zero)
    }
}
