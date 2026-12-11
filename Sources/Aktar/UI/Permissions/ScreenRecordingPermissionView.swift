import AppKit
import SwiftUI

/// "Allow screen recording": the three steps in System Settings, and a
/// wait that notices the permission on its own. Shown when a capture or a
/// recording starts without it.
struct ScreenRecordingPermissionView: View {
    /// A capture that can use macOS's own tool meanwhile.
    var offersSystemTool = false
    let onOpenSettings: () -> Void
    let onSystemTool: () -> Void
    let onClose: () -> Void

    @State private var granted = ScreenCapture.hasPermission
    @State private var showsWhy = false
    @State private var waitedLong = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "viewfinder")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(AktarColor.signal)
                    .frame(width: 48, height: 48)
                    .background(RoundedRectangle(cornerRadius: 12).fill(AktarColor.signalSoft))

                VStack(alignment: .leading, spacing: 6) {
                    Text("Allow screen recording")
                        .font(.system(size: 17, weight: .bold))
                    Text("Capture needs this permission from macOS. Nothing leaves your Mac until you choose to upload.")
                        .font(AktarFont.Sheet.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 10) {
                    step(1, "Open System Settings \u{203A} Privacy & Security")
                    step(2, "Turn on Aktar under Screen & System Audio Recording")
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
                    Text("macOS asks before any app can see what\u{2019}s on the screen. Aktar reads the screen only while you capture or record, on this Mac, and uploads only what you choose.")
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
            // CGPreflightScreenCaptureAccess turns true once it's allowed.
            var seconds = 0
            while !Task.isCancelled && !granted {
                try? await Task.sleep(for: .seconds(1))
                seconds += 1
                granted = ScreenCapture.hasPermission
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
            Text(text).font(.system(size: 13))
        }
    }
}

/// The permission window: one at a time, in front, closes itself once the
/// permission is there.
@MainActor
final class ScreenRecordingPermissionWindow: NSObject, NSWindowDelegate {
    static let shared = ScreenRecordingPermissionWindow()
    private var window: NSWindow?

    /// `systemTool`: offered as "Use macOS Screenshot" for this capture.
    func show(systemTool: (() -> Void)? = nil) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        let view = ScreenRecordingPermissionView(
            offersSystemTool: systemTool != nil,
            onOpenSettings: {
                // Lists Aktar on that page (the first time, macOS may also
                // ask itself); the page opens when it doesn't.
                if !CGRequestScreenCaptureAccess() { SystemSettingsLink.open(.screenRecording) }
            },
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

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
    }
}
