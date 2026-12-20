import AVFoundation
import SwiftUI

/// Settings > Screen Recording (docs/screen-recording.md, part 1
/// "Options"): format and sound. Video and GIF options are inner pages.
struct RecordingSettingsSection: View {
    @Environment(AppState.self) private var appState
    @AppStorage(RecordingSettings.systemAudioKey) private var systemAudio = true
    @AppStorage(RecordingSettings.microphoneKey) private var microphone = ""
    @AppStorage(RecordingSettings.formatKey) private var format = RecordingSettings.Format.video.rawValue

    /// A GIF has no sound and isn't uploaded while recording.
    private var isGIF: Bool { format == RecordingSettings.Format.gif.rawValue }
    @State private var microphones: [AVCaptureDevice] = MicrophonePermission.devices()


    var body: some View {
        SettingsSection(title: "Recording") {
            SettingsCard {
                pickerRow("Format", subtitle: "A GIF is made from the recording when you stop, without sound. The video stays in Recent Captures.") {
                    Picker("Format", selection: $format) {
                        ForEach(RecordingSettings.Format.allCases) { Text(verbatim: $0.title).tag($0.rawValue) }
                    }
                }
                SettingsCardDivider()
                pickerRow("Microphone", subtitle: "Mixed with the system audio into one track. macOS asks for access the first time.") {
                    Picker("Microphone", selection: $microphone) {
                        Text("Off").tag("")
                        ForEach(microphones, id: \.uniqueID) { Text(verbatim: $0.localizedName).tag($0.uniqueID) }
                    }
                }
                .disabled(isGIF)
                SettingsCardDivider()
                SettingsToggleRow(title: "Record system audio", subtitle: "What the Mac plays, without Aktar\u{2019}s own sounds.", isOn: $systemAudio)
                    .disabled(isGIF)
                SettingsCardDivider()
                HStack {
                    Text("Drag an area, click a window or press F for the whole screen, then Record. Press the Record Screen shortcut again, or click the red dot in the menu bar, to stop.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Record Now") { appState.recordScreen() }
                }
                .padding(12)
            }
        }
        .onChange(of: microphone) { _, id in
            if !id.isEmpty { PermissionWindow.shared.ask(.microphone) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in microphones = MicrophonePermission.devices() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in microphones = MicrophonePermission.devices() }
    }

    private func pickerRow<Content: View>(_ title: LocalizedStringKey, subtitle: LocalizedStringKey?, @ViewBuilder picker: () -> Content) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            picker()
                .labelsHidden()
                .fixedSize()
        }
        .padding(12)
    }
}

/// Settings > Screen Recording > Video.
struct RecordingVideoCard: View {
    @AppStorage(RecordingSettings.codecKey) private var codec = RecordingSettings.Codec.h264.rawValue
    @AppStorage(RecordingSettings.frameRateKey) private var frameRate = 60
    @AppStorage(RecordingSettings.qualityKey) private var quality = RecordingSettings.Quality.standard.rawValue
    @AppStorage(RecordingSettings.showsCursorKey) private var showsCursor = true
    @AppStorage(RecordingSettings.uploadWhileRecordingKey) private var uploadWhileRecording = true
    @AppStorage(RecordingSettings.formatKey) private var format = RecordingSettings.Format.video.rawValue

    private var isGIF: Bool { format == RecordingSettings.Format.gif.rawValue }

    private var frameRates: [Int] {
        RecordingMath.frameRates(refreshRate: Double(NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60))
    }

    var body: some View {
        SettingsCard {
            RecordingPickerRow(title: "Video format", subtitle: "H.264 plays everywhere. HEVC makes smaller files; some older browsers and apps can\u{2019}t play it.") {
                Picker("Video format", selection: $codec) {
                    ForEach(RecordingSettings.Codec.allCases) { Text(verbatim: $0.title).tag($0.rawValue) }
                }
            }
            SettingsCardDivider()
            RecordingPickerRow(title: "Frame rate", subtitle: frameRates.contains(120) ? nil : "120 fps needs a display that refreshes at 120 Hz.") {
                Picker("Frame rate", selection: $frameRate) {
                    ForEach(frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                }
            }
            SettingsCardDivider()
            RecordingPickerRow(title: "Quality", subtitle: nil) {
                Picker("Quality", selection: $quality) {
                    ForEach(RecordingSettings.Quality.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }
            SettingsCardDivider()
            SettingsToggleRow(title: "Show the cursor", subtitle: "The pointer is drawn into the recording.", isOn: $showsCursor)
            SettingsCardDivider()
            SettingsToggleRow(
                title: "Upload while recording",
                subtitle: "The recording goes up while you record, so its link is ready when you press Stop. Needs \u{201C}Copy the link right away\u{201D} and an S3 destination.",
                isOn: $uploadWhileRecording
            )
            .disabled(isGIF)
        }
    }
}
