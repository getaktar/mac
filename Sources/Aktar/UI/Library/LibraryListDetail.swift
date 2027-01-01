import AppKit
import SwiftUI

/// A page's list and the details of what's selected in it, with a divider
/// that can be dragged. Every window opens with the width last dragged to.
///
/// Not a third column of the window's split view: going from a page with
/// one to a page without one would make a new split view, and the sidebar
/// and the toolbar with it.
struct LibraryListDetail<Content: View, Detail: View>: View {
    @ViewBuilder var list: Content
    @ViewBuilder var detail: Detail
    @AppStorage("libraryListWidth") private var width = Double(LibraryListWidth.standard)
    /// The width when the drag began.
    @State private var dragStart: CGFloat?
    /// Kept here while dragging, and saved once at the end.
    @State private var dragged: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let shown = LibraryListWidth.clamped(dragged ?? width, available: proxy.size.width)
            HStack(spacing: 0) {
                list
                    .frame(width: shown)
                    .frame(maxHeight: .infinity)
                Divider()
                    .overlay { handle(shown, available: proxy.size.width) }
                    .zIndex(1)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func handle(_ shown: CGFloat, available: CGFloat) -> some View {
        Color.clear
            .frame(width: 9)
            .contentShape(Rectangle())
            .resizesColumns()
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? shown
                        dragStart = start
                        dragged = LibraryListWidth.clamped(start + value.translation.width, available: available)
                    }
                    .onEnded { _ in
                        if let dragged { width = Double(dragged) }
                        dragStart = nil
                        dragged = nil
                    }
            )
            .onTapGesture(count: 2) { width = Double(LibraryListWidth.standard) }
            .accessibilityHidden(true)
    }
}

private extension View {
    @ViewBuilder
    func resizesColumns() -> some View {
        if #available(macOS 15, *) {
            pointerStyle(.columnResize)
        } else {
            onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
        }
    }
}

/// Keeps the window's width while a view with the sidebar takes the place
/// of one without (from Wall to Timeline): the split view would make the
/// window wider by the sidebar each time, and it stayed that wide.
@MainActor
final class WindowWidthHolder {
    fileprivate weak var window: NSWindow?
    private var width: NSLayoutConstraint?

    /// The window gets its size from its constraints while the sidebar
    /// comes back, so that's where the width is held.
    func hold() {
        guard width == nil, let content = window?.contentView else { return }
        let width = content.widthAnchor.constraint(equalToConstant: content.frame.width)
        width.priority = NSLayoutConstraint.Priority(999)
        width.isActive = true
        self.width = width
        Task { [weak self] in
            // The split view shows the sidebar on a later turn.
            try? await Task.sleep(for: .milliseconds(400))
            width.isActive = false
            self?.width = nil
        }
    }

    /// Tells `holder` its window.
    struct Reader: NSViewRepresentable {
        let holder: WindowWidthHolder

        func makeNSView(context: Context) -> NSView { WindowView(holder) }
        func updateNSView(_ view: NSView, context: Context) {}
    }

    private final class WindowView: NSView {
        private let holder: WindowWidthHolder

        init(_ holder: WindowWidthHolder) {
            self.holder = holder
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            holder.window = window
        }
    }
}

/// The bar under a page's list, for what belongs to the page alone.
struct LibraryListFooter<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 8) { content }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
    }
}
