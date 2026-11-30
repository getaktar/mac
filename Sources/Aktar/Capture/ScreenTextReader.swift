import AppKit

/// Copy Text from Screen: select an area with macOS's screenshot tool, and
/// its text goes on the clipboard (docs/text-from-screen.md). Nothing is
/// uploaded; the screenshot is deleted right away.
enum ScreenTextReader {
    @MainActor
    static func copyTextFromScreen() async {
        guard let input = await ScreenCapture.captureWithSystemTool() else { return }
        let url = input.fileURL
        let languages = Locale.preferredLanguages
        let text = await Task.detached { TextRecognition.text(in: url, languages: languages) }.value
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
        NotificationService.notifyTextCopied(text)
    }
}
