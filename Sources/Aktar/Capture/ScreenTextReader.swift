import AppKit

/// Copy Text from Screen: select an area with macOS's screenshot tool, and
/// its text goes on the clipboard as plain text, Markdown or JSON
/// (docs/text-from-screen.md). Nothing is
/// uploaded; the screenshot is deleted right away.
enum ScreenTextReader {
    @MainActor
    static func copyTextFromScreen() async {
        guard let input = await ScreenCapture.captureWithSystemTool() else { return }
        let url = input.fileURL
        let languages = Locale.preferredLanguages
        let format = TextRecognition.Format.current
        let rows = await Task.detached { TextRecognition.rows(from: TextRecognition.pieces(in: url, languages: languages)) }.value
        let text = rows.isEmpty ? "" : TextRecognition.format(rows, as: format)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        guard !text.isEmpty else {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = String(localized: "No text found")
            alert.informativeText = String(localized: "Select an area with the text in it, then try again.")
            alert.runModal()
            return
        }
        ClipboardService.copy(text)
        // Lines read from the screen, not of the Markdown or JSON written.
        NotificationService.notifyTextCopied(lines: rows.count)
    }
}
