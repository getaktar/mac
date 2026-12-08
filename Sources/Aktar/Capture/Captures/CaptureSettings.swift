import Foundation

/// The Capture section's settings for Aktar's own capture
/// (docs/capture-editor.md, "Settings"). All app-level, in UserDefaults.
enum CaptureSettings {
    /// What happens once an area is taken, and what Enter does in the
    /// overlay's toolbar.
    enum AfterCapture: String, CaseIterable, Identifiable, Sendable {
        /// Today's behaviour: the capture goes up and its link is copied.
        case upload
        /// The quick access card in the bottom-left corner.
        case quickAccess
        /// The editor opens.
        case editor

        var id: String { rawValue }

        var title: String {
            switch self {
            case .upload: String(localized: "Upload right away")
            case .quickAccess: String(localized: "Show the quick access overlay")
            case .editor: String(localized: "Open the editor")
            }
        }
    }

    static let afterCaptureKey = "captureAfter"
    static let delayKey = "captureDelay"
    static let retentionKey = "captureRetentionDays"
    static let windowShadowKey = "captureWindowShadow"
    static let sensitiveCheckKey = "checkSensitiveInfo"

    static var afterCapture: AfterCapture {
        get { UserDefaults.standard.string(forKey: afterCaptureKey).flatMap(AfterCapture.init(rawValue:)) ?? .upload }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: afterCaptureKey) }
    }

    /// Seconds before the stills are taken: 0 (default), 3, 5 or 10.
    static let delays = [0, 3, 5, 10]

    static var delay: Int {
        get { normalizedDelay(UserDefaults.standard.integer(forKey: delayKey)) }
        set { UserDefaults.standard.set(normalizedDelay(newValue), forKey: delayKey) }
    }

    /// Anything else (a hand-edited value) reads as no delay.
    static func normalizedDelay(_ value: Int) -> Int {
        delays.contains(value) ? value : 0
    }

    /// "Keep captures for": 7, 30 (default), 90 days, or 0 for forever.
    static let retentionChoices = [7, 30, 90, 0]

    static var retentionDays: Int {
        get { normalizedRetention(UserDefaults.standard.object(forKey: retentionKey) as? Int) }
        set { UserDefaults.standard.set(normalizedRetention(newValue), forKey: retentionKey) }
    }

    static func normalizedRetention(_ value: Int?) -> Int {
        guard let value, retentionChoices.contains(value) else { return 30 }
        return value
    }

    /// A window taken by clicking it keeps its shadow, as macOS's own tool
    /// does; on by default.
    static var includeWindowShadow: Bool {
        get { UserDefaults.standard.object(forKey: windowShadowKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: windowShadowKey) }
    }

    /// "Check for sensitive info before uploading"; on by default.
    static var checksSensitiveInfo: Bool {
        get { UserDefaults.standard.object(forKey: sensitiveCheckKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: sensitiveCheckKey) }
    }
}
