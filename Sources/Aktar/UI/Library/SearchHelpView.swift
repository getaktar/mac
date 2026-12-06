import SwiftUI

/// The search help (docs/library.md, part 2): the terms aren't translated;
/// what they do is.
struct SearchHelpView: View {
    private let rows: [(String, LocalizedStringKey)] = [
        ("invoice 4471", "Words, in any order: names, links, notes, tags, collections and text in images"),
        ("\"build failed\"", "A phrase, as one piece"),
        ("-word", "Leaves out uploads with that word"),
        ("tag:bug  tag:\"bug report\"", "Has that tag; -tag:bug doesn\u{2019}t"),
        ("in:design  in:\"Q4 launch\"", "In that collection"),
        ("is:starred", "Starred"),
        ("has:note", "Has a note"),
        ("has:tag  -has:tag", "Has any tag, or none"),
        ("has:text", "Text was found in the image"),
        ("type:image", "By kind: image, video, audio, pdf, text, archive, other"),
        ("dest:r2  dest:\"Work S3\"", "Destination name starts with"),
        ("after:2026-11-01", "Uploaded on that day or later"),
        ("before:2026-12-01", "Uploaded before that day"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Search").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { term, meaning in
                    GridRow {
                        Text(verbatim: term).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Text(meaning).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text("Everything you type is combined: all terms must match.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 520)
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
