import AppKit

/// Read QR Code: select an area of the screen with macOS's screenshot tool
/// and read the QR codes in it (docs/qr-from-screen.md). Nothing is
/// uploaded. A link is never opened on its own: the user picks Open Link or
/// Copy in the result card (`ScreenReadResultCard`), since a code can point
/// anywhere.
enum QRCodeReader {
    /// Runs the whole thing from the menu bar or the shortcut.
    @MainActor
    static func readFromScreen() async {
        guard let input = await ScreenCapture.captureWithSystemTool() else { return }
        let codes = QRPayloads.payloads(in: input.fileURL)
        try? FileManager.default.removeItem(at: input.fileURL.deletingLastPathComponent())
        if codes.isEmpty {
            ScreenReadResultCard.shared.show(.nothing(
                title: String(localized: "No QR code found"),
                hint: String(localized: "Select an area with the whole code in it, then try again.")
            ))
        } else {
            ScreenReadResultCard.shared.show(.qrCodes(codes))
        }
    }
}
