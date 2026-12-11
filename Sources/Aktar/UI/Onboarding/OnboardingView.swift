import SwiftUI

/// Where the onboarding window starts (the empty panel's links).
enum OnboardingStart {
    case importing
    case guide
}

struct OnboardingView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var showForm = false
    @State private var showImport = false
    @State private var showGuide = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Welcome").font(.largeTitle.bold())
            Text("Upload files to your own storage, then instantly copy a shareable URL.")
                .multilineTextAlignment(.center)
            Text("No account. No proprietary cloud. Your files stay yours.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Connect Storage") { showForm = true }
                .buttonStyle(.borderedProminent)
            Button("Import from Another Device") { showImport = true }
                .buttonStyle(.bordered)
        }
        .padding(40)
        .frame(width: 420, height: 340)
        .onAppear(perform: openRequestedStart)
        .onChange(of: appState.requestedOnboardingStart) { openRequestedStart() }
        .sheet(isPresented: $showGuide, onDismiss: {
            if !appState.destinationStore.destinations.isEmpty {
                dismissWindow(id: "onboarding")
            }
        }) {
            CloudflareSetupView { showGuide = false }
        }
        .sheet(isPresented: $showForm) {
            DestinationFormView(existing: nil) { config, credentials in
                var config = config
                config.isDefault = true
                appState.destinationStore.add(config)
                try? KeychainService.save(credentials, for: config.id)
                showForm = false
                dismissWindow(id: "onboarding")
            }
        }
        // The import saves the destination before its sheet closes, which
        // can also be from Cancel in its Edit form.
        .sheet(isPresented: $showImport, onDismiss: {
            if !appState.destinationStore.destinations.isEmpty {
                dismissWindow(id: "onboarding")
            }
        }) {
            ImportDestinationView { showImport = false }
        }
    }

    private func openRequestedStart() {
        guard let start = appState.requestedOnboardingStart else { return }
        appState.requestedOnboardingStart = nil
        switch start {
        case .importing: showImport = true
        case .guide: showGuide = true
        }
    }
}
