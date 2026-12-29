import AppKit
import SwiftUI

extension View {
    /// Command-A in a long list sets the selection itself. The table's own
    /// Select All makes a view for every row it selects: with 5,000 uploads
    /// the app hung for half a minute. `count` is how many are selected.
    func selectsAll(count: @escaping () -> Int, _ action: @escaping () -> Void) -> some View {
        background(SelectAllShortcut(count: count, action: action))
    }
}

private struct SelectAllShortcut: NSViewRepresentable {
    let count: () -> Int
    let action: () -> Void

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.count = count
        view.action = action
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stopWatching() }

    final class KeyView: NSView {
        var count: (() -> Int)?
        var action: (() -> Void)?
        private var monitor: Any?

        /// The list this view lies behind, when it has the focus.
        private var focusedTable: NSTableView? {
            guard let table = window?.firstResponder as? NSTableView else { return nil }
            return isBehind(table) ? table : nil
        }

        private func isBehind(_ table: NSTableView) -> Bool {
            guard let scroll = table.enclosingScrollView else { return false }
            let list = scroll.convert(scroll.bounds, to: nil)
            return convert(bounds, to: nil).contains(NSPoint(x: list.midX, y: list.midY))
        }

        /// Asked before the Edit menu. Without the focus it leaves the key
        /// alone, so it still selects text elsewhere.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "a", let action, focusedTable != nil
            else { return super.performKeyEquivalent(with: event) }
            action()
            watch()
            return true
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // MARK: - Shift

        /// The table only knows the selected rows it has shown. Shift would
        /// make it select a few of those and leave all the others selected
        /// out of sight, one Delete away from losing them. Until it knows
        /// them all, Shift doesn't change the selection.
        private func watch() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
                nonisolated(unsafe) let event = event
                let isKept = MainActor.assumeIsolated { self?.keepsSelection(from: event) ?? false }
                return isKept ? nil : event
            }
        }

        func stopWatching() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func keepsSelection(from event: NSEvent) -> Bool {
            guard let window, event.window === window, event.modifierFlags.contains(.shift) else { return false }
            let table: NSTableView
            if event.type == .leftMouseDown {
                var view = window.contentView?.superview?.hitTest(event.locationInWindow)
                while let candidate = view, !(candidate is NSTableView) { view = candidate.superview }
                guard let clicked = view as? NSTableView, isBehind(clicked) else { return false }
                table = clicked
            } else {
                // Arrows, Home, End, Page Up and Page Down.
                guard [115, 116, 119, 121, 125, 126].contains(event.keyCode), let focusedTable else { return false }
                table = focusedTable
            }
            guard (count?() ?? 0) > table.numberOfSelectedRows else {
                stopWatching()
                return false
            }
            return true
        }
    }
}
