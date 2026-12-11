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

    @State private var checkedAt: Date?
    @State private var duration: TimeInterval = 0

    private var sorted: [BucketCheck.Result] {
        func rank(_ level: BucketCheck.Level) -> Int {
            switch level {
            case .problem: 0
            case .warning: 1
            case .unknown: 2
            case .ok: 3
            case .info: 4
            }
        }
        return results.enumerated().sorted { lhs, rhs in
            (rank(lhs.element.level), lhs.offset) < (rank(rhs.element.level), rhs.offset)
        }
        .map(\.element)
    }

    private var headline: String {
        let problems = results.filter { $0.level == .problem }.count
        let suggestions = results.filter { $0.level == .warning || $0.level == .info }.count
        if results.isEmpty { return String(localized: "Checking the bucket\u{2026}") }
        if problems == 0 && suggestions == 0 { return String(localized: "Everything looks right") }
        let problemText = problems == 1 ? String(localized: "1 problem") : String(localized: "\(problems) problems")
        let suggestionText = suggestions == 1 ? String(localized: "1 suggestion") : String(localized: "\(suggestions) suggestions")
        if problems == 0 { return suggestionText }
        if suggestions == 0 { return problemText }
        return "\(problemText), \(suggestionText)"
    }

    private var subtitle: String {
        var parts = [config.name, config.preset.displayName, String(localized: "bucket \(config.bucket)")]
        if checkedAt != nil {
            parts.append(String(localized: "checked just now in \(Int(duration.rounded(.up))) s"))
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        Image(systemName: "stethoscope")
                            .font(.title2)
                            .foregroundStyle(AktarColor.signal)
                            .frame(width: 48, height: 48)
                            .background(AktarColor.signalSoft, in: RoundedRectangle(cornerRadius: 12))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: headline).font(.title3.weight(.semibold))
                            Text(verbatim: subtitle).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button {
                            Task { await check() }
                        } label: {
                            Label(isChecking ? LocalizedStringKey("Checking\u{2026}") : LocalizedStringKey("Check Again"), systemImage: "arrow.clockwise")
                        }
                        .disabled(isChecking || isFixing)
                    }
                    VStack(spacing: 0) {
                        if isChecking && results.isEmpty {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Checking the bucket\u{2026}")
                            }
                            .padding(16)
                        }
                        ForEach(Array(sorted.enumerated()), id: \.element.id) { index, result in
                            if index > 0 { Divider() }
                            row(result)
                        }
                    }
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: AktarRadius.card))
                    .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(Color.primary.opacity(0.08)))
                    if let fixError {
                        Label(fixError, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    }
                    Text("Aktar only reads the bucket settings, with this destination\u{2019}s keys plus one anonymous listing. Fixes ask before changing anything.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
            }
            Divider()
            HStack {
                Button("Copy Report", systemImage: "doc.on.doc") { ClipboardService.copy(report) }
                    .disabled(results.isEmpty)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .background(SettingsColor.page)
        .frame(width: 640, height: 660)
        .task { await check() }
    }

    private var report: String {
        ([headline, subtitle, ""] + sorted.map { result in
            var line = "[\(label(result.level))] \(result.title)"
            if let detail = result.detail { line += ": \(detail)" }
            if let fix = result.fix { line += " \(fix)" }
            return line
        }).joined(separator: "\n")
    }

    @ViewBuilder
    private func row(_ result: BucketCheck.Result) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol(result.level))
                .font(.title3)
                .foregroundStyle(color(result.level))
                .frame(width: 24)
                .help(label(result.level))
            VStack(alignment: .leading, spacing: 3) {
                Text(result.title).font(.body.weight(.medium))
                if let detail = result.detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let fix = result.fix {
                    Text(fix).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if let action = result.action {
                actionButton(action)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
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
        let started = Date.now
        results = await BucketCheckRunner.run(provider)
        duration = Date.now.timeIntervalSince(started)
        checkedAt = .now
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
        case .ok: "checkmark.circle"
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .problem: "exclamationmark.circle"
        case .unknown: "questionmark.circle"
        }
    }

    private func color(_ level: BucketCheck.Level) -> Color {
        switch level {
        case .ok: AktarColor.successIcon
        case .info: .secondary
        case .warning: AktarColor.warning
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
