import SwiftUI

/// How the Library window shows the same uploads: the standard sidebar,
/// list and details, or one of twelve other layouts. Each window keeps its
/// own; a new window opens with the one picked in Settings › General.
enum LibraryLayout: String, CaseIterable, Identifiable {
    case standard
    case grid
    case table
    case wall
    case timeline
    case calendar
    case board
    case viewer
    case columns
    case collections
    case overview
    case storage
    case photos

    static let defaultKey = "libraryDefaultLayout"

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .standard: "Standard"
        case .grid: "Grid"
        case .table: "Table"
        case .wall: "Wall"
        case .timeline: "Timeline"
        case .calendar: "Calendar"
        case .board: "Board"
        case .viewer: "Viewer"
        case .columns: "Columns"
        case .collections: "Collections"
        case .overview: "Overview"
        case .storage: "Storage map"
        case .photos: "Photos"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .standard: "Sidebar, list and details \u{00B7} default"
        case .grid: "Thumbnails with an inspector"
        case .table: "Dense rows, columns and filters"
        case .wall: "Masonry, full previews"
        case .timeline: "By time, with an activity strip"
        case .calendar: "A month at a glance"
        case .board: "One column per destination"
        case .viewer: "One big preview and a filmstrip"
        case .columns: "Browse the bucket like Finder"
        case .collections: "Your collections as covers"
        case .overview: "This week, storage and problems"
        case .storage: "What takes up the space"
        case .photos: "Edge-to-edge, by month"
        }
    }

    var symbolName: String {
        switch self {
        case .standard: "sidebar.left"
        case .grid: "square.grid.2x2"
        case .table: "list.bullet"
        case .wall: "photo.on.rectangle.angled"
        case .timeline: "clock"
        case .calendar: "calendar"
        case .board: "square.stack.3d.up"
        case .viewer: "eye"
        case .columns: "folder"
        case .collections: "rectangle.stack"
        case .overview: "chart.bar"
        case .storage: "internaldrive"
        case .photos: "photo"
        }
    }

    /// ⌘0 for Standard, ⌘1 to ⌘9 for the first nine others.
    var shortcutKey: Character? {
        guard let index = Self.allCases.firstIndex(of: self), index <= 9 else { return nil }
        return Character(String(index))
    }

    /// Layouts that show the History list (or a filter of it) in another
    /// shape. The rest look at everything at once.
    var followsSource: Bool {
        switch self {
        case .grid, .table, .wall, .timeline, .calendar, .viewer, .photos: true
        default: false
        }
    }

    /// Layouts drawn without the Library sidebar.
    var hidesSidebar: Bool {
        switch self {
        case .table, .wall, .calendar, .board, .viewer, .columns, .storage, .photos: true
        default: false
        }
    }
}

/// The "Grid ▾" button in the Library toolbar.
struct LibraryLayoutMenu: View {
    @Binding var layout: LibraryLayout
    /// A narrow window: the icon alone, the view's name in the tooltip.
    var compact = false

    var body: some View {
        Menu {
            Section("View") {
                item(.standard)
            }
            Divider()
            ForEach(LibraryLayout.allCases.dropFirst()) { item($0) }
            Divider()
            Text("Each window remembers its view. Set the default in Settings \u{203A} General.")
        } label: {
            if compact {
                Label(layout.title, systemImage: layout.symbolName)
                    .labelStyle(.iconOnly)
            } else {
                Label(layout.title, systemImage: "square.grid.2x2")
                    .labelStyle(.titleAndIcon)
            }
        }
        .menuIndicator(.visible)
        .fixedSize()
        .help(compact ? Text(layout.title) : Text("View"))
    }

    @ViewBuilder
    private func item(_ option: LibraryLayout) -> some View {
        let button = Button {
            layout = option
        } label: {
            // macOS menus show the second line as a subtitle.
            Label {
                Text(option.title)
                Text(option.subtitle)
            } icon: {
                Image(systemName: layout == option ? "checkmark" : option.symbolName)
            }
        }
        if let key = option.shortcutKey {
            button.keyboardShortcut(KeyEquivalent(key), modifiers: .command)
        } else {
            button
        }
    }
}

/// "Library opens in" in Settings › General.
struct LibraryDefaultLayoutRow: View {
    @AppStorage(LibraryLayout.defaultKey) private var layout = LibraryLayout.standard.rawValue

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Library opens in")
                Text("A new Library window starts with this view. Each window remembers its own.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Library opens in", selection: $layout) {
                ForEach(LibraryLayout.allCases) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
        .padding(12)
    }
}
