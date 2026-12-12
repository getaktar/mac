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
   notification never shows the text, which may hold a secret. On the Mac
   a card in the bottom-right corner takes the notification's place: the
   line count, a preview of what was copied and a Plain Text / Markdown /
   JSON switch that copies this text again in that format (the setting
   stays as it is). The card doesn't bring Aktar to the front, is hidden
   from screenshots and recordings, and goes after 8 seconds unless the
   pointer is on it; Esc closes it.
4. Nothing found: a dialog (on the Mac, the same card) with a hint to
   select the text. On Windows the
   clipboard goes back to what it held before the snipping bar.
5. The screenshot file is deleted right away.

## Formats (Settings, next to the shortcut)

What goes on the clipboard: **Plain text** (the default, as above),
**Markdown** or **JSON**. Every platform turns what its engine read into
the same rows of cells first, then writes the format the same way;
`docs/text-from-screen-vectors.json` holds cases the Mac and the desktop
app both test against (the desktop app keeps a copy, checked equal).

### Pieces and rows

A piece is a run of text with its box, in fractions of the image (0 to 1,
origin top left): Vision's observations on the Mac; on Windows each OCR
line's words, and on Linux Tesseract's `tsv` words of one line, split into
pieces where the gap between two words is wider than the line's tallest
word (a table's columns).

1. Pieces sorted by the middle of their box, top first (ties: left first,
   then by text).
2. A piece joins the current row when its middle is less than half the
   row's first piece's height away from that piece's middle; otherwise it
   starts a row.
3. A row's cells are its pieces left to right (ties: by text), each
   trimmed. Empty pieces are dropped before anything else.

### Plain text

Cells joined by a tab, rows by a newline. Nothing else changes.

### Markdown

- A table is two or more rows in a row that each have two or more cells.
  Its first row is the header, then `| --- |` for each column. A row with
  fewer cells than the widest row is padded with empty cells at the end.
  In cells, `\` becomes `\\`, `|` becomes `\|`.
- Other rows are lines of text, cells joined by one space, written as they
  are (no escaping: it's text to paste).
- A blank line between a table and the text around it; nothing else.

### JSON

```json
{"format": "aktar-text", "version": 1, "text": "<the plain text>",
 "rows": [{"cells": [{"text": "Name", "box": [0.1, 0.05, 0.2, 0.04]}]}]}
```

`box` is `[x, y, width, height]` (top left, fractions) rounded to 4
places. Key order and spacing aren't part of the format.

## Where

- Mac: `Capture/TextRecognition.swift` (tested), `Capture/ScreenTextReader.swift`,
  `KeyboardShortcuts.Name.copyTextFromScreen`, setting `textFromScreenFormat`.
- Windows/Linux: `src-tauri/src/text_reader.rs`, `src-tauri/src/text_format.rs`
  (tested, with the vectors in `src-tauri/tests/fixtures/text-from-screen-vectors.json`),
  `AppShortcut::CopyText`, tray item `copy-text`, command `copy_text_from_screen`,
  setting `text_format`.
