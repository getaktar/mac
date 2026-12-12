import AppKit
import SwiftUI

/// Color roles of the Aktar design tokens. The roles are the same on every
/// platform; window, card and separator colors come from macOS itself.
///
/// The signal roles come from the system accent color: Aktar blue (#125EFE,
/// AccentColor in the asset catalog, with the exact token values) while the
/// accent is Multicolor, otherwise derived from the accent the user picked
/// so text keeps 4.5:1 (see AccentRoles). The colors are dynamic: they are
/// worked out again for each appearance and accent when they are drawn.
enum AktarColor {
    /// Primary buttons, selection, progress. Text on it uses `onSignal`.
    static let signal = dynamic("AktarSignal") { $0.fill }
    /// Text and icons on `signal`: white, or ink for light accents (orange,
    /// yellow, green) that can't reach 4.5:1 with white.
    static let onSignal = dynamic("AktarOnSignal") { $0.onFill }
    /// Links, active icons, "See All", on windows and cards.
    static let signalText = dynamic("AktarSignalText") { $0.text }
    /// Accent text on `signalSoft` (the "Default" badge and the like).
    static let signalTextOnSoft = dynamic("AktarSignalTextOnSoft") { $0.textOnSoft }
    /// The drop moment, selected rows, badge backgrounds: the accent at 10 %
    /// (light) or 18 % (dark) over the card.
    static let signalSoft = dynamic("AktarSignalSoft") { $0.soft }
    /// Focus rings: the accent itself (3:1 is enough for non-text).
    static let focusRing = Color(nsColor: .controlAccentColor)

    private static func dynamic(_ name: String, _ role: @escaping @Sendable (AccentRoles) -> NSColor) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name(name)) { appearance in
            role(AccentRoles(appearance: appearance))
        })
    }

    /// Link copied, connection test passed (text).
    static let success = Color("Success")
    /// The same state as an icon (brighter in light mode).
    static let successIcon = Color("SuccessIcon")
    /// Waiting for a connection, delete-after times (text).
    static let warning = Color("Warning")
    /// The same state as an icon (brighter in light mode).
    static let warningIcon = Color("WarningIcon")
    /// Failed, delete the remote file: text and icons.
    static let danger = Color("Danger")
    /// Fill of destructive buttons in both appearances (white text 5.6:1).
    static let dangerFill = Color("DangerFill")

    /// The logo gradient. Only for the logo, the app icon and the welcome
    /// window, never as a fill in the interface.
    static let spectrum = LinearGradient(
        colors: [
            Color(red: 0x62 / 255, green: 0xCC / 255, blue: 0xFF / 255),
            Color(red: 0x3D / 255, green: 0x7B / 255, blue: 0xFF / 255),
            Color(red: 0x8A / 255, green: 0x6B / 255, blue: 0xFF / 255),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Corner radii of the design tokens (macOS values, in points).
enum AktarRadius {
    /// Panel, window, sheet.
    static let surface: CGFloat = 12
    /// Drop area, settings group, destination card.
    static let card: CGFloat = 10
    /// Button, field, tile.
    static let control: CGFloat = 7
    /// Thumbnails.
    static let thumbnail: CGFloat = 6
    /// Groups in the destination form sheet.
    static let formGroup: CGFloat = 9
}

/// Spacing on the 4 pt grid.
enum AktarSpace {
    /// Icon to text.
    static let xs: CGFloat = 4
    /// Between controls.
    static let sm: CGFloat = 8
    /// Panel padding.
    static let md: CGFloat = 12
    /// Inside cards.
    static let lg: CGFloat = 16
    /// Sheet edges.
    static let xl: CGFloat = 20
    /// Between sections.
    static let xxl: CGFloat = 28
}

/// Type scale of the design tokens (SF Pro on macOS).
enum AktarFont {
    /// Window and detail titles: 17 bold.
    static let title = Font.system(size: 17, weight: .bold)
    /// Destination names and row titles: 13 semibold.
    static let rowTitle = Font.system(size: 13, weight: .semibold)
    /// Body text and row names: 13.
    static let body = Font.system(size: 13)
    /// Meta lines and hints: 11.
    static let meta = Font.system(size: 11)
    /// Section labels: 12 semibold.
    static let section = Font.system(size: 12, weight: .semibold)
    /// URLs and paths: SF Mono 11.
    static let mono = Font.system(size: 11, design: .monospaced)

    /// The destination form sheet uses three sizes only: 13 semibold for
    /// titles, 12 for everything else in the content, 11 for group titles,
    /// notes, small buttons and mono values.
    enum Sheet {
        static let title = Font.system(size: 13, weight: .semibold)
        static let body = Font.system(size: 12)
        static let small = Font.system(size: 11)
        static let groupTitle = Font.system(size: 11, weight: .semibold)
        static let mono = Font.system(size: 11, design: .monospaced)
    }
}

/// The signal colors for one appearance and the current system accent,
/// following the design's rules for macOS accent colors.
struct AccentRoles {
    var fill: NSColor
    var onFill: NSColor
    var text: NSColor
    var textOnSoft: NSColor
    var soft: NSColor

    static let ink = NSColor(srgbRed: 0x0A / 255, green: 0x0F / 255, blue: 0x2C / 255, alpha: 1)
    /// The lightest surface text sits on in dark mode (grouped cards,
    /// sheets), so the derived text colors hold on every dark surface.
    private static let darkCard = NSColor(srgbRed: 0x2D / 255, green: 0x2D / 255, blue: 0x30 / 255, alpha: 1)
    private static let aktarBlue = NSColor(srgbRed: 0x12 / 255, green: 0x5E / 255, blue: 0xFE / 255, alpha: 1)

    init(appearance: NSAppearance) {
        var accent = Self.aktarBlue
        appearance.performAsCurrentDrawingAppearance {
            accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? Self.aktarBlue
        }
        let dark = appearance.isDark
        self.init(accent: accent, card: dark ? Self.darkCard : .white, dark: dark)
    }

    init(accent: NSColor, card: NSColor, dark: Bool) {
        let alpha: CGFloat = dark ? 0.18 : 0.10
        soft = accent.withAlphaComponent(alpha)
        if accent.isClose(to: Self.aktarBlue) {
            // Multicolor: the token values as designed.
            fill = Self.aktarBlue
            onFill = .white
            text = dark ? NSColor(srgbRed: 0x6B / 255, green: 0x9B / 255, blue: 0xFF / 255, alpha: 1) : Self.aktarBlue
            textOnSoft = dark
                ? NSColor(srgbRed: 0x80 / 255, green: 0xA9 / 255, blue: 0xFF / 255, alpha: 1)
                : NSColor(srgbRed: 0x12 / 255, green: 0x5C / 255, blue: 0xF9 / 255, alpha: 1)
            return
        }
        // Fill: darken in 2 % steps until white reaches 4.5:1, at most 24 %;
        // past that keep the accent and put ink on it.
        var darkened: NSColor?
        for step in 0...12 {
            let candidate = accent.mixed(with: .black, by: CGFloat(step) * 0.02)
            if NSColor.white.contrast(with: candidate) >= 4.5 { darkened = candidate; break }
        }
        fill = darkened ?? accent
        onFill = darkened == nil ? Self.ink : .white
        // Text: darken (light) or lighten (dark) until 4.5:1 on the card and
        // on the soft tint over the card.
        // The soft tint is the harder background, so the one color that
        // passes there passes on the card too.
        let softOnCard = card.mixed(with: accent, by: alpha)
        textOnSoft = Self.readable(accent, on: softOnCard, dark: dark)
        text = textOnSoft
    }

    private static func readable(_ color: NSColor, on background: NSColor, dark: Bool) -> NSColor {
        for step in 0...40 {
            let candidate = color.mixed(with: dark ? .white : .black, by: CGFloat(step) * 0.02)
            if candidate.contrast(with: background) >= 4.5 { return candidate }
        }
        return dark ? .white : .black
    }
}

private extension NSColor {
    func mixed(with other: NSColor, by amount: CGFloat) -> NSColor {
        let a = usingColorSpace(.sRGB) ?? self
        let b = other.usingColorSpace(.sRGB) ?? other
        func mix(_ x: CGFloat, _ y: CGFloat) -> CGFloat { x + (y - x) * amount }
        return NSColor(srgbRed: mix(a.redComponent, b.redComponent), green: mix(a.greenComponent, b.greenComponent), blue: mix(a.blueComponent, b.blueComponent), alpha: 1)
    }

    /// WCAG relative luminance.
    var luminance: CGFloat {
        let c = usingColorSpace(.sRGB) ?? self
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
    }

    func contrast(with other: NSColor) -> CGFloat {
        let l1 = luminance, l2 = other.luminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    func isClose(to other: NSColor) -> Bool {
        let a = usingColorSpace(.sRGB) ?? self, b = other.usingColorSpace(.sRGB) ?? other
        return abs(a.redComponent - b.redComponent) < 0.01 && abs(a.greenComponent - b.greenComponent) < 0.01 && abs(a.blueComponent - b.blueComponent) < 0.01
    }
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua, .vibrantDark, .vibrantLight, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]).map {
            [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua].contains($0)
        } ?? false
    }
}

/// Reduce Motion (System Settings > Accessibility > Display): slides and
/// scrolls jump or fade instead. Views with an environment use
/// `accessibilityReduceMotion`; this is for actions outside a view body.
enum Motion {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// `animation`, or none when Reduce Motion is on.
    static func animation(_ animation: Animation = .default) -> Animation? {
        isReduced ? nil : animation
    }
}
