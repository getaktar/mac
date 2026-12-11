import SwiftUI

/// Where the onboarding window starts (the empty panel's links).
enum OnboardingStart {
    case importing
    case guide
}

struct OnboardingView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var sheet: Sheet?

    private enum Sheet: Identifiable {
        case picker
        case form(ProviderPreset)
        case guide
        case importing

        var id: String {
            switch self {
            case .picker: "picker"
            case .form(let preset): "form" + preset.rawValue
            case .guide: "guide"
            case .importing: "importing"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .padding(.bottom, 14)
            Text("Your files. Your storage.")
                .font(.system(size: 22, weight: .bold))
                .multilineTextAlignment(.center)
            Text("Upload files to your own storage, then instantly copy a shareable URL.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Text("No account. No proprietary cloud. Your files stay yours.")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.top, 4)

            Spacer(minLength: 20)

            VStack(spacing: 8) {
                Button { sheet = .picker } label: {
                    Text("Connect Storage").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                Button { sheet = .importing } label: {
                    Label("Import from Another Device", systemImage: "qrcode")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            HStack(spacing: 4) {
                Text("No bucket yet?").foregroundStyle(.secondary)
                Button("Create one step by step") { sheet = .guide }
                    .buttonStyle(.link)
            }
            .font(.system(size: 12))
            .padding(.top, 14)
        }
        .padding(.horizontal, 44)
        .padding(.top, 36)
        .padding(.bottom, 24)
        .frame(width: 440, height: 440)
        .onAppear(perform: openRequestedStart)
        .onChange(of: appState.requestedOnboardingStart) { openRequestedStart() }
        // The guide and the import save the destination before their
        // sheet closes (the import also from Cancel in its Edit form).
        .sheet(item: $sheet, onDismiss: {
            if !appState.destinationStore.destinations.isEmpty {
                dismissWindow(id: "onboarding")
            }
        }) { current in
            switch current {
            case .picker:
                ProviderPickerView { pick in
                    switch pick {
                    case .quickR2: sheet = .guide
                    case .preset(let preset): sheet = .form(preset)
                    case .importFile: sheet = nil
                    }
                } onCancel: {
                    sheet = nil
                }
            case .form(let preset):
                DestinationFormView(existing: nil, initialPreset: preset) { config, credentials in
                    var config = config
                    config.isDefault = true
                    appState.destinationStore.add(config)
                    try? KeychainService.save(credentials, for: config.id)
                    sheet = nil
                }
            case .guide:
                CloudflareSetupView { sheet = nil }
            case .importing:
                ImportDestinationView { sheet = nil }
            }
        }
    }

    private func openRequestedStart() {
        guard let start = appState.requestedOnboardingStart else { return }
        appState.requestedOnboardingStart = nil
        switch start {
        case .importing: sheet = .importing
        case .guide: sheet = .guide
        }
    }
}
