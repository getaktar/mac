import CoreGraphics

/// How wide `LibrarySidePanel`'s panel is for the width it has.
enum LibrarySidePanelWidth {
    static let compact: CGFloat = 260

    /// Nil: hidden behind the button.
    static func width(available: CGFloat, preferred: CGFloat, mainMinimum: CGFloat) -> CGFloat? {
        if available - preferred >= mainMinimum { return preferred }
        let narrow = min(preferred, compact)
        // A narrower main area is fine with the narrower panel.
        if available - narrow >= mainMinimum - 80 { return narrow }
        return nil
    }
}

/// How much of a Storage Map tile's label fits: both lines, the title
/// alone, or nothing (a sliver keeps only its color; hovering shows its name
/// and clicking it fills the side panel). Kept here with the other Library
/// layout sizes so the unit tests build it without the views.
enum StorageMapTileLabel: Equatable {
    case full, title, none

    static func fitting(_ size: CGSize) -> StorageMapTileLabel {
        if size.width >= 120, size.height >= 58 { return .full }
        if size.width >= 90, size.height >= 36 { return .title }
        return .none
    }
}
