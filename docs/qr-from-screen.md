# Read QR Code

Read the QR codes in an area of the screen, without uploading anything.
Mac and Windows/Linux. Mobile has no screen to select from (the system
camera already reads codes), so it isn't there.

## Starting it

- Mac: the panel's More menu (Read QR Code…), or its shortcut in Settings >
  Shortcuts (unset by default).
- Windows/Linux: the QR button in the panel header, the tray menu (Read QR
  Code…), or its shortcut in Settings > Shortcuts (unset by default).

## What happens

1. The system's own screenshot tool takes an area, whatever Capture tool is
   picked in Settings: `screencapture -i` on the Mac, the snipping bar on
   Windows, the desktop's screenshot portal on Linux. Esc cancels quietly.
2. The codes are read on the device: Vision (`VNDetectBarcodesRequest`, QR
   and Micro QR) on the Mac, the `rqrr` crate on Windows/Linux. Several codes
   come in reading order (top to bottom, then left to right), each once.
3. A dialog shows what they say (the first 600 characters; Copy takes all).
   On the Mac it's a card in the bottom-right corner instead, with a
   scrolling preview, hidden from screenshots, that stays until a choice,
   Close or Esc:
   - one web link (`http`/`https` with a host): Open Link, Copy, Cancel
     (the card shows the link's host);
   - anything else, or several codes: Copy (all of them, one per line),
     Cancel;
   - none: "No QR code found" with a hint to select the whole code.
4. Open Link opens the browser. A link is never opened on its own, and other
   schemes (`aktar://`, `file:`, Wi-Fi codes) can only be copied.
5. The screenshot file is deleted right away. On Windows the snipping bar
   leaves the snip on the clipboard; unless Copy was picked, the clipboard
   goes back to what it held before.

## Where

- Mac: `Capture/QRPayloads.swift` (decoding, tested), `Capture/QRCodeReader.swift`
  (flow), `Capture/ScreenReadResult.swift` (the card, shared with Copy Text
  from Screen), `KeyboardShortcuts.Name.readQRCode`.
- Windows/Linux: `src-tauri/src/qr_reader.rs`, `capture::screenshot_for_reading`,
  `AppShortcut::ReadQrCode`, tray item `read-qr`, command `read_qr_code`.
