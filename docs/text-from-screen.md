# Copy Text from Screen

Select an area of the screen and its text goes on the clipboard, read on
the device. Nothing is uploaded. Mac, Windows and Linux; mobile has no
screen to select from.

## Starting it

- Mac: the panel's More menu (Copy Text from Screen…) or its shortcut in
  Settings > Shortcuts (unset by default).
- Windows/Linux: the text button in the panel header, the tray menu or its
  shortcut in Settings > Shortcuts (unset by default).

## What happens

1. The system's screenshot tool takes an area, as for Read QR Code
   (docs/qr-from-screen.md). Esc cancels quietly.
2. The text is read on the device:
   - Mac: Vision (`VNRecognizeTextRequest`, accurate, language correction
     on, languages detected automatically, the Mac's preferred languages
     first). Pieces on one line are joined by a tab (a table's cells),
     lines by a newline.
   - Windows: Windows.Media.Ocr in the languages installed for the user.
     None installed with OCR: a dialog says where to add one (Settings >
     Time & language > Language & region).
   - Linux: Tesseract (`tesseract <image> stdout -l <all installed>`) when
     it's installed; otherwise a dialog asks to install `tesseract-ocr`.
3. Text found: it's copied, and a notification says how many lines. The
   notification never shows the text, which may hold a secret.
4. Nothing found: a dialog with a hint to select the text. On Windows the
   clipboard goes back to what it held before the snipping bar.
5. The screenshot file is deleted right away.

## Where

- Mac: `Capture/TextRecognition.swift` (tested), `Capture/ScreenTextReader.swift`,
  `KeyboardShortcuts.Name.copyTextFromScreen`.
- Windows/Linux: `src-tauri/src/text_reader.rs`, `AppShortcut::CopyText`,
  tray item `copy-text`, command `copy_text_from_screen`.
