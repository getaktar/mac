import AppKit
import AVFoundation
import Speech
import SwiftUI

/// A macOS privacy permission Aktar asks for, each with its own page in
/// System Settings > Privacy & Security.
@MainActor
enum PermissionKind: Equatable {
    /// Capture and recording.
    case screenRecording
    /// Show Keystrokes in recordings.
    case inputMonitoring
    /// The webcam bubble and scanning a transfer QR code.
    case camera
    /// The microphone in recordings.
    case microphone
    /// Local transcripts.
    case speechRecognition

    var isGranted: Bool {
        switch self {
        case .screenRecording: ScreenCapture.hasPermission
        case .inputMonitoring: InputMonitoringPermission.isGranted
        case .camera: AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .speechRecognition: SFSpeechRecognizer.authorizationStatus() == .authorized
        }
    }

    /// Asked before and turned down (or blocked by a profile): only System
    /// Settings can change it now.
    var isDenied: Bool {
        switch self {
        case .screenRecording, .inputMonitoring: !isGranted
        case .camera: [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .video))
        case .microphone: [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
        case .speechRecognition: [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus())
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: "viewfinder"
        case .inputMonitoring: "keyboard"
        case .camera: "video"
        case .microphone: "mic"
        case .speechRecognition: "waveform"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .screenRecording: "Allow screen recording"
        case .inputMonitoring: "Allow Input Monitoring"
        case .camera: "Allow the camera"
        case .microphone: "Allow the microphone"
        case .speechRecognition: "Allow speech recognition"
        }
    }

    var reason: LocalizedStringKey {
        switch self {
        case .screenRecording: "Capture needs this permission from macOS. Nothing leaves your Mac until you choose to upload."
        case .inputMonitoring: "Show Keystrokes needs this permission from macOS. Until then, recordings don\u{2019}t show the keys you press."
        case .camera: "The webcam bubble and scanning a QR code from your other device need this permission from macOS."
        case .microphone: "Recording your voice needs this permission from macOS. Until then, recordings have no microphone sound."
        case .speechRecognition: "Captions for your videos and audio need this permission from macOS. Speech is recognized on this Mac only."
        }
    }

    /// Step 2: where the switch is.
    var settingsStep: LocalizedStringKey {
        switch self {
        case .screenRecording: "Turn on Aktar under Screen & System Audio Recording"
        case .inputMonitoring: "Turn on Aktar under Input Monitoring"
        case .camera: "Turn on Aktar under Camera"
        case .microphone: "Turn on Aktar under Microphone"
        case .speechRecognition: "Turn on Aktar under Speech Recognition"
        }
    }

    var why: LocalizedStringKey {
        switch self {
        case .screenRecording: "macOS asks before any app can see what\u{2019}s on the screen. Aktar reads the screen only while you capture or record, on this Mac, and uploads only what you choose."
        case .inputMonitoring: "macOS asks before any app can read the keyboard. Aktar reads keys only while a recording with Show Keystrokes runs, and never keeps them."
        case .camera: "macOS asks before any app can use the camera. Aktar turns it on only for the webcam bubble while you record, or while you scan a transfer code."
        case .microphone: "macOS asks before any app can hear the microphone. Aktar uses it only while you record with a microphone picked."
        case .speechRecognition: "macOS asks before any app can use speech recognition. Aktar sends no audio to Apple or anyone else: captions are made on this Mac."
        }
    }

    /// The anchor of its page in Privacy & Security.
    private var settingsAnchor: String {
        switch self {
        case .screenRecording: "Privacy_ScreenCapture"
        case .inputMonitoring: "Privacy_ListenEvent"
        case .camera: "Privacy_Camera"
        case .microphone: "Privacy_Microphone"
        case .speechRecognition: "Privacy_SpeechRecognition"
        }
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Open System Settings: macOS's own request while it hasn't asked yet
    /// (it lists Aktar on the page), then the page itself.
    @MainActor
    func request() {
        switch self {
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings() }
        case .inputMonitoring:
            if !InputMonitoringPermission.request() { openSettings() }
        case .camera, .microphone:
            let media: AVMediaType = self == .camera ? .video : .audio
            if AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
                AVCaptureDevice.requestAccess(for: media) { _ in }
            } else {
                openSettings()
            }
        case .speechRecognition:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in }
            } else {
                openSettings()
            }
        }
    }
}

/// "Allow …": the three steps in System Settings, and a wait that notices
/// the permission on its own. Shown when something needs a permission
/// macOS was told no to, or never asked for in a way that shows a prompt.
struct PermissionView: View {
    let kind: PermissionKind
    /// A capture that can use macOS's own tool meanwhile.
    var offersSystemTool = false
    let onOpenSettings: () -> Void
    let onSystemTool: () -> Void
    let onClose: () -> Void

    @State private var granted = false
    @State private var showsWhy = false
    @State private var waitedLong = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: kind.symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(AktarColor.signal)
                    .frame(width: 48, height: 48)
                    .background(RoundedRectangle(cornerRadius: 12).fill(AktarColor.signalSoft))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(kind.title)
                        .font(AktarFont.title)
                    Text(kind.reason)
                        .font(AktarFont.Sheet.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Open System Settings \u{203A} Privacy & Security")
                    step(2, kind.settingsStep)
                    step(3, "Come back here. Aktar notices on its own.")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: AktarRadius.card).fill(SettingsColor.card))
                .overlay(RoundedRectangle(cornerRadius: AktarRadius.card).strokeBorder(SettingsColor.line))

                if granted {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(AktarColor.successIcon)
                        .font(.system(size: 12, weight: .medium))
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for permission\u{2026}")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    if waitedLong {
                        Text("Already turned on? macOS may only apply it after Aktar restarts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if showsWhy {
                    Text(kind.why)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)

            Spacer(minLength: 0)
            Divider()
            HStack {
                Button(showsWhy ? "Hide" : "Why is this needed?") { showsWhy.toggle() }
                    .buttonStyle(.link)
                Spacer()
                if offersSystemTool {
                    Button("Use macOS Screenshot", action: onSystemTool)
                }
                Button("Not Now", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Open System Settings", action: onOpenSettings)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .background(SettingsColor.page)
        .task {
            // Each check turns true once it's allowed.
            granted = kind.isGranted
            var seconds = 0
            while !Task.isCancelled && !granted {
                try? await Task.sleep(for: .seconds(1))
                seconds += 1
                granted = kind.isGranted
                if seconds == 20 { waitedLong = true }
            }
            if granted {
                try? await Task.sleep(for: .seconds(1.2))
                onClose()
            }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            Text(verbatim: "\(number)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AktarColor.signalTextOnSoft)
                .frame(width: 20, height: 20)
                .background(Circle().fill(AktarColor.signalSoft))
                .accessibilityHidden(true)
            Text(text).font(.system(size: 13))
        }
    }
}

/// The permission window: one at a time, in front, closes itself once the
/// permission is there.
@MainActor
final class PermissionWindow: NSObject, NSWindowDelegate {
    static let shared = PermissionWindow()
    private var window: NSWindow?

    /// `systemTool` (screen recording only): offered as "Use macOS
    /// Screenshot" for this capture.
    func show(_ kind: PermissionKind, systemTool: (() -> Void)? = nil) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        let view = PermissionView(
            kind: kind,
            offersSystemTool: systemTool != nil,
            onOpenSettings: { kind.request() },
            onSystemTool: { [weak self] in
                self?.window?.close()
                systemTool?()
            },
            onClose: { [weak self] in self?.window?.close() }
        )
        let hosting = NSHostingController(rootView: view)
        let window = self.window ?? {
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.delegate = self
            return window
        }()
        window.contentViewController = hosting
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    /// For a setting just turned on: macOS's own prompt while it hasn't
    /// asked yet, this window once it was told no.
    func ask(_ kind: PermissionKind) {
        guard !kind.isGranted else { return }
        switch kind {
        case .camera, .microphone:
            let media: AVMediaType = kind == .camera ? .video : .audio
            if AVCaptureDevice.authorizationStatus(for: media) == .notDetermined {
                AVCaptureDevice.requestAccess(for: media) { _ in }
                return
            }
        case .speechRecognition:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in }
                return
            }
        case .screenRecording, .inputMonitoring:
            break
        }
        show(kind)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
    }
}
