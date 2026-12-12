import AVFoundation
import SwiftUI

/// Settings > Recording: webcam, clicks, cursor highlight and keystrokes
/// (docs/recording-tools.md, part 2). All off by default.
struct RecordingEffectsCard: View {
    @AppStorage(RecordingSettings.webcamKey) private var webcam = ""
    @AppStorage(RecordingSettings.webcamSizeKey) private var webcamSize = WebcamBubble.Size.medium.rawValue
    @AppStorage(RecordingSettings.webcamShapeKey) private var webcamShape = WebcamBubble.Shape.round.rawValue
    @AppStorage(RecordingSettings.showsClicksKey) private var showsClicks = false
    @AppStorage(RecordingSettings.highlightsCursorKey) private var highlightsCursor = false
    @AppStorage(RecordingSettings.showsKeysKey) private var showsKeys = false
    @AppStorage(RecordingSettings.keysModeKey) private var keysMode = KeystrokeFormatter.Mode.shortcuts.rawValue
    @State private var cameras: [AVCaptureDevice] = CameraPermission.devices()
    @State private var keysAllowed = InputMonitoringPermission.isGranted

    var body: some View {
        SettingsCard {
            RecordingPickerRow(title: "Webcam", subtitle: "A bubble with your camera in a corner of the recording; drag it while recording. macOS asks for access the first time.") {
                Picker("Webcam", selection: $webcam) {
                    Text("Off").tag("")
                    ForEach(cameras, id: \.uniqueID) { Text(verbatim: $0.localizedName).tag($0.uniqueID) }
                }
            }
            if !webcam.isEmpty {
                SettingsCardDivider()
                webcamLook
            }
            SettingsCardDivider()
            SettingsToggleRow(title: "Show clicks", subtitle: "A ring where you click; another color for right clicks.", isOn: $showsClicks)
            SettingsCardDivider()
            SettingsToggleRow(title: "Highlight the cursor", subtitle: "A soft yellow circle follows the pointer.", isOn: $highlightsCursor)
            SettingsCardDivider()
            SettingsToggleRow(title: "Show keystrokes", subtitle: "The keys you press, at the bottom of the recording. Keys are only read while recording and never kept. Needs Input Monitoring.", isOn: $showsKeys)
            if showsKeys {
                SettingsCardDivider()
                keysOptions
            }
        }
        .onChange(of: showsKeys) { _, on in
            guard on else { return }
            PermissionWindow.shared.ask(.inputMonitoring)
            keysAllowed = InputMonitoringPermission.isGranted
        }
        .onChange(of: webcam) { _, id in
            if !id.isEmpty { PermissionWindow.shared.ask(.camera) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            keysAllowed = InputMonitoringPermission.isGranted
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in cameras = CameraPermission.devices() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in cameras = CameraPermission.devices() }
    }

    private var webcamLook: some View {
        HStack {
            Text("Size and shape")
            Spacer()
            Picker("Size", selection: $webcamSize) {
                ForEach(WebcamBubble.Size.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .labelsHidden()
            .fixedSize()
            Picker("Shape", selection: $webcamShape) {
                ForEach(WebcamBubble.Shape.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .labelsHidden()
            .fixedSize()
        }
        .padding(12)
    }

    private var keysOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Keys to show")
                Spacer()
                Picker("Keys to show", selection: $keysMode) {
                    ForEach(KeystrokeFormatter.Mode.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if !keysAllowed {
                HStack {
                    Text("Turn Aktar on in System Settings > Privacy & Security > Input Monitoring. Until then, keys aren\u{2019}t shown.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open System Settings") { PermissionWindow.shared.show(.inputMonitoring) }
                }
            }
        }
        .padding(12)
    }
}

/// A row with a title, a caption and a picker on the right.
struct RecordingPickerRow<Content: View>: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey?
    @ViewBuilder var picker: Content

    var body: some View {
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
            picker
                .labelsHidden()
                .fixedSize()
        }
        .padding(12)
    }
}

/// Settings > Recording: Format and the GIF options
/// (docs/recording-tools.md, part 1).
struct RecordingFormatCard: View {
    @AppStorage(RecordingSettings.formatKey) private var format = RecordingSettings.Format.video.rawValue
    @AppStorage(RecordingSettings.gifFrameRateKey) private var frameRate = 15
    @AppStorage(RecordingSettings.gifWidthKey) private var width = 960
    @AppStorage(RecordingSettings.gifHighQualityKey) private var highQuality = false
    @AppStorage(RecordingSettings.gifLoopsKey) private var loops = true

    var body: some View {
        SettingsCard {
            RecordingPickerRow(title: "Format", subtitle: "A GIF is made from the recording when you stop, without sound. The video stays in Recent Captures.") {
                Picker("Format", selection: $format) {
                    ForEach(RecordingSettings.Format.allCases) { Text(verbatim: $0.title).tag($0.rawValue) }
                }
            }
            SettingsCardDivider()
            RecordingPickerRow(title: "GIF frame rate", subtitle: nil) {
                Picker("GIF frame rate", selection: $frameRate) {
                    ForEach(GIFOptions.frameRates, id: \.self) { Text("\($0) fps").tag($0) }
                }
            }
            SettingsCardDivider()
            RecordingPickerRow(title: "GIF width", subtitle: "Never larger than the recording.") {
                Picker("GIF width", selection: $width) {
                    ForEach(GIFOptions.widths, id: \.self) { Text(verbatim: GIFOptions.widthTitle($0)).tag($0) }
                }
            }
            SettingsCardDivider()
            RecordingPickerRow(title: "GIF quality", subtitle: "High dithers and makes a palette for every frame: smoother colors, larger files.") {
                Picker("GIF quality", selection: $highQuality) {
                    Text("Standard").tag(false)
                    Text("High").tag(true)
                }
            }
            SettingsCardDivider()
            SettingsToggleRow(title: "Loop GIFs", subtitle: "Plays again and again; off plays it once.", isOn: $loops)
        }
    }
}
