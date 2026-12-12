import SwiftUI

/// The search help (docs/library.md, part 2): the terms aren't translated;
/// what they do is. Clicking a filter adds it to the search.
struct SearchHelpView: View {
    /// Adds a term to the search field.
    var onInsert: ((String) -> Void)?

    private struct Row {
        let terms: [String]
        let meaning: LocalizedStringKey
    }

    private struct HelpGroup {
        let title: LocalizedStringKey
        /// Filters can be added by a click; words are only examples.
        var insertable = true
        let rows: [Row]
    }

    private let groups: [HelpGroup] = [
        HelpGroup(title: "Words", insertable: false, rows: [
            Row(terms: ["invoice 4471"], meaning: "Words, in any order: names, links, notes, tags, collections and text in images"),
            Row(terms: ["\"build failed\""], meaning: "A phrase, as one piece"),
            Row(terms: ["-word"], meaning: "Leaves out uploads with that word"),
        ]),
        HelpGroup(title: "Filters", rows: [
            Row(terms: ["tag:bug", "tag:\"bug report\""], meaning: "Has that tag; -tag:bug doesn\u{2019}t"),
            Row(terms: ["in:design", "in:\"Q4 launch\""], meaning: "In that collection"),
            Row(terms: ["is:starred"], meaning: "Starred"),
            Row(terms: ["has:note"], meaning: "Has a note"),
            Row(terms: ["has:tag", "-has:tag"], meaning: "Has any tag, or none"),
            Row(terms: ["has:text"], meaning: "Text was found in the image"),
            Row(terms: ["type:image"], meaning: "By kind: image, video, audio, pdf, text, archive, other"),
            Row(terms: ["dest:r2", "dest:\"Work S3\""], meaning: "Destination name starts with"),
        ]),
        HelpGroup(title: "Dates", rows: [
            Row(terms: ["after:2026-11-01"], meaning: "Uploaded on that day or later"),
            Row(terms: ["before:2026-12-01"], meaning: "Uploaded before that day"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AktarColor.signal)
                    .frame(width: 28, height: 28)
                    .background(RoundedRectangle(cornerRadius: AktarRadius.control).fill(AktarColor.signalSoft))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Search").font(AktarFont.rowTitle)
                    Text("Everything you type is combined: all terms must match.")
                        .font(AktarFont.meta)
                        .foregroundStyle(.secondary)
                }
            }

            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title)
                        .font(AktarFont.Sheet.groupTitle)
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    VStack(spacing: 0) {
                        ForEach(Array(group.rows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { Divider().padding(.leading, 10) }
                            rowView(row, insertable: group.insertable)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: AktarRadius.card).fill(SettingsColor.card))
                    .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(SettingsColor.line))
                }
            }

            if onInsert != nil {
                Text("Click a filter or date to add it to the search.")
                    .font(AktarFont.meta)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(width: 520)
        .background(SettingsColor.page)
    }

    private func rowView(_ row: Row, insertable: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(row.terms, id: \.self) { term in
                    chip(term, insertable: insertable)
                }
            }
            .frame(width: 210, alignment: .leading)
            Text(row.meaning)
                .font(AktarFont.Sheet.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private func chip(_ term: String, insertable: Bool) -> some View {
        let label = Text(verbatim: term)
            .font(AktarFont.mono)
            .foregroundStyle(AktarColor.signalTextOnSoft)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(AktarColor.signalSoft))
        if insertable, let onInsert {
            Button { onInsert(term) } label: { label }
                .buttonStyle(.plain)
                .help(Text(verbatim: term))
        } else {
            label.textSelection(.enabled)
        }
    }
}

/// The middle column while Statistics shows in the detail.
struct StatisticsSummaryColumn: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "chart.bar").font(.system(size: 32)).foregroundStyle(.secondary)
            Text("Statistics").font(.title3.bold())
            Text("Counted from your history on this Mac, with an estimate of what your storage costs.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Statistics")
    }
}
