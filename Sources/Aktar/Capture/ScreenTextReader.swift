import AppKit

/// Copy Text from Screen: select an area with macOS's screenshot tool, and
/// its text goes on the clipboard as plain text, Markdown or JSON
/// (docs/text-from-screen.md), and a card shows it. Nothing is uploaded;
/// the screenshot is deleted right away.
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
            ScreenReadResultCard.shared.show(.nothing(
                title: String(localized: "No text found"),
                hint: String(localized: "Select an area with the text in it, then try again.")
            ))
            return
        }
        ClipboardService.copy(text)
        // The card can copy it again in another format.
        ScreenReadResultCard.shared.show(.text(rows: rows))
    }
}
