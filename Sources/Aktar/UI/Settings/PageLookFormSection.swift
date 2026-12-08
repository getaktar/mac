import SwiftUI

/// What the Page Look part of the destination form holds while it's
/// edited: the fields as typed, checked before saving.
struct PageLookFormState: Equatable {
    var preset: PageTheme.Preset?
    var accent: String
    var name: String
    var logo: String
    var footer: String
    var favicon: String
    var hideBrand: Bool

    init(_ theme: PageTheme?) {
        preset = theme?.preset
        accent = theme?.accent ?? ""
        name = theme?.name ?? ""
        logo = theme?.logo ?? ""
        footer = theme?.footer ?? ""
        favicon = theme?.favicon ?? ""
        hideBrand = theme?.hideBrand == true
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var accentProblem: String? {
        let value = Self.trimmed(accent)
        guard !value.isEmpty, !PageTheme.isValidAccent(value) else { return nil }
        return String(localized: "Write the color as #rrggbb, such as #3366ff.")
    }

    var logoProblem: String? { Self.urlProblem(logo) }
    var faviconProblem: String? { Self.urlProblem(favicon) }

    private static func urlProblem(_ value: String) -> String? {
        let value = trimmed(value)
        guard !value.isEmpty, !PageTheme.isValidImageURL(value) else { return nil }
        return String(localized: "Enter an address that starts with https:// or http://.")
    }

    /// A bad colour or address stops the save.
    var hasProblem: Bool { accentProblem != nil || logoProblem != nil || faviconProblem != nil }

    /// The look to save; nil when every field is empty.
    var theme: PageTheme? {
        PageTheme(
            preset: preset, accent: accent, name: name, logo: logo, footer: footer, favicon: favicon,
            hideBrand: hideBrand ? true : nil
        ).normalized
    }
}

/// Page Look (docs/share-pages.md, part 7): how the share pages, galleries,
/// encrypted links and request pages written for this destination look.
struct PageLookFormSection: View {
    @Binding var state: PageLookFormState

    var body: some View {
        Section {
            Picker("Theme", selection: $state.preset) {
                Text("Default").tag(PageTheme.Preset?.none)
                ForEach(PageTheme.Preset.allCases) { preset in
                    Text(preset.title).tag(PageTheme.Preset?.some(preset))
                }
            }
            field("Accent Color", text: $state.accent, prompt: "#3366ff", problem: state.accentProblem)
            TextField("Name", text: $state.name, prompt: Text("Optional"))
                .onChange(of: state.name) { _, value in
                    if value.count > PageTheme.maxNameLength { state.name = String(value.prefix(PageTheme.maxNameLength)) }
                }
            field("Logo URL", text: $state.logo, prompt: "https://example.com/logo.png", problem: state.logoProblem)
            TextField("Footer Text", text: $state.footer, prompt: Text("Optional"))
                .onChange(of: state.footer) { _, value in
                    if value.count > PageTheme.maxFooterLength { state.footer = String(value.prefix(PageTheme.maxFooterLength)) }
                }
            field("Icon URL", text: $state.favicon, prompt: "https://example.com/icon.png", problem: state.faviconProblem)
            Toggle("Hide \u{201C}Shared with Aktar\u{201D}", isOn: $state.hideBrand)
        } header: {
            Text("Page Look")
        } footer: {
            Text("For the pages written for this destination from now on. Pages already written keep their look until they\u{2019}re written again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String>, prompt: String, problem: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField(title, text: text, prompt: Text(verbatim: prompt))
                .autocorrectionDisabled()
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
