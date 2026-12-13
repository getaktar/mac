import SwiftData
import SwiftUI

@main
struct AktarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Library", id: "library") {
            LibraryView()
                .environment(appDelegate.appState)
                .modelContext(appDelegate.appState.repository.modelContext)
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

        Window("Settings", id: "settings") {
            SettingsView()
                .environment(appDelegate.appState)
        }
        .defaultSize(width: 860, height: 700)

        Window("Welcome", id: "onboarding") {
            OnboardingView()
                .environment(appDelegate.appState)
        }
        .windowResizability(.contentSize)
    }
}
