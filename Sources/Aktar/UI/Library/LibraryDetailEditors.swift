import AppKit
import SwiftUI

/// The detail view's star, tags, collections and note (docs/library.md,
/// part 1).
struct LibraryDetailSection: View {
    let record: UploadRecord
    @Environment(AppState.self) private var appState

    var body: some View {
        let library = appState.repository.library
        let snapshot = library.snapshot
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Library").font(.subheadline.bold()).foregroundStyle(.secondary)
                Spacer()
                Button {
                    library.setStarred(!record.isStarred, for: [record])
                } label: {
                    Label(record.isStarred ? LocalizedStringKey("Starred") : LocalizedStringKey("Star"),
                          systemImage: record.isStarred ? "star.fill" : "star")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(record.isStarred ? Color.yellow : Color.secondary)
                .help(record.isStarred ? "Unstar (S)" : "Star (S)")
            }
            TagTokenField(
                selected: snapshot.tags(of: record.id).map(\.name),
                colors: Dictionary(snapshot.tags(of: record.id).map { ($0.name, $0.color) }, uniquingKeysWith: { first, _ in first }),
                add: { name in
                    do {
                        let skipped = try library.addTags(named: [name], to: [record.id])
                        if !skipped.isEmpty { NSSound.beep() }
                    } catch {
                        NSSound.beep()
                    }
                },
                remove: { name in
                    if let tag = library.tag(named: name) { library.removeMembership(.tag, groupID: tag.id, uploadIDs: [record.id]) }
                }
            )
            collections(snapshot: snapshot, library: library)
            NoteEditor(record: record)
        }
    }

    @ViewBuilder
    private func collections(snapshot: LibrarySnapshot, library: LibraryStore) -> some View {
        let current = snapshot.collections(of: record.id)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "rectangle.stack").foregroundStyle(.secondary)
            if current.isEmpty {
                Text("No collections").foregroundStyle(.secondary)
            }
            ForEach(current, id: \.id) { collection in
                HStack(spacing: 2) {
                    Text(verbatim: collection.name)
                    Button {
                        library.removeMembership(.collection, groupID: collection.id, uploadIDs: [record.id])
                    } label: { Image(systemName: "xmark").font(.caption2) }
                    .buttonStyle(.plain)
                    .help("Remove from Collection")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.12), in: Capsule())
            }
            Menu {
                ForEach(snapshot.collections.filter { collection in !current.contains { $0.id == collection.id } }, id: \.id) { collection in
                    Button(collection.name) { library.addMembership(.collection, groupID: collection.id, uploadIDs: [record.id]) }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(snapshot.collections.count == current.count)
            .help("Add to Collection")
            Spacer(minLength: 0)
        }
        .font(.callout)
    }
}

/// Free text, plain, at most 2,000 characters; saved when the field loses
/// focus or after a second without typing.
private struct NoteEditor: View {
    let record: UploadRecord
    @Environment(AppState.self) private var appState
    @State private var text = ""
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .frame(minHeight: 54, maxHeight: 120)
                if text.isEmpty {
                    Text("Add a note")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(6)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            if text.count > LibraryLimits.noteLength - 200 {
                Text("\(text.count) of \(LibraryLimits.noteLength) characters")
                    .font(.caption).foregroundStyle(text.count > LibraryLimits.noteLength ? .red : .secondary)
            }
        }
        .onAppear { text = record.note ?? "" }
        .onChange(of: record.id) { text = record.note ?? "" }
        .onChange(of: text) { _, new in
            if new.count > LibraryLimits.noteLength { text = String(new.prefix(LibraryLimits.noteLength)) }
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                save()
            }
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused { save() }
        }
        .onDisappear { save() }
    }

    private func save() {
        saveTask?.cancel()
        guard (record.note ?? "") != text else { return }
        appState.repository.library.setNote(text, for: record)
    }
}

/// Tags as chips and a field: typing filters the existing tags (folded
/// prefix match), Return adds the highlighted one or makes a new one.
struct TagTokenField: View {
    let selected: [String]
    var colors: [String: String?] = [:]
    let add: (String) -> Void
    let remove: (String) -> Void

    @Environment(AppState.self) private var appState
    @State private var text = ""
    @State private var highlighted = 0
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        let suggestions = matches
        VStack(alignment: .leading, spacing: 4) {
            FlowLayout(spacing: 4) {
                ForEach(selected, id: \.self) { name in
                    TagChip(name: name, color: colors[name] ?? nil) { remove(name) }
                }
                TextField("Add a tag", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .frame(minWidth: 120)
                    .onSubmit { commit(suggestions) }
                    .onKeyPress(.downArrow) {
                        highlighted = min(highlighted + 1, max(0, suggestions.count - 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        highlighted = max(highlighted - 1, 0)
                        return .handled
                    }
                    .onChange(of: text) {
                        highlighted = 0
                        error = nil
                    }
            }
            .padding(6)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            if focused, !text.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(suggestions.prefix(6).enumerated()), id: \.offset) { index, name in
                        Button {
                            text = name
                            commit([name])
                        } label: {
                            Text(verbatim: name)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(index == highlighted ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 4))
                        }
                        .buttonStyle(.plain)
                    }
                    if !suggestions.contains(where: { LibraryFolding.fold($0) == LibraryFolding.fold(text) }) {
                        Text("Return creates \u{201C}\(text.trimmingCharacters(in: .whitespaces))\u{201D}")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
                    }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var matches: [String] {
        let folded = LibraryFolding.fold(text)
        let chosen = Set(selected.map(LibraryFolding.fold))
        return appState.repository.library.snapshot.tags
            .filter { !chosen.contains($0.foldedName) && (folded.isEmpty || $0.foldedName.hasPrefix(folded)) }
            .map(\.name)
    }

    private func commit(_ suggestions: [String]) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        let name = suggestions.indices.contains(highlighted) ? suggestions[highlighted] : typed
        do {
            let valid = try LibraryError.validatedName(name, kind: .tag)
            if selected.count >= LibraryLimits.tagsPerUpload {
                error = LibraryError.tooManyTagsOnUpload.errorDescription
                return
            }
            add(valid)
            text = ""
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription
        }
    }
}

struct TagChip: View {
    let name: String
    let color: String?
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(TagColorSwatch.color(color)).frame(width: 7, height: 7)
            Text(verbatim: name).lineLimit(1)
            if let remove {
                Button(action: remove) { Image(systemName: "xmark").font(.caption2) }
                    .buttonStyle(.plain)
                    .help("Remove Tag")
            }
        }
        .font(.caption)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(TagColorSwatch.color(color).opacity(0.15), in: Capsule())
    }
}

enum TagColorSwatch {
    static func color(_ raw: String?) -> Color {
        switch raw.flatMap(LibraryTagColor.init(rawValue:)) {
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .teal: .teal
        case .blue: .blue
        case .purple: .purple
        case .gray: .gray
        case nil: .secondary
        }
    }
}

/// Wraps its children onto as many lines as they need.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            size.width = min(size.width, bounds.width)
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
