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
