import SwiftUI

/// Settings > General > Transcripts (docs/local-transcripts.md, "Setting").
struct TranscriptSettingsSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        let queue = appState.transcripts
        SettingsSection(title: "Transcripts") {
            SettingsCard {
                SettingsToggleRow(
                    title: "Transcribe videos on this device",
                    subtitle: "Aktar makes captions for videos and audio on this device, with the speech model built into macOS. The audio stays on this Mac; macOS may download the model from Apple the first time.",
                    isOn: Binding(
                        get: { queue.isEnabled || isPreparing(queue.preparation) },
                        set: { queue.setEnabled($0) }
                    )
                )
                if case .preparing(let value) = queue.preparation {
                    SettingsCardDivider()
                    HStack(spacing: 10) {
                        Text("Getting the speech model ready\u{2026}").font(.callout)
                        ProgressView(value: value).frame(maxWidth: 200)
                        Spacer()
                        Button("Cancel") { queue.cancelPreparation() }
                    }
                    .padding(12)
                } else if case .failed(let reason) = queue.preparation {
                    SettingsCardDivider()
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                }
                SettingsCardDivider()
                HStack {
                    Text("Language")
                    Spacer()
                    Picker("Language", selection: Binding(get: { queue.language }, set: { queue.setLanguage($0) })) {
                        Text("Automatic").tag("")
                        if !queue.language.isEmpty && !queue.languages.contains(queue.language) {
                            Text(verbatim: SpeechEngine.displayName(queue.language)).tag(queue.language)
                        }
                        ForEach(queue.languages, id: \.self) { tag in
                            Text(verbatim: SpeechEngine.displayName(tag)).tag(tag)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .padding(12)
                if queue.current != nil || !queue.queued.isEmpty {
                    SettingsCardDivider()
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("\(queue.queued.count + (queue.current == nil ? 0 : 1)) waiting to be transcribed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                }
            }
        }
        .task { await queue.loadLanguages() }
    }

    private func isPreparing(_ preparation: TranscriptQueue.Preparation) -> Bool {
        if case .preparing = preparation { return true }
        return false
    }
}
