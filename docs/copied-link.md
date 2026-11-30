# Link to copy

Which of an upload's links goes on the clipboard. Same behavior in the Mac,
Windows/Linux and mobile apps.

## The choice

A destination setting, `copiedLink` in `destinations.json` (Upload Defaults
in its form, "Link to copy"):

| Value | Copied | Short link made |
| --- | --- | --- |
| missing (`best`) | The short link when one is made, else the share page's link when the destination writes pages, else the file's link. What every version before this one copied. | Yes, as Short Links says |
| `page` | The share page's link; the file's link when the destination writes no pages | No |
| `file` | The file's own link, also when a share page is written next to it | No |

- "The file's link" is the temporary (presigned) one when the destination
  makes temporary links, as before.
- "Copy as" still applies: Markdown, HTML and Custom format whichever link
  was chosen. With `page`, Markdown/HTML of an image or video still embeds
  the file, as for share pages today.
- An encrypted upload only opens through its page, so `file` copies the
  page link with its key, and neither `page` nor `file` shortens it.
- A gallery (several files dropped on a destination with share pages)
  copies the gallery's link whatever the choice; a folder or a multi-file
  drop without a gallery copies each file's chosen link.
- The local API's `short=1` still makes a short link; `short=0` and these
  choices skip it.
- A value this version doesn't know reads as missing.
- Not part of the QR transfer format yet: an imported destination starts
  with the default.

## Once, with Shift

Holding Shift while dropping files on the panel, pasting (Upload Clipboard
from the panel) or choosing files copies another link for those uploads.
Settings > General > "Holding Shift copies" picks which: Direct File Link
(default), Page Link, or Nothing Different (Shift does nothing). Option /
Alt is already "name each file first", so it isn't used for this. Mobile has
no Shift: only the destination setting.

## Where

- Mac: `Upload/CopiedLink.swift`, `UploadManager.format(...copied:)`,
  `shareText(...copied:)`, `copyEarlyLink`, `MenuBarView.shiftCopiedLink`.
- Windows/Linux: `src-tauri/src/copied_link.rs`, `uploads.rs`, the panel's
  drop handler (`shift_key_down`).
- Mobile: `src/lib/upload/copiedLink.ts`, the upload manager.
