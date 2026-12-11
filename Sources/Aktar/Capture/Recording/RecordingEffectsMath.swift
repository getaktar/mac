import CoreGraphics
import Foundation

/// The webcam bubble's size, shape and corner (docs/recording-tools.md,
/// part 2).
enum WebcamBubble {
    enum Size: String, CaseIterable, Identifiable, Sendable {
        case small, medium, large

        var id: String { rawValue }

        /// Points.
        var points: CGFloat {
            switch self {
            case .small: 160
            case .medium: 240
            case .large: 320
            }
        }

        var title: String {
            switch self {
            case .small: String(localized: "Small")
            case .medium: String(localized: "Medium")
            case .large: String(localized: "Large")
            }
        }
    }

    enum Shape: String, CaseIterable, Identifiable, Sendable {
        case round
        case roundedSquare

        var id: String { rawValue }

        var title: String {
            switch self {
            case .round: String(localized: "Round")
            case .roundedSquare: String(localized: "Rounded square")
            }
        }
    }

    enum Corner: String, CaseIterable, Sendable {
        case bottomLeft, bottomRight, topLeft, topRight
    }

    /// Space between the bubble and the area's edge.
    static let margin: CGFloat = 16

    /// Where the bubble goes (Cocoa coordinates, bottom-left origin) for a
    /// recorded `area` on a `screen` (its visible frame), and whether it is
    /// inside the area (so in the recording). An area under 3 times the
    /// bubble's size on either side gets it outside, beside the corner.
    static func frame(size: CGFloat, corner: Corner, area: CGRect, screen: CGRect) -> (frame: CGRect, inside: Bool) {
        let fits = area.width >= size * 3 && area.height >= size * 3
        let left = corner == .bottomLeft || corner == .topLeft
        let bottom = corner == .bottomLeft || corner == .bottomRight
        var origin: CGPoint
        if fits {
            origin = CGPoint(
                x: left ? area.minX + margin : area.maxX - margin - size,
                y: bottom ? area.minY + margin : area.maxY - margin - size
            )
        } else {
            // Beside the area on the corner's side, else on the other.
            let leftX = area.minX - margin - size
            let rightX = area.maxX + margin
            var x = left ? leftX : rightX
            if x < screen.minX || x + size > screen.maxX { x = left ? rightX : leftX }
            origin = CGPoint(x: x, y: bottom ? area.minY : area.maxY - size)
        }
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size)
        origin.y = min(max(origin.y, screen.minY), screen.maxY - size)
        let frame = CGRect(origin: origin, size: CGSize(width: size, height: size))
        return (frame, fits && area.contains(frame))
    }

    /// The area's corner nearest to a bubble dragged to `frame`.
    static func nearestCorner(of frame: CGRect, in area: CGRect) -> Corner {
        let left = frame.midX < area.midX
        let bottom = frame.midY < area.midY
        switch (left, bottom) {
        case (true, true): return .bottomLeft
        case (false, true): return .bottomRight
        case (true, false): return .topLeft
        case (false, false): return .topRight
        }
    }
}

/// Keystrokes as keycaps (docs/recording-tools.md, part 2 "Show
/// keystrokes"). No AppKit, so tested.
enum KeystrokeFormatter {
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        /// Every key; typed text grouped as words.
        case all
        /// Only keys with Command, Control or Option.
        case shortcuts

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "All keys")
            case .shortcuts: String(localized: "Only shortcuts")
            }
        }
    }

    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)
        static let function = Modifiers(rawValue: 16)

        /// The ones that make a shortcut.
        var isShortcut: Bool { !intersection([.control, .option, .command]).isEmpty }
    }

    /// In the order macOS menus show them.
    static func symbols(_ modifiers: Modifiers) -> [String] {
        var result: [String] = []
        if modifiers.contains(.control) { result.append("\u{2303}") }
        if modifiers.contains(.option) { result.append("\u{2325}") }
        if modifiers.contains(.shift) { result.append("\u{21E7}") }
        if modifiers.contains(.command) { result.append("\u{2318}") }
        return result
    }

    /// Keys with a name of their own (Carbon virtual key codes).
    static let namedKeys: [Int: String] = [
        36: "\u{21A9}", 76: "\u{2324}", 48: "\u{21E5}", 49: "Space", 51: "\u{232B}", 117: "\u{2326}",
        53: "esc", 123: "\u{2190}", 124: "\u{2192}", 125: "\u{2193}", 126: "\u{2191}",
        115: "\u{2196}", 119: "\u{2198}", 116: "\u{21DE}", 121: "\u{21DF}",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
        100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    /// Keys that end a typed word.
    static let wordBreaks: Set<Int> = [36, 76, 48, 53, 123, 124, 125, 126]

    /// The keycaps for one key press: modifiers then the key, e.g.
    /// `["⌘", "⇧", "4"]`. `character` is the key's character without any
    /// modifier (so ⇧4 shows 4, not $).
    static func keycaps(keyCode: Int, character: String?, modifiers: Modifiers) -> [String] {
        let key = namedKeys[keyCode] ?? character.map { $0.uppercased() } ?? "?"
        return symbols(modifiers) + [key]
    }

    /// Whether a key is shown at all in `mode`.
    static func shows(keyCode: Int, modifiers: Modifiers, mode: Mode) -> Bool {
        mode == .all || modifiers.isShortcut
    }

    /// Plain typing in `all` mode: a printable character with at most
    /// Shift.
    static func isTyping(keyCode: Int, typed: String?, modifiers: Modifiers) -> Bool {
        guard !modifiers.isShortcut, namedKeys[keyCode] == nil || keyCode == 49,
              let typed, typed.count == 1, let scalar = typed.unicodeScalars.first else { return false }
        return !CharacterSet.controlCharacters.contains(scalar)
    }
}

/// What the keystroke pill shows: the latest shortcut, or the word being
/// typed; it fades 1.5 s after the last key, unless modifiers are held.
struct KeystrokeDisplay: Equatable, Sendable {
    static let fadeAfter: TimeInterval = 1.5
    /// The longest typed text kept (older characters scroll off).
    static let maximumTyped = 24

    private(set) var text = ""
    private(set) var lastKeyAt: TimeInterval = -.infinity
    private(set) var heldModifiers: KeystrokeFormatter.Modifiers = []
    private var typing = false
    /// Secure input is on (a password field): keys aren't shown.
    var isSecure = false

    mutating func keyDown(keyCode: Int, character: String?, typed: String?, modifiers: KeystrokeFormatter.Modifiers, mode: KeystrokeFormatter.Mode, at time: TimeInterval) {
        guard !isSecure else { return }
        if mode == .all, KeystrokeFormatter.isTyping(keyCode: keyCode, typed: typed, modifiers: modifiers), let typed {
            let fresh = !typing || time - lastKeyAt > Self.fadeAfter
            text = fresh ? typed : text + typed
            if text.count > Self.maximumTyped { text = "\u{2026}" + String(text.suffix(Self.maximumTyped - 1)) }
            typing = true
            lastKeyAt = time
            return
        }
        guard KeystrokeFormatter.shows(keyCode: keyCode, modifiers: modifiers, mode: mode) else { return }
        typing = false
        text = KeystrokeFormatter.keycaps(keyCode: keyCode, character: character, modifiers: modifiers).joined(separator: " ")
        lastKeyAt = time
    }

    /// Modifiers pressed or let go.
    mutating func modifiersChanged(_ modifiers: KeystrokeFormatter.Modifiers, mode: KeystrokeFormatter.Mode, at time: TimeInterval) {
        heldModifiers = modifiers.intersection([.control, .option, .shift, .command])
        if !heldModifiers.isEmpty, mode == .all || heldModifiers.isShortcut {
            typing = false
        }
    }

    /// What to show at `time`: the held modifiers alone, the last key, or
    /// nothing once it faded.
    func visibleText(at time: TimeInterval) -> String? {
        if isSecure { return "\u{1F512}" }
        if time - lastKeyAt <= Self.fadeAfter, !text.isEmpty { return text }
        let held = KeystrokeFormatter.symbols(heldModifiers)
        if !held.isEmpty, heldModifiers.isShortcut || heldModifiers == .shift { return held.joined(separator: " ") }
        return nil
    }
}
