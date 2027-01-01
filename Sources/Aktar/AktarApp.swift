import SwiftData
import SwiftUI

/// Aktar starts in the menu bar: the Library, the first scene, isn't
/// presented at launch or login (docs/memory-usage.md). SwiftUI presents an
/// app's first scene at launch, and the modifier that says not to,
/// `defaultLaunchBehavior(.suppressed)`, needs macOS 15 and can't be used
/// behind `#available` inside a SceneBuilder. So there are two App types:
/// macOS 15 and later use the modifier, macOS 14 closes the Library window
/// SwiftUI presents at launch before it's drawn (LaunchPresentation). No
/// extra scene or status item is needed for either, so the menu bar
/// panel's status item keeps the name ("Item-0") and saved position and
/// visibility it had before.
///
/// AppDelegate opens the Library itself for a new install and when Aktar
/// is opened again while it runs.
@main
enum AktarMain {
    @MainActor static func main() {
        if #available(macOS 15, *) {
            AktarApp.main()
        } else {
            LaunchPresentation.suppressesLibrary = true
            AktarLegacyApp.main()
        }
    }
}

@available(macOS 15, *)
struct AktarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        AktarScenes.library(appDelegate: appDelegate)
            .defaultLaunchBehavior(.suppressed)
        AktarScenes.windows(appDelegate: appDelegate)
    }
}

/// macOS 14 (see AktarMain).
struct AktarLegacyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        AktarScenes.library(appDelegate: appDelegate)
        AktarScenes.windows(appDelegate: appDelegate)
    }
}

/// The scenes both App types share.
@MainActor
enum AktarScenes {
    static func library(appDelegate: AppDelegate) -> some Scene {
        Window("Library", id: "library") {
            ReleasedWhenClosed(suppressedAtLaunch: true) {
                LibraryView()
                    .environment(appDelegate.appState)
                    .modelContext(appDelegate.appState.repository.modelContext)
            }
        }
        // The page's name and count are in the title bar, next to the toolbar.
        .windowToolbarStyle(.unified)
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
                Button("New Note\u{2026}") { NoteWindowController.shared.show(appState: appDelegate.appState) }
                    .keyboardShortcut("n")
                    .disabled(appDelegate.appState.destinationStore.destinations.isEmpty)
                if appDelegate.appState.uploadManager.edgeLimitDestination != nil {
                    Button("Upload with a Download Limit\u{2026}") { EdgeLinkActions.uploadWithLimit(appState: appDelegate.appState) }
                }
            }
        }
    }

    @SceneBuilder
    static func windows(appDelegate: AppDelegate) -> some Scene {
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
}

/// macOS 14 only: SwiftUI presents the Library at launch, and
/// ReleasedWhenClosed hides that window before it's drawn and closes it on
/// the next run loop turn. A Library someone asked for always shows: any
/// window request (a new install, aktar://library, the panel, reopening
/// Aktar) sets `libraryRequested`, which ends the suppression and keeps a
/// window that was about to be closed; so does the end of launch.
@MainActor
enum LaunchPresentation {
    static var suppressesLibrary = false
    static var libraryRequested = false

    static func windowRequested() {
        suppressesLibrary = false
        libraryRequested = true
    }
}
