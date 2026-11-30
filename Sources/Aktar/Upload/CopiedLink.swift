import Foundation

/// Which of an upload's links is copied (docs/copied-link.md): set per
/// destination, and for one upload by holding Shift while dropping,
/// pasting or choosing files (Settings > General says which link that is).
enum CopiedLink: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The short link when one is made, else the share page's link when
    /// there is a page, else the file's. What Aktar always copied.
    case best
    /// The share page's link, never shortened; the file's when the
    /// destination writes no pages.
    case page
    /// The file's own link (temporary when the destination makes those),
    /// never shortened, even when a share page is written next to it.
    case file

    var id: String { rawValue }

    var label: String {
        switch self {
        case .best: String(localized: "Short or Page Link (Default)")
        case .page: String(localized: "Page Link")
        case .file: String(localized: "Direct File Link")
        }
    }

    /// Whether a short link is made for an upload that copies this.
    var shortens: Bool { self == .best }

    /// What's formatted and copied, from the links an upload has: `link`
    /// (the page's when there's a page, else the file's), its short link,
    /// and the file's own link when `link` is a page.
    func choose(link: URL, shortURL: URL?, fileURL: URL?) -> (link: URL, shortURL: URL?, fileURL: URL?) {
        switch self {
        case .best: (link, shortURL, fileURL)
        case .page: (link, nil, fileURL)
        case .file: (fileURL ?? link, nil, nil)
        }
    }

    /// What holding Shift picks, from Settings > General; nil is off.
    static let shiftDefaultsKey = "shiftCopiedLink"

    static var shiftChoice: CopiedLink? {
        guard let raw = UserDefaults.standard.string(forKey: shiftDefaultsKey) else { return .file }
        return CopiedLink(rawValue: raw).flatMap { $0 == .best ? nil : $0 }
    }
}
