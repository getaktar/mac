import AppKit

/// Read QR Code: select an area of the screen with macOS's screenshot tool
/// and read the QR codes in it (docs/qr-from-screen.md). Nothing is
/// uploaded. A link is never opened on its own: the user picks Open Link or
/// Copy, since a code can point anywhere.
enum QRCodeReader {
    /// Runs the whole thing from the menu bar or the shortcut.
    @MainActor
    static func readFromScreen() async {
        guard let input = await ScreenCapture.captureWithSystemTool() else { return }
        let codes = QRPayloads.payloads(in: input.fileURL)
        try? FileManager.default.removeItem(at: input.fileURL.deletingLastPathComponent())
        show(codes)
    }

    @MainActor
    private static func show(_ codes: [String]) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        guard !codes.isEmpty else {
            alert.messageText = String(localized: "No QR code found")
            alert.informativeText = String(localized: "Select an area with the whole code in it, then try again.")
            alert.runModal()
            return
        }
        let text = codes.joined(separator: "\n")
        let link = codes.count == 1 ? QRPayloads.webLink(codes[0]) : nil
        alert.messageText = codes.count == 1 ? String(localized: "QR code") : String(localized: "\(codes.count) QR codes")
        // Long payloads are cut in the alert; Copy takes all of it.
        alert.informativeText = text.count > 600 ? String(text.prefix(600)) + "\u{2026}" : text
        if link != nil { alert.addButton(withTitle: String(localized: "Open Link")) }
        alert.addButton(withTitle: String(localized: "Copy"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let response = alert.runModal()
        switch (link, response) {
        case (let link?, .alertFirstButtonReturn):
            NSWorkspace.shared.open(link)
        case (.some, .alertSecondButtonReturn), (nil, .alertFirstButtonReturn):
            ClipboardService.copy(text)
        default:
            break
        }
    }
}
