import AppKit
import Observation
import SwiftUI

/// What Copy Text from Screen or Read QR Code found, shown in a card in the
/// bottom-right corner (docs/text-from-screen.md, docs/qr-from-screen.md).
/// The card floats without taking Aktar to the front, so a paste goes to
/// the app the text was read from. It's hidden from screenshots and
/// recordings, since the text may hold a secret.
enum ScreenReadResult {
    /// Text was read and is on the clipboard already.
    case text(rows: [[TextRecognition.Piece]])
    /// QR codes, copied or opened only when the user picks it.
    case qrCodes([String])
    /// Nothing found: a title and a hint.
    case nothing(title: String, hint: String)
}

@MainActor
@Observable
final class ScreenReadResultModel {
    let result: ScreenReadResult
    /// The format the text is on the clipboard in (text only).
    private(set) var format: TextRecognition.Format

    init(result: ScreenReadResult, format: TextRecognition.Format) {
        self.result = result
        self.format = format
    }

    /// What Copy takes: the text in its format, or every code, one per line.
    var copyText: String {
        switch result {
        case .text(let rows): TextRecognition.format(rows, as: format)
        case .qrCodes(let codes): codes.joined(separator: "\n")
        case .nothing: ""
        }
    }

    /// Only the start is shown; Copy takes all of it.
    var preview: String {
        let text = copyText
        return text.count > 4000 ? String(text.prefix(4000)) + "\u{2026}" : text
    }

    /// One web link (http or https) the card may offer to open.
    var link: URL? {
        guard case .qrCodes(let codes) = result, codes.count == 1 else { return nil }
        return QRPayloads.webLink(codes[0])
    }

    /// Changes this copy's format and puts it on the clipboard again. The
    /// format in Settings stays as it is.
    func setFormat(_ format: TextRecognition.Format) {
        guard format != self.format else { return }
        self.format = format
        ClipboardService.copy(copyText)
    }
}

@MainActor
final class ScreenReadResultCard {
    static let shared = ScreenReadResultCard()
    /// Text and "nothing found" hide on their own; QR codes wait for a
    /// choice, as nothing is copied yet.
    static let hideAfter: TimeInterval = 8
    static let width: CGFloat = 360

    private var panel: QuickAccessPanel?
    private var hideTask: Task<Void, Never>?
    private var isHovered = false
    private var waitsForChoice = false

    private init() {}

    func show(_ result: ScreenReadResult) {
        close()
        let model = ScreenReadResultModel(result: result, format: .current)
        let view = ScreenReadResultView(model: model, card: self)
        let hosting = NSHostingView(rootView: view)
        let size = CGSize(width: Self.width, height: hosting.fittingSize.height)
        hosting.frame = CGRect(origin: .zero, size: size)
        let panel = QuickAccessPanel(contentRect: CGRect(origin: .zero, size: size))
        panel.contentView = hosting
        panel.sharingType = .none
        panel.onEscape = { [weak self] in self?.close() }

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: visible.maxX - size.width - 16, y: visible.minY + 16))
        }
        self.panel = panel
        isHovered = false
        if case .qrCodes = result {
            waitsForChoice = true
            // Key so Return opens the link and Esc closes; the panel doesn't
            // bring Aktar to the front.
            panel.makeKeyAndOrderFront(nil)
        } else {
            waitsForChoice = false
            panel.orderFrontRegardless()
            restartTimer()
        }
        NSAccessibility.post(element: panel, notification: .created)
    }

    func setHovered(_ hovered: Bool) {
        isHovered = hovered
        if hovered {
            hideTask?.cancel()
            panel?.makeKey()
        } else {
            restartTimer()
        }
    }

    private func restartTimer() {
        hideTask?.cancel()
        guard !isHovered, !waitsForChoice else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.hideAfter))
            guard !Task.isCancelled, let self, !self.isHovered else { return }
            self.close()
        }
    }

    func close() {
        hideTask?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct ScreenReadResultView: View {
    let model: ScreenReadResultModel
    let card: ScreenReadResultCard
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !model.preview.isEmpty {
                ScrollView {
                    Text(verbatim: model.preview)
                        .font(AktarFont.Sheet.mono)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 120)
                .background(RoundedRectangle(cornerRadius: AktarRadius.control).fill(SettingsColor.card))
                .overlay(RoundedRectangle(cornerRadius: AktarRadius.control).strokeBorder(SettingsColor.line))
            }
            footer
        }
        .padding(14)
        .frame(width: ScreenReadResultCard.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: AktarRadius.surface).fill(SettingsColor.page))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.surface).strokeBorder(SettingsColor.line))
        .clipShape(RoundedRectangle(cornerRadius: AktarRadius.surface))
        .onHover { card.setHovered($0) }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isNothing ? AktarColor.warningIcon : AktarColor.signal)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: AktarRadius.control)
                    .fill(isNothing ? AktarColor.warning.opacity(0.14) : AktarColor.signalSoft))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(AktarFont.rowTitle)
                if let subtitle {
                    Text(verbatim: subtitle)
                        .font(AktarFont.meta)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button { card.close() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel(Text("Close"))
        }
    }

    @ViewBuilder
    private var footer: some View {
        switch model.result {
        case .text:
            HStack(spacing: 8) {
                Picker("Copy text as", selection: Binding(get: { model.format }, set: { model.setFormat($0) })) {
                    Text("Plain Text").tag(TextRecognition.Format.plain)
                    Text("Markdown").tag(TextRecognition.Format.markdown)
                    Text("JSON").tag(TextRecognition.Format.json)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                Button {
                    ClipboardService.copy(model.copyText)
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .controlSize(.small)
            }
        case .qrCodes:
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Copy") {
                    ClipboardService.copy(model.copyText)
                    card.close()
                }
                .keyboardShortcut(model.link == nil ? .defaultAction : nil)
                if let link = model.link {
                    Button("Open Link") {
                        NSWorkspace.shared.open(link)
                        card.close()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        case .nothing:
            EmptyView()
        }
    }

    private var isNothing: Bool {
        if case .nothing = model.result { return true }
        return false
    }

    private var symbol: String {
        switch model.result {
        case .text: "text.viewfinder"
        case .qrCodes: "qrcode.viewfinder"
        case .nothing: "exclamationmark.magnifyingglass"
        }
    }

    private var title: String {
        switch model.result {
        case .text: String(localized: "Text copied")
        case .qrCodes(let codes): codes.count == 1 ? String(localized: "QR code") : String(localized: "\(codes.count) QR codes")
        case .nothing(let title, _): title
        }
    }

    private var subtitle: String? {
        switch model.result {
        case .text(let rows):
            rows.count == 1
                ? String(localized: "1 line from the screen is on the clipboard.")
                : String(localized: "\(rows.count) lines from the screen are on the clipboard.")
        case .qrCodes:
            model.link?.host()
        case .nothing(_, let hint):
            hint
        }
    }
}
