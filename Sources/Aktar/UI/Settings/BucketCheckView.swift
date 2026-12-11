import SwiftUI

/// Check Bucket (docs/checks-and-extras.md, part 3): the list of checks
/// with OK / Warning / Problem and a one-line fix, opened from a
/// destination's settings.
struct BucketCheckView: View {
    let config: DestinationConfig
    let credentials: StorageCredentials
    /// Set Up Rules: the form's existing Delete after setup.
    var setUpExpiryRules: (() async -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var results: [BucketCheck.Result] = []
    @State private var isChecking = false
    @State private var isFixing = false
    @State private var fixError: String?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if isChecking && results.isEmpty {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Checking the bucket…")
                        }
                    }
                    ForEach(results) { result in
                        row(result)
                    }
                } header: {
                    Text("Bucket \(config.bucket)")
                } footer: {
                    Text("Read-only requests with this destination\u{2019}s keys, plus one anonymous listing. Nothing in the bucket is changed unless you click a fix.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let fixError {
                    Section {
                        Text(fixError).foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                Button(isChecking ? LocalizedStringKey("Checking…") : LocalizedStringKey("Check Again")) {
                    Task { await check() }
                }
                .disabled(isChecking || isFixing)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 520, height: 560)
        .task { await check() }
    }

    @ViewBuilder
    private func row(_ result: BucketCheck.Result) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol(result.level))
                .foregroundStyle(color(result.level))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(result.title).font(.headline)
                    Spacer()
                    Text(label(result.level))
                        .font(.caption)
                        .foregroundStyle(color(result.level))
                }
                if let detail = result.detail {
                    Text(detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if let fix = result.fix {
                    Text(fix).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let action = result.action {
                    actionButton(action)
                        .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func actionButton(_ action: BucketCheck.Action) -> some View {
        switch action {
        case .addAbortRule:
            Button("Add Rule") {
                Task { await fix { try await provider.addAbortMultipartRule() } }
            }
            .disabled(isFixing || isChecking)
        case .setUpExpiryRules:
            if let setUpExpiryRules {
                Button("Set Up Rules") {
                    Task {
                        await fix { await setUpExpiryRules() }
                    }
                }
                .disabled(isFixing || isChecking)
            }
        }
    }

    private var provider: S3Provider { S3Provider(config: config, credentials: credentials) }

    private func check() async {
        isChecking = true
        defer { isChecking = false }
        results = await BucketCheckRunner.run(provider)
    }

    private func fix(_ work: () async throws -> Void) async {
        isFixing = true
        defer { isFixing = false }
        do {
            try await work()
            fixError = nil
        } catch {
            fixError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        await check()
    }

    private func symbol(_ level: BucketCheck.Level) -> String {
        switch level {
        case .ok: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }

    private func color(_ level: BucketCheck.Level) -> Color {
        switch level {
        case .ok: .green
        case .info: .blue
        case .warning: .orange
        case .problem: .red
        case .unknown: .secondary
        }
    }

    private func label(_ level: BucketCheck.Level) -> String {
        switch level {
        case .ok: String(localized: "OK")
        case .info: String(localized: "Note")
        case .warning: String(localized: "Warning")
        case .problem: String(localized: "Problem")
        case .unknown: String(localized: "Not checked")
        }
    }
}
