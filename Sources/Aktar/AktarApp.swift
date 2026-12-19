import SwiftData
import SwiftUI

@main
struct AktarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // SwiftUI shows the app's first scene at launch when nothing was
        // restored, so with the Library first it opened at every login and
        // stayed in memory. An empty menu bar extra that is never inserted
        // (the status item is MenuBarPanelController's) comes first instead,
        // and presents nothing. AppDelegate opens the Library itself for a
        // new install and when Aktar is opened again while it runs
        // (docs/memory-usage.md). `defaultLaunchBehavior(.suppressed)` would
        // say the same but needs macOS 15.
        MenuBarExtra("Aktar", isInserted: .constant(false)) {
            EmptyView()
        }

        libraryWindow

        Window("Settings", id: "settings") {
            ReleasedWhenClosed {
                SettingsView()
                    .environment(appDelegate.appState)
            }
        }
        .defaultSize(width: 860, height: 700)

        Window("Welcome", id: "onboarding") {
            OnboardingView()
                .environment(appDelegate.appState)
        }
        .windowResizability(.contentSize)
    }

    private var libraryWindow: some Scene {
        Window("Library", id: "library") {
            ReleasedWhenClosed {
                LibraryView()
                    .environment(appDelegate.appState)
                    .modelContext(appDelegate.appState.repository.modelContext)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 680)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Aktar") { AboutPanel.show() }
                Button("Check for Updates\u{2026}") { appDelegate.appState.updater.checkForUpdates() }
                    .disabled(!appDelegate.appState.updater.canCheckForUpdates)
            }
            // Aktar Edge's download limits (docs/aktar-edge.md, E2): shown
            // when a destination has Edge.
            CommandGroup(after: .newItem) {
                if appDelegate.appState.uploadManager.edgeLimitDestination != nil {
                    Button("Upload with a Download Limit\u{2026}") { EdgeLinkActions.uploadWithLimit(appState: appDelegate.appState) }
                }
            }
        }
    }
}
