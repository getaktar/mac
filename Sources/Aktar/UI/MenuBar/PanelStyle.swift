import SwiftUI
import AppKit

/// The menu bar panel's surfaces (light / dark): the panel itself, the
/// white cards on it, hairlines and the grey fill of its buttons.
enum PanelColor {
    static let background = adaptive(light: NSColor(srgbRed: 0xF3 / 255, green: 0xF3 / 255, blue: 0xF5 / 255, alpha: 1),
                                      dark: NSColor(srgbRed: 0x2A / 255, green: 0x2A / 255, blue: 0x2D / 255, alpha: 1))
    static let card = adaptive(light: .white, dark: NSColor(white: 1, alpha: 0.06))
    static let line = adaptive(light: NSColor(white: 0, alpha: 0.10), dark: NSColor(white: 1, alpha: 0.10))
    static let fill = adaptive(light: NSColor(white: 0, alpha: 0.07), dark: NSColor(white: 1, alpha: 0.12))
    static let fillPressed = adaptive(light: NSColor(white: 0, alpha: 0.13), dark: NSColor(white: 1, alpha: 0.18))
    static let dropzone = adaptive(light: NSColor(white: 0, alpha: 0.04), dark: NSColor(white: 1, alpha: 0.04))
    static let hover = adaptive(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.07))

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

/// "Copy", "Retry", "Pause ▾": 24 pt high, grey fill, 11 pt semibold.
struct PanelPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: AktarRadius.control)
                    .fill(configuration.isPressed ? PanelColor.fillPressed : PanelColor.fill)
            )
            .contentShape(RoundedRectangle(cornerRadius: AktarRadius.control))
    }
}

/// A 24 pt icon button (•••, ⚙, ✕) that shows a fill on hover.
struct PanelIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PanelIconLabel(isPressed: configuration.isPressed) { configuration.label }
    }
}

struct PanelIconLabel<Label: View>: View {
    var isPressed = false
    @ViewBuilder var label: () -> Label
    @State private var hovering = false

    var body: some View {
        label()
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(
                RoundedRectangle(cornerRadius: AktarRadius.control)
                    .fill(isPressed ? PanelColor.fill : hovering ? PanelColor.hover : .clear)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// The dropzone's Paste / Browse / Capture / Record tiles.
struct PanelTileButtonStyle: ButtonStyle {
    var iconColor: Color = .primary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(PanelTileLabelStyle(iconColor: iconColor))
            .frame(maxWidth: .infinity)
            .frame(height: 52)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(configuration.isPressed ? PanelColor.fillPressed : PanelColor.fill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct PanelTileLabelStyle: LabelStyle {
    let iconColor: Color

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) {
            configuration.icon
                .font(.system(size: 16))
                .foregroundStyle(iconColor)
                .frame(height: 18)
            configuration.title
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 4)
        }
    }
}

/// A white card with a hairline border: the destination card and the
/// status strips.
struct PanelCard: ViewModifier {
    var radius: CGFloat = AktarRadius.card

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius).fill(PanelColor.card))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(PanelColor.line))
    }
}

extension View {
    func panelCard(radius: CGFloat = AktarRadius.card) -> some View {
        modifier(PanelCard(radius: radius))
    }

    /// A Menu whose label is drawn as given, without the system's button
    /// look or its arrow.
    func panelMenuLook() -> some View {
        self.menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
    }
}

/// One line in a status strip under the dropzone: an icon, the text and
/// the strip's buttons (Watching, Recording, Steps, waiting for a tool).
struct PanelStrip<Icon: View, Actions: View>: View {
    let text: String
    var detail: String?
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            icon()
                .font(.system(size: 13))
                .frame(width: 16)
            HStack(spacing: 4) {
                Text(verbatim: text)
                    .foregroundStyle(.primary)
                if let detail {
                    Text(verbatim: "\u{00B7} \(detail)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
            .lineLimit(1)
            .truncationMode(.tail)
            .help(text)
            Spacer(minLength: 4)
            actions()
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 34)
        .panelCard(radius: 8)
    }
}

/// The panel's file thumbnail: the image when there is one, otherwise the
/// file kind's symbol on a light tile.
struct PanelThumbnail: View {
    let image: NSImage?
    let filename: String
    var dimmed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                PanelColor.card
                    .overlay(
                        Image(systemName: FileKindIcon.symbolName(for: filename))
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: AktarRadius.thumbnail))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.thumbnail).strokeBorder(PanelColor.line, lineWidth: image == nil ? 1 : 0))
        .opacity(dimmed ? 0.55 : 1)
    }
}

/// The SF Symbol for a destination's provider tile.
enum ProviderSymbol {
    static func name(for preset: ProviderPreset) -> String {
        switch preset {
        case .cloudflareR2, .amazonS3, .backblazeB2, .digitalOceanSpaces, .minIO, .customS3, .pcloud, .nextcloud:
            return "cloud"
        case .webdav, .sftp, .ftp, .ftps, .scp:
            return "server.rack"
        case .customHTTP:
            return "network"
        case .github:
            return "chevron.left.forwardslash.chevron.right"
        case .immich:
            return "photo.on.rectangle"
        case .localFolder:
            return "folder"
        }
    }
}
