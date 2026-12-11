import AppKit
import SwiftUI

/// The sheet for an image with something sensitive in it: the image with
/// each find boxed and numbered, a row per find with its own Blur box,
/// and Blur and Upload for the ticked ones.
@MainActor
enum SensitiveImageReview {
    enum Choice {
        case blur(Set<Int>)
        case editor
        case uploadAnyway
        case cancel
    }

    static func run(input: UploadInput, finding: SensitiveCheck.Finding) -> Choice {
        let image = CaptureImageIO.load(input.fileURL)
        var choice: Choice = .cancel
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 500, height: 460), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        let view = SensitiveImageReviewView(image: image, finding: finding) { result in
            choice = result
            NSApp.stopModal()
        }
        let hosting = NSHostingView(rootView: view)
        panel.contentView = hosting
        panel.setContentSize(hosting.fittingSize)
        panel.center()
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return choice
    }
}

private struct SensitiveImageReviewView: View {
    let image: CGImage?
    let finding: SensitiveCheck.Finding
    let finish: (SensitiveImageReview.Choice) -> Void
    @State private var selected: Set<Int>

    init(image: CGImage?, finding: SensitiveCheck.Finding, finish: @escaping (SensitiveImageReview.Choice) -> Void) {
        self.image = image
        self.finding = finding
        self.finish = finish
        _selected = State(initialValue: Set(finding.boxes.indices))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(AktarColor.warning)
                        .frame(width: 32, height: 32)
                        .background(AktarColor.warning.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                    Text("Possible secrets in this screenshot")
                        .font(.title3.weight(.semibold))
                }
                Text("Found on this Mac before uploading. Nothing has been sent yet.")
                    .foregroundStyle(.secondary)
                preview
                rows
            }
            .padding(24)
            Divider()
            HStack {
                Button("Upload Anyway") { finish(.uploadAnyway) }
                Button("Review in Editor") { finish(.editor) }
                    .buttonStyle(.link)
                    .padding(.leading, 6)
                Spacer()
                Button("Cancel", role: .cancel) { finish(.cancel) }
                    .keyboardShortcut(.cancelAction)
                Button("Blur and Upload") { finish(.blur(selected)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 500)
        .background(SettingsColor.page)
    }

    private var preview: some View {
        ZStack {
            if let image {
                let size = CGSize(width: image.width, height: image.height)
                let fit = min(452 / size.width, 180 / size.height)
                let shown = CGSize(width: size.width * fit, height: size.height * fit)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: shown.width, height: shown.height)
                    .overlay(alignment: .topLeading) {
                        ForEach(Array(finding.boxes.enumerated()), id: \.offset) { index, box in
                            let rect = CGRect(x: box.minX * fit, y: box.minY * fit, width: max(box.width * fit, 6), height: max(box.height * fit, 6))
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.red.opacity(selected.contains(index) ? 0.25 : 0.05))
                                .strokeBorder(Color.red, lineWidth: 1.5)
                                .frame(width: rect.width, height: rect.height)
                                .overlay(alignment: .topTrailing) {
                                    badge(index).offset(x: 9, y: -9)
                                }
                                .offset(x: rect.minX, y: rect.minY)
                        }
                    }
            } else {
                Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .background(Color(white: 0.1), in: RoundedRectangle(cornerRadius: AktarRadius.card))
    }

    private var rows: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(finding.kinds.enumerated()), id: \.offset) { index, kind in
                    if index > 0 { Divider().padding(.leading, 12) }
                    HStack(spacing: 12) {
                        badge(index)
                        Text(kind.category.title)
                            .frame(width: 130, alignment: .leading)
                        Text(finding.previews.indices.contains(index) ? finding.previews[index] : "")
                            .font(AktarFont.mono)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Toggle("Blur", isOn: Binding(
                            get: { selected.contains(index) },
                            set: { on in if on { selected.insert(index) } else { selected.remove(index) } }
                        ))
                        .toggleStyle(.checkbox)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
        }
        .frame(maxHeight: 150)
        .fixedSize(horizontal: false, vertical: true)
        .background(.background, in: RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(.separator))
    }

    private func badge(_ index: Int) -> some View {
        Text("\(index + 1)")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 18, height: 18)
            .background(Color.red, in: Circle())
    }
}
