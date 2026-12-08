import Foundation

/// A destination's page look (docs/share-pages.md, part 7, "Page look per
/// destination"): written as `theme` (and `brand: false`) into the data of
/// every page made for the destination. Every field is optional; the
/// template checks each one again, so a value it can't use only drops that
/// part of the look.
struct PageTheme: Codable, Hashable, Sendable {
    enum Preset: String, Codable, CaseIterable, Identifiable, Sendable {
        case light, dark, paper, mono, night, ocean

        var id: String { rawValue }

        var title: String {
            switch self {
            case .light: String(localized: "Light")
            case .dark: String(localized: "Dark")
            case .paper: String(localized: "Paper")
            case .mono: String(localized: "Mono")
            case .night: String(localized: "Night")
            case .ocean: String(localized: "Ocean")
            }
        }
    }

    /// Nil is the default: light or dark by the visitor's setting.
    var preset: Preset?
    /// `#rrggbb`.
    var accent: String?
    /// Shown at the top of the page, at most 80 characters.
    var name: String?
    /// An http or https image shown next to the name.
    var logo: String?
    /// A line above "Shared with Aktar", at most 200 characters.
    var footer: String?
    /// An http or https image for the browser tab.
    var favicon: String?
    /// Leaves "Shared with Aktar" off the page (`brand: false`).
    var hideBrand: Bool?

    static let maxNameLength = 80
    static let maxFooterLength = 200

    init(preset: Preset? = nil, accent: String? = nil, name: String? = nil, logo: String? = nil,
         footer: String? = nil, favicon: String? = nil, hideBrand: Bool? = nil) {
        self.preset = preset
        self.accent = accent
        self.name = name
        self.logo = logo
        self.footer = footer
        self.favicon = favicon
        self.hideBrand = hideBrand
    }

    /// Lenient like `DestinationConfig`: a field a newer app wrote that
    /// this one can't read (an unknown preset, say) is left out rather than
    /// losing the whole look.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = (try? container.decodeIfPresent(Preset.self, forKey: .preset)) ?? nil
        accent = (try? container.decodeIfPresent(String.self, forKey: .accent)) ?? nil
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? nil
        logo = (try? container.decodeIfPresent(String.self, forKey: .logo)) ?? nil
        footer = (try? container.decodeIfPresent(String.self, forKey: .footer)) ?? nil
        favicon = (try? container.decodeIfPresent(String.self, forKey: .favicon)) ?? nil
        hideBrand = (try? container.decodeIfPresent(Bool.self, forKey: .hideBrand)) ?? nil
    }

    // MARK: - Checking

    /// `#rrggbb` and nothing else, as the template takes it.
    static func isValidAccent(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count == 7, scalars[0] == "#" else { return false }
        return scalars.dropFirst().allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }
    }

    /// An http or https address with a host: the template drops anything
    /// else, so the form refuses it rather than saving a logo that never
    /// shows.
    static func isValidImageURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty else { return false }
        return !value.contains(where: \.isWhitespace)
    }

    /// The look as saved: fields trimmed, empty ones dropped, the name and
    /// footer cut to their limits, and values the template would refuse
    /// left out (a look from a transfer or an older file can have them).
    /// Nil when nothing is left.
    var normalized: PageTheme? {
        func clean(_ value: String?, limit: Int? = nil) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return limit.map { String(trimmed.prefix($0)) } ?? trimmed
        }
        var theme = PageTheme()
        theme.preset = preset
        theme.accent = clean(accent).flatMap { Self.isValidAccent($0) ? $0.lowercased() : nil }
        theme.name = clean(name, limit: Self.maxNameLength)
        theme.logo = clean(logo).flatMap { Self.isValidImageURL($0) ? $0 : nil }
        theme.footer = clean(footer, limit: Self.maxFooterLength)
        theme.favicon = clean(favicon).flatMap { Self.isValidImageURL($0) ? $0 : nil }
        theme.hideBrand = hideBrand == true ? true : nil
        return theme == PageTheme() ? nil : theme
    }

    // MARK: - Page data

    /// `theme` in a page's data (keys in the template's order), without
    /// the empty fields and `hideBrand`; nil when it would be empty.
    var dataValue: JSJSON? {
        guard let theme = normalized else { return nil }
        var fields: [(String, JSJSON)] = []
        if let preset = theme.preset { fields.append(("preset", .string(preset.rawValue))) }
        if let accent = theme.accent { fields.append(("accent", .string(accent))) }
        if let name = theme.name { fields.append(("name", .string(name))) }
        if let logo = theme.logo { fields.append(("logo", .string(logo))) }
        if let footer = theme.footer { fields.append(("footer", .string(footer))) }
        if let favicon = theme.favicon { fields.append(("favicon", .string(favicon))) }
        return fields.isEmpty ? nil : .object(fields)
    }
}

extension SharePage {
    /// The page with a destination's look: its `theme`, and `brand: false`
    /// when the look hides "Shared with Aktar". Without a look the page is
    /// as it was.
    func styled(with theme: PageTheme?) -> SharePage {
        var page = self
        page.theme = theme?.normalized
        page.brand = theme?.hideBrand == true ? false : nil
        return page
    }
}
