import SwiftUI

/// The Settings sidebar, laid out like System Settings: Destinations as a
/// card on top, then the other pages in groups. A page shows its most used
/// settings and links (">") to inner pages for the rest.
enum SettingsTab: String, CaseIterable, Identifiable {
    case destinations
    case screenshots
    case recording
    case shortcuts
    case uploads
    case watchedFolders
    case library
    case sync
    case privacy
    case general
    case integrations
    case about

    var id: String { rawValue }

    /// A tab asked for by name (`AppState.openSettings(tab:)`); "output",
    /// the page before Uploads & Links, still opens it.
    init?(requested raw: String) {
        self.init(rawValue: raw == "output" ? SettingsTab.uploads.rawValue : raw)
    }

    var title: LocalizedStringKey {
        switch self {
        case .destinations: "Destinations"
        case .screenshots: "Screenshots"
        case .recording: "Screen Recording"
        case .shortcuts: "Shortcuts"
        case .uploads: "Uploads & Links"
        case .watchedFolders: "Watched Folders"
        case .library: "Library"
        case .sync: "Sync"
        case .privacy: "Privacy & Security"
        case .general: "General"
        case .integrations: "Integrations"
        case .about: "About"
        }
    }

    var symbolName: String {
        switch self {
        case .destinations: "cloud.fill"
        case .screenshots: "camera.viewfinder"
        case .recording: "record.circle"
        case .shortcuts: "command"
        case .uploads: "link"
        case .watchedFolders: "eye.fill"
        case .library: "photo.on.rectangle.angled"
        case .sync: "arrow.triangle.2.circlepath"
        case .privacy: "hand.raised.fill"
        case .general: "gearshape.fill"
        case .integrations: "puzzlepiece.extension.fill"
        case .about: "info.circle.fill"
        }
    }

    /// The tile behind the sidebar icon, as in System Settings.
    var tint: Color {
        switch self {
        case .general, .about, .shortcuts: Color(red: 0.55, green: 0.55, blue: 0.58)
        case .destinations: Color(red: 0.0, green: 0.48, blue: 1.0)
        case .screenshots: Color(red: 0.35, green: 0.34, blue: 0.84)
        case .recording: Color(red: 0.95, green: 0.27, blue: 0.23)
        case .uploads: Color(red: 1.0, green: 0.45, blue: 0.10)
        case .watchedFolders: Color(red: 0.07, green: 0.65, blue: 0.62)
        case .library: Color(red: 0.95, green: 0.62, blue: 0.08)
        case .sync: Color(red: 0.60, green: 0.35, blue: 0.85)
        case .privacy: Color(red: 0.16, green: 0.42, blue: 0.95)
        case .integrations: Color(red: 0.20, green: 0.68, blue: 0.40)
        }
    }

    /// What the sidebar search finds this page by: its own title and the
    /// settings on it (keys of Localizable.xcstrings, looked up in the
    /// app's language).
    private var searchKeys: [String] {
        switch self {
        case .destinations:
            ["Destinations", "Add Destination", "Set Up Cloudflare R2\u{2026}", "Import from ShareX", "Use For", "Default"]
        case .screenshots:
            ["Screenshots", "Capture with", "After a capture", "Capture delay", "Keep captures for", "Include window shadow", "Copy text from screen", "Read QR code", "Steps", "CleanShot X", "Shottr", "Flameshot", "macshot"]
        case .recording:
            ["Screen Recording", "Video format", "Frame rate", "Quality", "Microphone", "Record system audio", "Webcam", "Show clicks", "Show keystrokes", "Upload while recording", "GIF", "Show the cursor"]
        case .shortcuts:
            ["Shortcuts", "Paste & upload from anywhere", "Capture and upload", "Record screen", "Undo the last upload", "Rename and upload clipboard"]
        case .uploads:
            ["Uploads & Links", "Copied link format", "Format", "Markdown", "HTML", "Custom template", "Holding Shift copies", "Show notification after upload", "Close popover after upload", "Copy the link right away", "Reuse links for duplicate files", "Check shared links daily"]
        case .watchedFolders:
            ["Watched Folders", "Pause on battery power"]
        case .library:
            ["Library", "Library opens in", "Search Text in Images", "Transcripts", "Thumbnails"]
        case .sync:
            ["Sync", "History Sync", "Devices"]
        case .privacy:
            ["Privacy & Security", "Check for sensitive info before uploading", "Permissions", "Screen Recording", "Accessibility", "VirusTotal", "File Requests"]
        case .general:
            ["General", "App language", "Open at login", "Show Dock icon", "Updates"]
        case .integrations:
            ["Integrations", "Finder", "Shortcuts App", "App Plugins", "Raycast", "VS Code", "Obsidian", "JetBrains", "Logseq", "Joplin", "AI Tools and Command Line", "Aktar CLI", "MCP", "Claude Code", "Codex", "Cursor", "Allow local connections", "Local API", "Port", "API Tokens", "Access Log"]
        case .about:
            ["About", "Version"]
        }
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return searchKeys.contains { key in
            String(localized: String.LocalizationValue(key)).localizedStandardContains(query)
                || key.localizedStandardContains(query)
        }
    }
}

/// The sidebar groups below the Destinations card.
enum SettingsTabGroup: CaseIterable, Identifiable {
    case capture
    case sharing
    case data
    case app

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .capture: "Capturing"
        case .sharing: "Sharing"
        case .data: "Your Data"
        case .app: "App"
        }
    }

    var tabs: [SettingsTab] {
        switch self {
        case .capture: [.screenshots, .recording, .shortcuts]
        case .sharing: [.uploads, .watchedFolders]
        case .data: [.library, .sync, .privacy]
        case .app: [.general, .integrations, .about]
        }
    }
}

/// An inner page, opened from a ">" row on a Settings page.
enum SettingsSubpage: String, Hashable, Identifiable {
    case captureOptions
    case copyText
    case readQRCode
    case steps
    case recordingVideo
    case recordingGIF
    case recordingEffects
    case localAPI

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .captureOptions: "Capture Options"
        case .copyText: "Copy Text from Screen"
        case .readQRCode: "Read QR Code"
        case .steps: "Step-by-Step Guides"
        case .recordingVideo: "Video"
        case .recordingGIF: "GIF"
        case .recordingEffects: "Webcam and Effects"
        case .localAPI: "Port and API Tokens"
        }
    }

    /// The explanation in the card on top of the page.
    var info: LocalizedStringKey {
        switch self {
        case .captureOptions:
            "Drag an area or click a window. F takes the whole screen, R the last area again, C copies the color under the cursor, M measures, the arrows nudge the area, Esc cancels."
        case .copyText:
            "Select an area and its text is copied, read on this Mac. Nothing is uploaded."
        case .readQRCode:
            "Select an area with a QR code in it. Aktar shows what it says, with Open Link for a web link and Copy. Nothing is uploaded."
        case .steps:
            "Starts a step-by-step guide: every capture becomes a numbered step with a caption. Press it again to finish and upload the guide as one page."
        case .recordingVideo:
            "How recordings are encoded, and when they go up."
        case .recordingGIF:
            "Frame rate, size and quality of GIFs made from a recording."
        case .recordingEffects:
            "Your camera, clicks, the cursor and the keys you press, drawn into the recording."
        case .localAPI:
            "For apps that connect to Aktar on this Mac: the port, a token for each app and a log of their requests."
        }
    }

    var symbolName: String {
        switch self {
        case .captureOptions: "slider.horizontal.3"
        case .copyText: "text.viewfinder"
        case .readQRCode: "qrcode.viewfinder"
        case .steps: "list.number"
        case .recordingVideo: "film"
        case .recordingGIF: "photo.stack"
        case .recordingEffects: "web.camera"
        case .localAPI: "key.fill"
        }
    }

    var tint: Color {
        switch self {
        case .captureOptions: Color(red: 0.55, green: 0.55, blue: 0.58)
        case .copyText: Color(red: 0.0, green: 0.48, blue: 1.0)
        case .readQRCode: Color(red: 0.13, green: 0.13, blue: 0.15)
        case .steps: Color(red: 0.20, green: 0.68, blue: 0.40)
        case .recordingVideo: Color(red: 0.95, green: 0.27, blue: 0.23)
        case .recordingGIF: Color(red: 1.0, green: 0.45, blue: 0.10)
        case .recordingEffects: Color(red: 0.60, green: 0.35, blue: 0.85)
        case .localAPI: Color(red: 0.55, green: 0.55, blue: 0.58)
        }
    }
}

private struct SettingsTabKey: EnvironmentKey {
    static let defaultValue: SettingsTab? = nil
}

extension EnvironmentValues {
    /// The page being shown, for its header card's icon.
    var settingsTab: SettingsTab? {
        get { self[SettingsTabKey.self] }
        set { self[SettingsTabKey.self] = newValue }
    }
}

/// A symbol on a coloured rounded tile, as in System Settings.
struct SettingsIconTile: View {
    let symbolName: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbolName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.27).fill(tint.gradient))
    }
}

/// A sidebar icon on its coloured rounded tile.
struct SettingsTabIcon: View {
    let tab: SettingsTab

    var body: some View {
        SettingsIconTile(symbolName: tab.symbolName, tint: tab.tint)
    }
}

/// The card on top of a page: its icon, title and what it's for.
struct SettingsHeaderCard: View {
    let symbolName: String?
    let tint: Color
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let symbolName {
                SettingsIconTile(symbolName: symbolName, tint: tint, size: 34)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(SettingsColor.card)
        .clipShape(RoundedRectangle(cornerRadius: AktarRadius.card))
        .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(SettingsColor.line))
    }
}

/// A row that opens an inner page, with an optional value on the right.
struct SettingsLinkRow: View {
    let page: SettingsSubpage
    var value: LocalizedStringKey?

    var body: some View {
        NavigationLink(value: page) {
            HStack(spacing: 10) {
                SettingsIconTile(symbolName: page.symbolName, tint: page.tint)
                Text(page.title)
                Spacer()
                if let value {
                    Text(value).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// An inner page: the header card with its explanation, then its settings.
struct SettingsSubpageView<Content: View>: View {
    let page: SettingsSubpage
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SettingsHeaderCard(symbolName: page.symbolName, tint: page.tint, title: page.title, subtitle: page.info)
                content
            }
            .frame(maxWidth: 600, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 18)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(SettingsColor.page)
        .navigationTitle(page.title)
    }
}
