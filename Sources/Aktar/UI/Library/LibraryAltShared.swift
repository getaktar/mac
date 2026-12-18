import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// What every other Library layout gets from the window: the uploads it
/// shows, the shared selection and the actions the standard layout has.
struct LibraryAltContext {
    let records: [UploadRecord]
    let selection: Binding<Set<UUID>>
    let actions: LibraryActions
    let deleting: Set<UUID>
    let copy: (UploadRecord) -> Void
    let trash: ([UploadRecord]) -> Void
    let zoom: (UploadRecord) -> Void
    let upload: () -> Void
    let menu: (UploadRecord) -> AnyView

    var selected: [UploadRecord] { records.filter { selection.wrappedValue.contains($0.id) } }

    /// A click: only this one; ⌘ adds or removes it; ⇧ extends the range.
    func click(_ record: UploadRecord) {
        let flags = NSEvent.modifierFlags
        var current = selection.wrappedValue
        if flags.contains(.command) {
            if current.contains(record.id) { current.remove(record.id) } else { current.insert(record.id) }
        } else if flags.contains(.shift), let anchor = records.firstIndex(where: { current.contains($0.id) }),
                  let target = records.firstIndex(where: { $0.id == record.id }) {
            let range = anchor <= target ? anchor...target : target...anchor
            current.formUnion(records[range].map(\.id))
        } else {
            current = [record.id]
        }
        selection.wrappedValue = current
    }

    /// Copy Links: a used-up own link is skipped, and all of them used up
    /// says so (docs/aktar-edge.md, E2).
    @MainActor func copyLinks(_ list: [UploadRecord]) {
        actions.copyLinks(list)
    }

    /// Selected ids, in list order, for a drag onto a collection.
    func dragPayload(for record: UploadRecord) -> String {
        let ids = selection.wrappedValue
        guard ids.contains(record.id), ids.count > 1 else { return record.id.uuidString }
        return records.filter { ids.contains($0.id) }.map(\.id.uuidString).joined(separator: "\n")
    }
}

/// Uploads grouped the way the views split them.
enum LibraryViewKind: String, CaseIterable, Identifiable {
    case image, video, document, archive, other

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .image: "Images"
        case .video: "Videos"
        case .document: "Docs"
        case .archive: "Archives"
        case .other: "Other"
        }
    }

    var titleString: String {
        switch self {
        case .image: String(localized: "Images")
        case .video: String(localized: "Videos")
        case .document: String(localized: "Docs")
        case .archive: String(localized: "Archives")
        case .other: String(localized: "Other")
        }
    }

    /// From the name alone, for bucket files no record describes.
    static func of(filename: String) -> LibraryViewKind {
        let ext = (filename as NSString).pathExtension.lowercased()
        guard let type = UTType(filenameExtension: ext) else { return .other }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        if ["zip", "gz", "tgz", "7z", "rar", "tar", "xz", "bz2", "dmg", "sxb"].contains(ext) || type.conforms(to: .archive) { return .archive }
        if type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet)
            || ["md", "markdown", "pages", "numbers", "key", "doc", "docx"].contains(ext) {
            return .document
        }
        return .other
    }

    static func of(_ record: UploadRecord) -> LibraryViewKind {
        let mime = record.mimeType.lowercased()
        if mime.hasPrefix("image/") { return .image }
        if mime.hasPrefix("video/") { return .video }
        let ext = (record.localFilename as NSString).pathExtension.lowercased()
        if ["zip", "gz", "tgz", "7z", "rar", "tar", "xz", "bz2", "dmg", "sxb"].contains(ext) { return .archive }
        if mime.hasPrefix("text/") || mime == "application/pdf" || mime.contains("document") || mime.contains("msword")
            || mime.contains("spreadsheet") || mime.contains("presentation") || mime == "application/json"
            || ["md", "markdown", "txt", "rtf", "pages", "numbers", "key", "csv"].contains(ext) {
            return .document
        }
        return .other
    }
}

/// Day groups: Today, Yesterday, then dates.
struct LibraryDaySection: Identifiable {
    let id: String
    let date: Date
    let title: String
    let records: [UploadRecord]

    static func sections(_ records: [UploadRecord]) -> [LibraryDaySection] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [UploadRecord]] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.createdAt)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(record)
        }
        return order.map { day in
            LibraryDaySection(id: day.ISO8601Format(), date: day, title: LibraryDates.dayTitle(day), records: buckets[day] ?? [])
        }
    }
}

enum LibraryDates {
    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: .now)
        return sameYear ? day.formatted(.dateTime.month(.wide).day()) : day.formatted(.dateTime.month(.wide).day().year())
    }

    /// "Today 13:11", "Dec 7 14:02".
    static func short(_ date: Date) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return String(localized: "Today \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday \(time)") }
        return "\(date.formatted(.dateTime.month(.abbreviated).day())) \(time)"
    }
}

enum LibraryBytes {
    static func string(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// A thumbnail that fills its frame: the image cropped, or a tile with
/// the file's kind (PDF, MD, ZIP) when there's no picture.
struct LibraryFillThumbnail: View {
    /// Optional: a Table cell can be laid out in a host that hasn't got the
    /// window's environment (while rows go away after a delete), and a
    /// required `AppState` there is a crash. Without it the thumbnail just
    /// isn't loaded.
    @Environment(AppState.self) private var appState: AppState?
    let record: UploadRecord
    var contentMode: ContentMode = .fill

    var body: some View {
        ZStack {
            if let thumb = ThumbnailStore.shared.image(for: record.id) {
                Color.secondary.opacity(0.08)
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                KindTile(filename: record.localFilename)
            }
        }
        .clipped()
        .task(id: record.id) {
            guard let appState else { return }
            guard let destination = appState.destinationStore.destination(for: record), destination.id == record.destinationID else {
                if appState.sync.isEnabled { await RemoteThumbnailLoader.shared.loadSyncedThumbnail(for: record) }
                return
            }
            await RemoteThumbnailLoader.shared.loadThumbnail(for: record, destination: destination)
        }
    }

    /// Width over height of the thumbnail, once there is one.
    static func aspect(_ record: UploadRecord) -> CGFloat? {
        guard let size = ThumbnailStore.shared.image(for: record.id)?.size, size.height > 0 else { return nil }
        return size.width / size.height
    }
}

/// The file's icon and extension on a plain tile.
struct KindTile: View {
    let filename: String

    var body: some View {
        let ext = (filename as NSString).pathExtension.uppercased()
        ZStack {
            Color(nsColor: .textBackgroundColor)
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                VStack(spacing: side * 0.04) {
                    Image(systemName: FileKindIcon.symbolName(for: filename))
                        .font(.system(size: side * 0.26, weight: .light))
                        .foregroundStyle(.secondary)
                    if !ext.isEmpty, ext.count <= 5, side > 40 {
                        Text(verbatim: ext)
                            .font(.system(size: side * 0.14, weight: .bold))
                            .foregroundStyle(ext == "PDF" ? Color.red : AktarColor.signal)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
    }
}

/// A coloured dot per tag.
struct TagDots: View {
    let tags: [LibraryTag]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(tags.prefix(4), id: \.id) { tag in
                Circle()
                    .fill(TagColorSwatch.color(tag.color))
                    .frame(width: 7, height: 7)
                    .help(tag.name)
            }
        }
    }
}

/// "3 selected · Copy Links · Make Gallery · Trash · ×" floating at the bottom.
/// When it doesn't fit (a narrow window), the buttons drop their titles
/// from the right; Copy Links, the main action, keeps its title.
struct LibrarySelectionBar: View {
    let context: LibraryAltContext
    var showsGallery = false
    var showsTagAndCollection = true

    /// The buttons with a title, left to right, after Copy Links.
    private var optional: Int {
        (showsTagAndCollection ? 2 : 0) + (showsGallery ? 1 : 0) + 1
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array((0...optional).reversed()), id: \.self) { titled in
                bar(titled: titled)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 18)
    }

    /// `titled`: how many of the buttons after Copy Links keep a title.
    private func bar(titled: Int) -> some View {
        let selected = context.selected
        var index = 0
        func next() -> Bool {
            index += 1
            return index <= titled
        }
        let tagTitled = showsTagAndCollection ? next() : false
        let moreTitled = showsTagAndCollection ? next() : false
        let galleryTitled = showsGallery ? next() : false
        let trashTitled = next()
        return HStack(spacing: 16) {
            Text("\(selected.count) selected").fontWeight(.semibold).lineLimit(1).fixedSize()
            Button { context.copyLinks(selected) } label: { label("Copy Links", "doc.on.doc", titled: true) }
            if showsTagAndCollection {
                Button { context.actions.sheet = .addTags(selected.map(\.id)) } label: { label("Tag", "tag", titled: tagTitled) }
                Menu {
                    LibraryBulkMenu(actions: context.actions, ids: selected.map(\.id))
                        .environment(context.actions.appState)
                } label: {
                    label("More", "ellipsis.circle", titled: moreTitled)
                }
                .menuIndicator(.hidden)
                .fixedSize()
            }
            if showsGallery {
                Button { context.actions.requestGallery(selected.map(\.id)) } label: { label("Make Gallery", "square.grid.2x2", titled: galleryTitled) }
            }
            Button { context.trash(selected) } label: { label("Trash", "trash", titled: trashTitled) }
            Button {
                context.selection.wrappedValue = []
            } label: {
                Image(systemName: "xmark")
            }
            .help("Clear Selection")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white)
        .tint(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.85), in: Capsule())
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        .fixedSize()
    }

    @ViewBuilder
    private func label(_ title: LocalizedStringKey, _ symbol: String, titled: Bool) -> some View {
        if titled {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon).lineLimit(1).fixedSize()
        } else {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).help(title)
        }
    }
}

/// Empty: why, and one thing to do.
struct LibraryAltEmptyView: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    var actionTitle: LocalizedStringKey? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
            Text(title).font(.title3.weight(.semibold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

/// A row of grey bars where a list is still loading.
struct LibrarySkeletonRows: View {
    var count = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<count, id: \.self) { index in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)).frame(width: 18, height: 18)
                    RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15))
                        .frame(width: CGFloat(80 + (index * 37) % 90), height: 12)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension UploadJob {
    /// Going up right now (not waiting, offline or done).
    var isSending: Bool {
        if case .uploading = state { return true }
        return false
    }
}

/// Uploads that failed or wait in the queue, for the views that show them.
extension UploadManager {
    var failedJobs: [UploadJob] {
        jobs.filter { if case .failed = $0.state { return true } else { return false } }
    }

    var queuedJobs: [UploadJob] {
        jobs.filter {
            switch $0.state {
            case .waiting, .offline, .uploading: return true
            default: return false
            }
        }
    }
}

extension UploadJob {
    var failureMessage: String? {
        if case .failed(let message) = state { return message }
        return nil
    }
}

/// A layout's main area with a panel on the right (an inspector, a day's
/// list, a block's details) that gives way when the window is narrow
/// (the Library's smallest size is 860x500, with or without the sidebar):
/// the panel keeps its width while the main area has `mainMinimum` left,
/// then narrows to 260, then hides behind a button in the top-right corner
/// that shows it over the main area.
struct LibrarySidePanel<Main: View, Panel: View>: View {
    var width: CGFloat = 320
    var mainMinimum: CGFloat = 440
    /// False: the main area alone (nothing to show in the panel).
    var showsPanel = true
    @ViewBuilder var main: Main
    @ViewBuilder var panel: Panel
    @State private var showsFloating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var compactWidth: CGFloat { LibrarySidePanelWidth.compact }

    var body: some View {
        GeometryReader { proxy in
            let panelWidth = LibrarySidePanelWidth.width(available: proxy.size.width, preferred: width, mainMinimum: mainMinimum)
            HStack(spacing: 0) {
                main.frame(maxWidth: .infinity, maxHeight: .infinity)
                if showsPanel, let panelWidth {
                    Divider()
                    panel.frame(width: panelWidth)
                }
            }
            .overlay(alignment: .topTrailing) {
                if showsPanel, panelWidth == nil { floating }
            }
            .onChange(of: panelWidth == nil) { _, hidden in
                if !hidden { showsFloating = false }
            }
        }
    }

    @ViewBuilder
    private var floating: some View {
        if showsFloating {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    toggle
                }
                .padding(6)
                Divider()
                panel
            }
            .frame(width: compactWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .leading) { Divider() }
            .shadow(color: .black.opacity(0.18), radius: 12, x: -2)
            .transition(.move(edge: .trailing))
        } else {
            toggle
                .padding(8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: AktarRadius.control))
                .padding(10)
        }
    }

    private var toggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { showsFloating.toggle() }
        } label: {
            Image(systemName: "sidebar.right")
        }
        .buttonStyle(.borderless)
        .help(showsFloating ? "Hide Details" : "Show Details")
        .accessibilityLabel(Text(showsFloating ? "Hide Details" : "Show Details"))
    }
}
