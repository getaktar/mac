import AppKit
import SwiftUI

/// A window's content that is let go of while the window is closed
/// (docs/memory-usage.md).
///
/// SwiftUI keeps a `Window` scene's window and its whole view tree after the
/// window is closed, so once opened, the Library and Settings kept about
/// 40 MB of objects alive for the rest of the run. With this, a closed window holds
/// an empty view; opening it again builds the content anew, so view state
/// that isn't stored elsewhere (scroll position, a half-typed search)
/// starts fresh, as it would in a new window.
struct ReleasedWhenClosed<Content: View>: View {
    private let content: () -> Content
    /// The Library on macOS 14: a window SwiftUI presents at launch is
    /// closed before it's drawn (LaunchPresentation).
    private let suppressedAtLaunch: Bool
    @State private var isOpen: Bool

    init(suppressedAtLaunch: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.content = content
        self.suppressedAtLaunch = suppressedAtLaunch
        _isOpen = State(initialValue: !(suppressedAtLaunch && LaunchPresentation.suppressesLibrary))
    }

    var body: some View {
        Group {
            if isOpen {
                content()
            } else {
                Color.clear
            }
        }
        .background(WindowOpenObserver(isOpen: $isOpen, suppressedAtLaunch: suppressedAtLaunch))
    }
}

/// Tells its window's open state: closed on `willClose`, open again when
/// the same window comes back on screen or becomes key.
private struct WindowOpenObserver: NSViewRepresentable {
    @Binding var isOpen: Bool
    let suppressedAtLaunch: Bool

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.suppressedAtLaunch = suppressedAtLaunch
        view.onChange = { open in
            guard isOpen != open else { return }
            isOpen = open
        }
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onChange = { open in
            guard isOpen != open else { return }
            isOpen = open
        }
    }

    final class ObserverView: NSView {
        var onChange: ((Bool) -> Void)?
        var suppressedAtLaunch = false
        private var observers: [NSObjectProtocol] = []

        /// Removed when the view leaves its window; the blocks hold the
        /// view weakly, so one left behind does nothing.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            if suppressedAtLaunch, LaunchPresentation.suppressesLibrary {
                // Presented by SwiftUI at launch, not asked for: hidden now
                // and closed on the next turn, once SwiftUI is done
                // showing it (LaunchPresentation).
                LaunchPresentation.suppressesLibrary = false
                window.alphaValue = 0
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let window else { return }
                    let asked = LaunchPresentation.libraryRequested
                    if !asked { window.close() }
                    window.alphaValue = 1
                    // Someone asked for the Library meanwhile: it stays, with
                    // its content.
                    if asked { self?.onChange?(true) }
                }
            }
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onChange?(false) }
            })
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let window, window.isVisible, window.alphaValue > 0 else { return }
                        self?.onChange?(true)
                    }
                })
            }
        }
    }
}

