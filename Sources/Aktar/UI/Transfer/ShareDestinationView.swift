import AppKit
import SwiftUI

/// "Share to Another Device": a destination and its keys as a QR code for
/// Aktar on another device, encrypted with a transfer code shown next to
/// it. The code is never in the QR code or the copied link, so a photo of
/// the screen or a forwarded link isn't enough on its own.
struct ShareDestinationView: View {
    /// Without and, when this destination holds history sync, with the
    /// sync key (docs/history-sync.md, "With a QR transfer").
    let plainLink: String
    let syncLink: String?
    let code: String
    var name: String = ""
    /// When the window closes and the code stops working.
    var expires: Date = .now.addingTimeInterval(600)
    var onDone: () -> Void = {}

    @State private var didCopyLink = false
    @State private var didCopyCode = false
    /// Include History Sync: off unless chosen.
    @State private var includeSync = false

    private var link: String { includeSync ? syncLink ?? plainLink : plainLink }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Share \u{201C}\(name)\u{201D} with another device")
                        .font(AktarFont.Sheet.title)
                    Text("On the other device, choose Import from Another Device, scan this code and type the transfer code.")
                        .font(AktarFont.Sheet.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let image = QRCodeRenderer.image(for: link) {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .frame(width: 180, height: 180)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.white))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text("QR Code"))
                }

                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        Text(verbatim: DestinationTransfer.displayCode(code))
                            .font(.system(size: 24, weight: .bold, design: .monospaced))
                            .tracking(2)
                            .textSelection(.enabled)
                            .accessibilityLabel(Text("Transfer Code"))
                        Button {
                            copyCode()
                        } label: {
                            Label(didCopyCode ? "Copied" : "Copy", systemImage: "doc.on.doc")
                        }
                        .controlSize(.small)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Expires in \(remaining(at: context.date))")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AktarColor.warning)
                            .monospacedDigit()
                    }
                }
                .frame(maxWidth: .infinity)

                if syncLink != nil {
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Include History Sync", isOn: $includeSync)
                        Text("The other device can read your synced history without typing the passphrase.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Label("The code carries this destination\u{2019}s keys, encrypted. Scan it only on your own devices.", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: AktarRadius.card).fill(Color.primary.opacity(0.06)))
            }
            .padding(20)

            Divider()
            HStack {
                Button("Copy Transfer Link") { copyLink() }
                if didCopyLink {
                    Text("Link copied. Share the transfer code separately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button("Done", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(14)
        }
        .frame(width: 400)
    }

    /// "9:41" until the window closes.
    private func remaining(at date: Date) -> String {
        let seconds = max(0, Int(expires.timeIntervalSince(date).rounded(.up)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// The code is typed on the other device, so it's copied as a secret
    /// (cleared from the clipboard later like the link).
    private func copyCode() {
        let changeCount = ClipboardService.copySecret(code)
        ShareDestinationWindowController.shared.linkCopied(code, changeCount: changeCount)
        didCopyCode = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopyCode = false
        }
    }

    /// Only the link: the code has to travel another way.
    private func copyLink() {
        let changeCount = ClipboardService.copySecret(link)
        ShareDestinationWindowController.shared.linkCopied(link, changeCount: changeCount)
        didCopyLink = true
        Task {
            try? await Task.sleep(for: .seconds(4))
            didCopyLink = false
        }
    }
}

/// The "Share to Another Device" window. One at a time; every opening
/// makes a new code, and closing it (by hand or after 10 minutes) forgets it.
@MainActor
final class ShareDestinationWindowController: NSObject, NSWindowDelegate {
    static let shared = ShareDestinationWindowController()
    static let lifetime: Duration = .seconds(10 * 60)

    private var window: NSWindow?
    private var closeTask: Task<Void, Never>?
    private var sealTask: Task<Void, Never>?
    /// The link this window copied, cleared from the clipboard when the
    /// window closes unless something else was copied since.
    private var copiedLink: (link: String, changeCount: Int)?

    func linkCopied(_ link: String, changeCount: Int) {
        copiedLink = (link, changeCount)
    }

    /// Reads the keys first; if they're gone, says so instead.
    func show(_ destination: DestinationConfig, customTemplate: String, syncKey: SyncKeyMaterial? = nil) {
        let credentials: StorageCredentials
        do {
            credentials = try KeychainService.load(for: destination.id)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = destination.name
            alert.informativeText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }

        close()
        // Aktar Edge's key goes along, so the other device can use it.
        let edgeKey = destination.edge != nil ? EdgeKeychain.load(for: destination.id) : nil
        let payload = DestinationTransfer.Payload(destination: destination, credentials: credentials, customTemplate: customTemplate, edgeKey: edgeKey)
        let withSync: DestinationTransfer.Payload? = syncKey.map { key in
            var copy = payload
            copy.sync = key
            return copy
        }
        let code = DestinationTransfer.generateCode()
        sealTask = Task {
            // The key derivation is slow on purpose; keep it off the main thread.
            let links = try? await Task.detached(priority: .userInitiated) {
                (try DestinationTransfer.seal(payload, code: code), try withSync.map { try DestinationTransfer.seal($0, code: code) })
            }.value
            guard !Task.isCancelled else { return }
            guard let links else {
                NSSound.beep()
                return
            }
            let expires = Date.now.addingTimeInterval(TimeInterval(Self.lifetime.components.seconds))
            present(ShareDestinationView(plainLink: links.0, syncLink: links.1, code: code, name: destination.name, expires: expires) { [weak self] in
                self?.close()
            }, title: destination.name)
        }
    }

    private func present(_ view: ShareDestinationView, title: String) {
        NotificationCenter.default.post(name: .aktarClosePanel, object: nil)
        let hosting = NSHostingController(rootView: view)
        let window = self.window ?? {
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            // The QR code and code carry the access keys: keep them out of
            // screenshots, screen recordings and screen sharing.
            window.sharingType = .none
            window.delegate = self
            return window
        }()
        window.contentViewController = hosting
        window.title = title
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        window.makeKeyAndOrderFront(nil)

        closeTask?.cancel()
        closeTask = Task { [weak self] in
            try? await Task.sleep(for: Self.lifetime)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    func close() {
        sealTask?.cancel()
        sealTask = nil
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        closeTask?.cancel()
        closeTask = nil
        if let copiedLink {
            ClipboardService.clearIfStillCopied(copiedLink.link, changeCount: copiedLink.changeCount)
            self.copiedLink = nil
        }
        // Drops the view, and with it the code and the link.
        window?.contentViewController = nil
    }
}
