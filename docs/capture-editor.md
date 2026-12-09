# Aktar's own capture and editor

Decided 2026-12-08 (Ofis AKT-53): Aktar gets its own capture overlay and
annotation editor. The third-party tools of docs/capture-tools.md stay as
choices; the system tool stays available. This file is the spec Mac and
desktop (Windows, Linux) follow; mobile follows the "Mobile" part. It covers
Ofis AKT-53 (B1 overlay), 54 (B2 editor), 55 (B3 editable captures), 58 (B6
backdrop), 59 (B7 pin, color picker, ruler, timer), 60 (B8 quick access and
recent captures), 57 (B5 sensitive info), 56 (B4 scrolling capture), 61 (B9
step capture).

## Settings

"Capture with" (capture-tools.md) gets a new first entry, **Aktar**, which
becomes the default for new installs. Existing installs keep what they had
(the system tool unless they picked another); What's New mentions it.

New settings (Capture section), all app-level:

- **After a capture**: *Upload right away* (default, today's behaviour) /
  *Show the quick access overlay* / *Open the editor*.
- **Capture delay**: none (default), 3, 5, 10 seconds. A countdown shows
  near the cursor.
- **Check for sensitive info before uploading** (on by default): see
  "Sensitive info".
- **Keep captures for**: 7 / 30 (default) / 90 days / forever. Governs the
  local captures folder below.

## Capture overlay (AKT-53, 59)

The screen is frozen first (a still of every display) and the overlay is
drawn over the still, so menus and hover states stay as they were.

- Mac: ScreenCaptureKit (`SCScreenshotManager`), one borderless window per
  display at screen-saver level. Needs Screen Recording permission; without
  it, Capture says so with "Open System Settings" and falls back to the
  system tool for this capture.
- Windows: the still from Windows.Graphics.Capture or DXGI duplication for
  each monitor (a crate such as `xcap`), the overlay a full-screen
  borderless topmost Tauri window per monitor, per-monitor DPI aware.
- Linux X11: `xcap` stills and the same overlay. Linux Wayland: a still
  through xdg-desktop-portal Screenshot with `interactive=false` (GNOME and
  KDE ask once), then the same overlay; window mode is not offered on
  Wayland (no window list), only area and full screen. If the portal refuses,
  fall back to today's interactive portal dialog.

Modes and keys (same on every platform):

| Key | Action |
|---|---|
| drag | area |
| Space (while dragging) | move the area |
| Shift (while dragging) | square / keep ratio |
| click on a window (Mac, Windows, X11) | that window, with its shadow on the Mac when "Include window shadow" is on |
| F or Enter without an area | full screen of the display under the cursor |
| R | repeat the last area (same display, same rectangle) |
| C | copy the color under the cursor as `#RRGGBB` (toast "Copied #1A2B3C"), overlay stays |
| M | ruler: drag to measure; shows width, height and length in pixels of the still (physical pixels) |
| arrows | nudge the area by 1 px (Shift: 10 px) |
| Esc | cancel |
| Enter / double-click inside the area | take it |
| S | start a scrolling capture of the area (see below) |

Always shown: a magnifier (8x, 11x11 px grid, crosshair) next to the cursor
with its position and the color under it, and the area's size in pixels
while dragging. Pixel sizes are of the image that will be saved (Retina
pixels on the Mac).

After taking the area, a small toolbar under it: **Upload** (default action
from "After a capture"), **Edit**, **Copy**, **Save…**, **Pin**, **Steps**
(when a step session runs: "Add to Steps"). Enter does the default.

The capture is a PNG of the still cropped to the area, named like captures
today (`Screenshot <date> at <time>.png`), and goes into the captures
folder. Upload sends it through the usual capture path (routing as an
image, instant link, outbox, Undo, "Capture, upload and paste").

## Captures folder and editable captures (AKT-55)

Every capture made by Aktar (and every image opened in the editor) is kept
locally in `Captures/<id>/` in the app's data folder (Mac
`Application Support/Aktar/Captures`):

- `original.png`: the untouched capture;
- `document.json`: the editor document (format below), absent until edited;
- `rendered.png`: what was last exported (what went to the bucket).

`<id>` is a UUID. History records made from a capture get `captureId`, so
the Library can offer **Edit Again** on them: it opens the editor with the
document, and saving does a Replace File on the record (same key, same
link; the share page and thumbnails are refreshed as Replace File does
today). The bucket only ever gets the flat image; the layers stay on the
device and are not synced (History Sync carries `captureId` but another
device without the folder doesn't show Edit Again).

Captures older than the "Keep captures for" setting are deleted on start
and once a day, except ones whose record is starred. Edit Again on a record
whose capture folder is gone is hidden.

## Editor (AKT-54, 58)

A window with the image, a toolbar of tools, a style bar (color, width,
fill, font size) and Undo / Redo (unlimited, Cmd/Ctrl+Z, Shift+Cmd/Ctrl+Z).
Zoom with Cmd/Ctrl +/-/0 and pinch; scroll to pan.

Tools (key in brackets):

- Select / move (V): select, move, resize, delete (Backspace), duplicate
  (Cmd/Ctrl+D), bring to front / send to back.
- Arrow (A), Line (L), Rectangle (R), Ellipse (O): Shift keeps 45 degrees /
  square. Rectangle and ellipse can be filled.
- Pen (P): freehand, smoothed.
- Text (T): click to type, multi-line, with an optional background box.
- Highlighter (H): a translucent wide stroke (multiply).
- Step (N): numbered circles 1, 2, 3... in order of creation; deleting one
  renumbers the rest.
- Blur (B) and Pixelate (X): a rectangle whose content is blurred (Gaussian,
  radius 12 px of the image) or pixelated (blocks of 12 px, or the item's
`block`) in the export.
  The export never contains the original pixels under them.
- Crop (C): non-destructive, kept in the document.
- Stamp (S): one of a fixed set of emoji / symbols (check, cross, warning,
  question, star, heart, thumbs up, eyes, fire, 100).

Colors: 8 presets (red `#FF3B30` default, orange, yellow, green, blue,
purple, black, white) and a custom picker. Widths: 2, 4 (default), 8 px.

**Backdrop** (AKT-58), a panel in the editor: off (default) / solid color /
gradient (6 presets + two custom colors and an angle) / the image's own
blurred edges. Padding 0 to 200 px (default 64), corner radius of the image
0 to 40 px (default 12), shadow on/off, and an aspect ratio: auto (default),
16:9, 4:3, 1:1, 4:5, 9:16 (padding grows to fit). Applied at export, so it
can be changed later.

Actions: **Upload** (or **Save and Replace** when it came from a record),
**Copy**, **Save As…** (PNG, JPEG), **Pin**, **Cancel**. Closing with
changes asks.

### Document format (shared, version 1)

`document.json`, the same on every platform, so the format is testable
with shared vectors (`docs/capture-editor-vectors.json`): every platform
parses each vector, re-serialises it and gets equal JSON (key order free),
and the geometry helpers (step renumbering, crop + backdrop canvas size)
give the vector's expected numbers.

```json
{
  "format": "aktar-capture",
  "version": 1,
  "image": { "width": 2880, "height": 1800, "scale": 2 },
  "crop": { "x": 0, "y": 0, "width": 2880, "height": 1800 },
  "backdrop": null,
  "items": [
    { "id": "a1", "type": "arrow", "from": [100, 100], "to": [400, 260],
      "color": "#FF3B30", "width": 4 },
    { "id": "r1", "type": "rect", "x": 10, "y": 10, "width": 200, "height": 80,
      "color": "#FF3B30", "width": 4, "fill": null, "cornerRadius": 0 },
    { "id": "t1", "type": "text", "x": 50, "y": 300, "text": "Hello",
      "color": "#FFFFFF", "fontSize": 32, "background": "#FF3B30" },
    { "id": "s1", "type": "step", "x": 600, "y": 120, "number": 1,
      "color": "#FF3B30", "size": 40 },
    { "id": "b1", "type": "blur", "x": 900, "y": 40, "width": 300, "height": 60 },
    { "id": "p1", "type": "pen", "points": [[1, 2], [3, 4]], "color": "#000000",
      "width": 4 }
  ],
  "createdAt": "2026-12-08T10:00:00Z",
  "updatedAt": "2026-12-08T10:05:00Z"
}
```

- Coordinates are image pixels (not points), origin top left, numbers may be
  fractional. `scale` is informational (2 for a Retina capture).
- Item types: `arrow`, `line` (`from`, `to`), `rect`, `ellipse` (`x`, `y`,
  `width`, `height`, `fill` color or null), `pen` and `highlight`
  (`points`), `text`, `step`, `blur`, `pixelate` (rects; `pixelate` may
  have `block`, its block size in image pixels, 12 when absent), `stamp` (`x`, `y`,
  `size`, `symbol` one of `check cross warning question star heart thumbsup
  eyes fire hundred`). Every drawn item has `color` (`#RRGGBB`) and stroke
  items `width`. Items draw in array order.
- `crop`: null or a rectangle inside the image. `backdrop`: null or
  `{ "kind": "solid"|"gradient"|"blurred", "colors": ["#..."], "angle": 135,
     "padding": 64, "cornerRadius": 12, "shadow": true, "aspect": "auto"|"16:9"|"4:3"|"1:1"|"4:5"|"9:16" }`.
- Unknown item types are kept on save and skipped when drawing (newer
  versions); a `version` above 1 opens read-only with a note.

## Pin (AKT-59)

**Pin** puts the image in a borderless always-on-top window at its place on
screen (or centered), at 100% (points). Drag to move, scroll / pinch to
scale, Option/Alt+scroll for opacity (20 to 100%), double-click to open in
the editor, Esc or a hover close button to close. Context menu: Copy,
Upload, Edit, Save As…, Close. Several pins at once.

## Quick access overlay and recent captures (AKT-60)

When "After a capture" is *Show the quick access overlay* (and after every
Aktar capture that was uploaded, for 6 seconds, when that is the setting),
a small card appears in the bottom-left corner of the screen with the
capture's thumbnail and buttons: **Upload** (or **Copy Link** once
uploaded), **Copy**, **Edit**, **Pin**, **Save…**, close. The thumbnail can
be dragged into other apps (the PNG file). The card stays while hovered,
else hides after 6 seconds (Esc closes). Several captures stack (max 4).

**Recent Captures** in the menu bar / tray menu and the panel lists the last
20 captures from the captures folder (thumbnail, time, uploaded or not)
with the same actions.

## Sensitive info (AKT-57)

Before an upload, when "Check for sensitive info before uploading" is on,
Aktar looks for secrets and personal data, entirely on the device:

- Images (captures and image files up to 50 megapixels): the text found by
  the existing text recognition (docs/text-from-screen.md), with each line's
  box.
- Clipboard text and text files up to 1 MB (`text/*`, JSON, YAML, `.env`):
  the text itself.

Patterns (shared vectors in `docs/sensitive-info-vectors.json`: strings that
must and must not match, with the kind): email address; AWS access key id
(`AKIA`/`ASIA` + 16); GitHub tokens (`ghp_`, `gho_`, `ghu_`, `ghs_`,
`ghr_`, `github_pat_`); Slack (`xox[abprs]-`); Stripe (`sk_live_`,
`rk_live_`); Google API key (`AIza` + 35); OpenAI / Anthropic style keys
(`sk-` + 20 or more of `[A-Za-z0-9_-]`); JWT (three base64url parts, the
first decoding to JSON with `alg`); private key blocks (`-----BEGIN ... PRIVATE
KEY-----`); card numbers (13 to 19 digits with optional spaces or dashes,
Luhn valid); IBAN (country code + 2 digits + up to 30 alphanumerics, mod-97
valid); phone numbers (E.164 `+` and 8 to 15 digits, with spaces, dashes,
parentheses); labelled secrets: a value of 8 or more of `[A-Za-z0-9/+=_.~-]`
with at least one letter and one digit after a name containing `SECRET`,
`PASSWORD`, `PASSWD`, `TOKEN`, `API_KEY`, `ACCESS_KEY` or `PRIVATE_KEY`
(upper, lower or capitalized, `_` optional in the last three) and `=` or
`:`, quotes allowed (`AWS_SECRET_ACCESS_KEY=...`, `"client_secret": "..."`,
`password: ...`); only the value is the match, and it counts as an API key.
Generic high-entropy strings are not flagged.

If anything is found, the upload waits on a sheet / dialog: "This image
shows 2 API keys and 1 email address." with **Blur and Upload** (adds
pixelate items over the found boxes, padded 4 px, with `block` set to the
padded box's height (at least 12) so a found line becomes a single row of
blocks and no character stays readable, via the editor's export,
and keeps the document), **Review in Editor**, **Upload As Is**, **Cancel**.
For text: "This text has 1 API key." with **Mask and Upload** (each match
replaced by its first 4 characters and `•` for the rest), **Upload As Is**,
**Cancel**. Automatic uploads with nobody to ask (watched folders, the local
API, App Intents / Shortcuts) don't wait: they upload and the notification
says what was found. The check never blocks longer than 3 seconds; past that
the upload goes on.

## Scrolling capture (AKT-56)

From the overlay (S on an area) or the toolbar: Aktar captures the area
repeatedly (every 100 ms) while the user scrolls (or with **Auto-scroll**,
sends scroll events itself: Mac CGEvent, Windows SendInput, X11 XTest; not on
Wayland) and stitches the frames:

- Direction: vertical (default) or horizontal, picked in the small
  scrolling toolbar.
- Stitching: for each new frame, find the offset where it overlaps the
  previous one by comparing rows (columns for horizontal) of downscaled
  grayscale, ignoring a fixed band of `stickyMargin` pixels at the top and
  bottom where sticky headers usually are (auto-detected: rows identical in
  every frame are treated as sticky and kept only once). Frames with no
  movement are skipped; a frame with no overlap found ends the capture with
  what was stitched so far and a note.
- A live preview strip shows the result; **Done** (Enter) or Esc. Maximum
  30,000 px long.
- Platforms: Mac, Windows, Linux X11. Not on Wayland (the menu item says
  "Not available on Wayland").
- The stitch function is pure and tested with synthetic frames (a long
  generated image sliced with known offsets, plus sticky header cases);
  the same cases in `docs/scrolling-capture-vectors.json` (frames described
  by offsets of a generated pattern, so both platforms build the same
  pixels).

## Step capture (AKT-61)

**Start Steps** (menu bar / tray, panel, shortcut) begins a session: each
following Aktar capture is added as a step instead of uploading, with a
small floating step list (thumbnails, reorder, delete, a one-line caption
per step, Edit opens the editor). **Finish** uploads the steps as one
gallery page (share-pages.md gallery) with:

- the guide's title (asked at Finish, default "Steps <date>");
- each file's caption as `files[].note`, shown under the image, and the
  images numbered when `steps: true` is in the page data.

Template change (share-pages.md, part 8 to add): gallery items show
`files[].note` (text, max 500 characters, escaped, line breaks kept) under
the image and in the lightbox; `"steps": true` at the top level prefixes
each with "1.", "2."... in an accent circle. Older pages are unaffected.
The template stays one file with the same bytes on every platform.

**Copy as Markdown** at Finish also copies a Markdown version
(`## 1. caption` + `![](url)` per step).

## Mobile (AKT-54 part)

Mobile has no screen capture; it gets the editor for photos: an **Edit**
button on an image before upload (share sheet / picker / clipboard upload
screen) and **Edit Again** on records with a local document. Tools: arrow,
rectangle, pen, text, highlighter, step, blur/pixelate, crop; same colors
and widths; backdrop. Same `document.json` format and the same captures
folder layout in the app's documents directory. Rendering through an
Expo-compatible library (`@shopify/react-native-skia` is fine). The
sensitive info check applies to text uploads and, where on-device text
recognition exists (iOS Vision through a small Expo module, Android ML
Kit), images.

## Order of work

1. Overlay and captures folder (53), editor and document format (54), then
   55, 58, 59, 60 on top.
2. Sensitive info (57), scrolling capture (56), step capture (61, needs the
   template change).

## QA

Device QA with a Developer ID QA build on the M2 (Screen Recording
permission), on aktar-win and the Linux VM (GNOME Wayland and an X11
session).

## Mac implementation (2026-12-08, step 1 of "Order of work")

Built: AKT-53, 54, 55, 58, 59 (pin, color copy, ruler, delay) and 60;
then (step 2) 57, 56, 61 and the share page template change
(share-pages.md, part 8). Not device-tested yet: Screen Recording can't be
granted to a test build here; see "Mac QA".

Where the code is (`Sources/Aktar/Capture/`):

- `Editor/CaptureDocument.swift`: the document, kept as JSON values
  (`SyncJSON`) with typed accessors, so unknown item types and keys are
  written back untouched; canvas math; step renumbering.
- `Editor/CaptureRenderer.swift`: the export (and the editor's view, at a
  lower scale), backdrop included.
- `Editor/EditorModel.swift`: undo/redo (document snapshots), tools and
  pointer gestures in image pixels; `EditorCanvasView` and `EditorWindow`
  are the AppKit/SwiftUI around it.
- `Overlay/OverlayMath.swift`: selection, Space-move, Shift-square, nudge,
  ruler, magnifier grid, colour sampling, window picking, R's last area;
  `AktarCapture.swift` (stills, flow, permission) and `CaptureOverlay.swift`
  (windows, drawing, keys).
- `Captures/`: `CapturesFolder` (layout, recent, retention), `CaptureCenter`
  (actions shared by toolbar, card, pin, menu, editor), `PinWindow`,
  `QuickAccess`, `RecentCapturesMenu`, `CaptureSettings`.
- Tests: `CaptureEditorTests` (the shared vectors: parse, re-serialise,
  drawn ids, canvas, step renumbering; model, blur/pixelate pixels),
  `CaptureOverlayTests` (selection, ruler, magnifier and colour on a still
  made by the test, window pick, last area, captures folder, retention).

Decisions and deviations:

- **New or existing install.** `AppState` checks, before the history
  store is opened, whether SwiftData's store file
  (`Application Support/default.store`) exists. Every earlier version makes
  it at its first launch, so it exists: such an install with no "Capture
  with" value gets `system` written; a new one gets `aktar`. A value
  already set is never changed (`CaptureTool.settleDefault`).
- **Rect and ellipse stroke width.** Their `width` is their size, so the
  stroke is `lineWidth` (4 when absent, as in the vectors). Arrow, line,
  pen and highlight keep `width` for the stroke.
- **Placement keys.** `step` and `stamp`: `x`, `y` is the centre. `text`:
  `x`, `y` is the top left corner of its box; the box has a padding of
  0.3 x `fontSize` around the text, corner radius 0.2 x `fontSize`, and
  the text is the system font, semibold. With a `background`, the text
  colour is white or black, whichever reads better.
- **Ids.** A new item's id is the type's letter (`a l r e p h t s b x k`)
  and the first free number.
- **Blur and pixelate** are computed from what's drawn before them in the
  array (the image and earlier items), over every whole pixel the box
  touches, and copied over (not blended). Pixelate blocks are the average
  of their pixels (not a sampled pixel), counted from the box's top left.
  Blur is Gaussian, sigma 12 px of the image, edges clamped.
- **Highlight** draws with multiply at 55% alpha, square caps; its default
  width is 6 x the chosen width (24 for the default 4) and its colour
  yellow when the colour is still the default red.
- **Gradient angle** is CSS's: 0 points up, 90 right, 135 to the bottom
  right; the line spans the canvas so the corners get the end colours.
- **Blurred edges** backdrop: the content scaled to fill the canvas,
  Gaussian sigma 40 px. Shadow: black 40%, blur 40 px, 12 px down.
- **Crop** is shown over the whole image while the Crop tool is on, and
  applied (with the backdrop) in the view otherwise, so the editor shows
  what exports.
- **Colours** of stills are converted to sRGB first; the magnifier, C and
  the saved PNG use those values. PNGs carry DPI = 72 x scale (144 on a
  Retina display, like macOS's screenshots), which is how Pin knows 100%.
- **"Keep captures for"** counts from a capture's last change (the newest
  of its three files), so an edited capture lives longer; starred records
  keep theirs. Sweep at launch and every 24 hours of running.
- **Window mode** captures the clicked window alone with ScreenCaptureKit
  (`desktopIndependentWindow`, shadow per the new setting "Include window
  shadow", on by default), live rather than from the still, so nothing
  overlapping it gets in. If that fails, the window's rectangle of the
  still is used.
- **Toolbar's default.** "After a capture" decides which button is the
  default (Enter): Upload, Edit, or a **Done** button that shows the quick
  access card. A click on a window and F take the capture at once with
  that default.
- **Without Screen Recording**, the alert has Open System Settings, Use
  macOS Screenshot (this capture only) and Cancel.
- **Save and Replace** (Edit Again) writes a PNG, or a JPEG when the
  record's key ends in `.jpg`/`.jpeg`; a key with another extension (a
  WebP made by the destination's processing) gets PNG bytes under its own
  name, as Replace File does with any picked file.
- **Copy, Save As and Pin** in the editor also save the document, so the
  edits are kept; Cancel and the close button ask (Save keeps the changes
  on this Mac, Discard, Keep Editing).
- **Recent Captures** is a submenu of the panel's More menu (the Mac has
  no separate menu bar menu), with Copy Link once uploaded, Upload, Copy,
  Edit, Pin, Save, Show Quick Access and Show Captures Folder.
- **Quick access** cards take Esc once hovered (they don't take the
  keyboard from the app in front before that).

### Step 2: sensitive info, scrolling capture, step capture

Where the code is: `Capture/Sensitive/` (`SensitiveInfo`: patterns,
checks, overlap rule, masking, the sheet's counts; `SensitiveRedaction`:
pixelate items over the boxes; `SensitiveCheck`: which uploads, Vision,
the 3 s limit, the sheet, Blur/Mask), `Capture/Scrolling/`
(`ScrollStitcher`, pure; `ScrollingCapture`: frames, panel, Auto-scroll,
composing), `Capture/Steps/` (`StepsGuide`, pure: title, captions,
Markdown; `StepSession`: the session, the floating list, Finish). Tests:
`CaptureExtrasTests` (both vector files, padding and crop/backdrop
mapping of the boxes, stitching back into the page, the 30,000 px stop,
the guide's Markdown, the page data's notes and steps).

Sensitive info:

- **Where it runs.** `UploadManager.upload` itself: uploads made by hand
  wait for the check (at most 3 s in all, files checked at once; a file
  not done by then counts as clean). Unattended ones (`watch` set or
  `isUnattended`: watched folders, the local API, App Intents) are
  queued at once and checked alongside; a separate notification ("Uploaded
  with sensitive info", the file and what was found) follows when
  something is found. Not checked: Replace File / Save and Replace (the
  link is already out, and waiting would break `replaceAndWait`), a file
  request's files, a copied link's download (no file yet).
- **Which files.** Images by their type (`public.image`) up to 50 MP read
  from the header; text when the type conforms to `public.text`,
  `public.json` or `public.yaml`, or the name is `.env`, `.env.*` or
  `*.env`, up to 1 MB. Clipboard text goes up as a text file, so it's
  covered by the same rule.
- **Images.** Vision `accurate`, language detection on, language
  correction off (it "fixes" keys into words), every recognized line
  through the patterns; a match's box is Vision's box for that range of
  the line (else the line's box). The image is read the way the editor
  reads it, so the boxes are in its pixels. Before the patterns, a
  label's words are joined: text recognition reads `AWS_SECRET_ACCESS_KEY`
  as `AWS SECRET ACCESS KEY`, so a run of two to five words before `:` or
  `=` gets `_` for its spaces when that makes a labelled secret's name
  (the vectors' `recognizedText`; same length, so ranges don't move).
  Only text read from images; files are checked as they are. A value
  read with a space inside (`s 3cretPass99`) is still missed.
- **Edited images are checked too**, on every platform: the boxes are of
  the export and go back through the crop and the backdrop's margin
  (mobile's "Edit images before upload" sends every image through the
  editor first, so skipping its exports would skip the check).
- **IBAN shrinking** skips prefixes ending in a space (the same as the
  shorter one without it). Offsets and masking are UTF-16 offsets and
  Unicode scalars; equal to the vectors' for their ASCII texts.
- **The sheet** is an alert (the image's thumbnail as its icon) per file
  with findings, one after the other for a drop of several. "This image
  shows 2 API keys and 1 email address." counts by category: API keys
  (AWS, GitHub, Slack, Stripe, Google, `sk-`), access tokens (JWT),
  private keys, email addresses, card numbers, IBANs, phone numbers,
  joined with the language's list format.
- **Blur and Upload** adds the pixelate items (padded 4 px, whole pixels,
  cut at the image's edge) to the capture's document and saves it with
  its export; an image file that isn't a capture gets one in the captures
  folder first, so its layers can be edited later and the upload carries
  its `captureId`. For a capture that was already edited, the boxes are
  of its export and are moved back through the crop and the backdrop's
  margin. The upload is the export as PNG, named after the file.
- **Review in Editor** saves the same document and opens the editor; the
  upload is dropped from the batch, and the editor's Upload doesn't ask
  again (`skipsSensitiveCheck`).
- **Mask and Upload** writes the masked text to a temporary file of the
  same name. **Upload As Is** isn't asked again on the way.

Scrolling capture:

- Started by S on a selected area, the toolbar's **Scroll**, or **More >
  Scrolling Capture...** (taking the area then starts it). The overlay
  closes; the area gets a dashed outline (click-through) and a small
  floating panel beside it: Vertical / Horizontal, Auto-scroll, the
  live preview (redrawn at 20% every 0.4 s), the length so far, Cancel
  and Done. Enter is Done, Esc cancels (the panel takes the keyboard;
  scrolling the window below with the mouse or trackpad still works).
- Frames: `SCScreenshotManager` of the display with Aktar's own windows
  excluded and `sourceRect` set to the area, every 100 ms (minus the time
  a frame took). Matching runs off the main thread on grayscale lines
  downscaled across the scroll to 64 samples (128 drawn first), never
  along it.
- **Matching**: every shift that leaves an overlap of at least
  max(4, a tenth of the content) is ranked by the per-line means; the best
  8 are checked on the full lines (mean difference 3 of 255 or less, and
  no more than 0.5% of the overlap's samples, at least 2, differing by
  over 24: rows of a list that repeat their colours and differ only in a
  number gave a small mean at the wrong shift, found in device QA). A
  frame identical to the last one used is skipped. **The bands**: lines
  identical at the same place at the top and bottom of both frames; the
  band only shrinks over the capture. Only what a frame adds (its last
  `delta` lines of content) is kept of it after the first, so memory
  grows with the result, not with the frame count.
- **No overlap ends the capture**, also when the user scrolls back up: a
  move back can't be told from a jump on content that repeats (the vector
  pattern repeats every 256 rows, and "jump past the overlap" must stop).
  The result so far goes on as the capture with a notification saying why;
  the same for the 30,000 px limit.
- **Auto-scroll** posts a pixel scroll-wheel event (half the area) at the
  area's centre every third frame; it needs the Accessibility permission
  (asked when the box is ticked). Eight frames without movement end it.
- Changing the direction starts over. The result goes through the
  capture's usual path ("After a capture", or Add to Steps in a session).

Step capture:

- **Start Steps** in the panel's More menu, the "Start or finish steps"
  shortcut (Settings > Keyboard shortcuts, unset by default) or the
  overlay toolbar's **Steps** (which also adds that capture). While a
  session runs the toolbar's default is **Add to Steps**, Enter and a
  window click add to it, the panel shows "Steps: n" with Show and
  Finish..., and More has Finish Steps....
- The list is a floating panel kept out of captures: number, thumbnail,
  a one-line caption (newlines become spaces, 500 characters), Edit (the
  editor; the thumbnail reloads when an editor closes), move up/down (and
  drag), delete, Capture (another one), Discard and Finish.
- **Finish** asks for the title (default "Steps <date>", the date in the
  abbreviated style of the Mac's language) with a **Copy as Markdown**
  box (remembered). The steps go up as one group to where "Use for" sends
  a PNG, as a gallery (`title`, `"steps": true`, each caption as
  `files[].note`), which stays a gallery with one step too. With Copy as
  Markdown the clipboard gets `# title`, the page's link, then
  `## 1. caption` and `![](url)` per step instead of the page link. On a
  destination without share pages there's no page: the links are copied
  together (or the Markdown, without the page link), and Finish says so.
- Discard ends the session; the captures stay in Recent Captures.

## Mac QA

To check by hand on a real Mac (Developer ID QA build, Screen Recording
granted; see docs/capture-tools.md "QA" for the build):

1. New install: "Capture with" shows Aktar; an existing install still
   shows its tool. Settings > Capture tool rows for Aktar appear.
2. Capture: every display frozen (open a menu first: it stays in the
   still), magnifier with position and colour, size label in Retina
   pixels; drag, Space-move, Shift-square, arrows, Shift+arrows.
3. Click a window: it alone, with and without "Include window shadow".
   F, Enter without an area: the display under the cursor.
4. R after a capture: same rectangle on the same display; with two
   displays, R from the other one.
5. C: "Copied #RRGGBB" and the clipboard; M: ruler numbers in pixels.
6. Toolbar: Upload (link copied, instant link, Undo), Edit, Copy, Save...
   (PNG, JPEG), Pin; Enter and double-click in the area take the default.
   Capture, upload and paste pastes after Upload.
7. Capture delay 3/5/10: countdown near the cursor.
8. Without permission: the alert, Open System Settings, Use macOS
   Screenshot.
9. Editor: every tool and key, Shift on arrow/line/rect/ellipse, text
   (multi-line, box), steps renumber after a delete, blur and pixelate on
   text (zoom into the export: nothing readable), crop, stamps, colours,
   widths, fill, undo/redo, Cmd+D, Cmd +/-/0, pinch, scroll; the backdrop
   (all kinds, padding, radius, shadow, every aspect); Upload, Copy, Save
   As, Pin, Cancel with changes.
10. Library > Edit Again on a capture's upload: layers back, Save and
    Replace keeps the link (share page and thumbnail refreshed); a record
    whose capture folder is gone has no Edit Again.
11. Pin: at the area's place, drag, scroll and pinch, Option-scroll
    opacity, double-click, Esc, hover close, right-click menu, several pins.
12. Quick access (After a capture: overlay): card bottom left, 6 s hide,
    stays while hovered, Esc, max 4 stacked, drag the thumbnail into
    Finder/Mail, Upload then Copy Link.
13. Recent Captures in the panel's More menu: 20 newest, "uploaded" mark,
    actions. Keep captures for 7 days: older ones go at launch, a starred
    upload's capture stays.
14. Sensitive info: a capture of a page with a test email, an `sk-` key
    and a card number 4111 1111 1111 1111: the sheet counts them; Blur and
    Upload (zoom into the upload: unreadable; Edit Again shows the
    pixelate items), Review in Editor, Upload As Is, Cancel. A dropped
    PNG with a key, a `.env` file and clipboard text with an AWS key (Mask
    and Upload: `AKIA` and bullets). The same file into a watched folder
    and through `aktar upload` / Shortcuts: no sheet, the notification.
    Settings toggle off: no check. A 60 MP image: no check.
15. Scrolling capture: S on a Safari article, scroll down slowly, Done:
    one tall image, the site's sticky header once; fast scroll: stops with
    the note and keeps what it had; horizontal on a wide table;
    Auto-scroll (asks for Accessibility), stops at the page end; Esc;
    More > Scrolling Capture....
16. Steps: Start Steps from More and from the shortcut, three captures
    (Enter adds them), captions, reorder, delete, Edit then the thumbnail
    updates, Finish with a title and Copy as Markdown: the page (numbers in
    the accent colour, captions under the images and in the lightbox) and
    the Markdown; a destination without share pages.


## Desktop notes (Windows and Linux, 2026-12-08)

Built in the desktop repo (`src-tauri/src/captures`, `src/windows/capture`)
from this spec and the vectors; where it differs:

- **New or existing install.** settings.json without `captureTool` reads
  as `system` (every earlier version wrote settings.json but no such key);
  no settings.json at all is a new install unless destinations.json
  exists. A new install writes `aktar`.
- **Captures folder** is in the local (not roaming) app data folder, and
  keeps a `thumbnail.png` (320 px) next to the three files, for the quick
  access card, the panel and pins' lists; it's rebuilt when missing.
- **Linux Wayland**: the still comes from the screenshot portal without
  its dialog (GNOME and KDE may still ask once), sliced per monitor (exact
  when the monitors share a scale); there's no window mode, and pins, the
  card and the countdown can't be placed by the app (the compositor
  decides). If the portal fails, the old portal dialog is used. Dragging
  the PNG out of the card works on Windows and X11; on Wayland it may not.
- **Window mode** uses the still, clipped to the window's monitor (no live
  single-window capture as on the Mac).
- `scale` in a new document is 1 (the editor doesn't know the monitor's).
- **Sensitive info** runs inside the upload job, once per job (a retry or
  the fallback doesn't ask again), before the Before Upload script; not for
  Replace File or a file request's files. Boxes are the OCR words a match
  touches, joined per line. Blur and Upload's pixelate is done by the app
  (the editor's algorithm: block averages from the box's top left, the
  block being the item's `block`), and the items go into `document.json`; an image that isn't a
  capture becomes one (its original kept) and goes up as PNG under its
  name with `.png`, or as JPEG when it was one. Review in Editor adds the
  same items, opens the editor and cancels the upload. Closing the prompt
  is Cancel. "Nobody to ask" is watched folders and the local API (so the
  CLI); deep links ask before uploading anyway, so they get the prompt.
  Without an OCR language (Windows) or Tesseract (Linux), images aren't
  checked.
- **Scrolling capture**'s toolbar is its own window beside the area
  (kept out of the frames on Windows; on X11 inside the area's top right
  corner when there's no room outside it). Enter and Esc work while it has
  the keyboard. Offsets are looked for forward only, so scrolling back
  ends the capture as "no overlap". Sticky bands are settled with the
  first frame that moved, at most a third each and half together. A new
  direction starts over. Auto-scroll sends one wheel notch every 200 ms
  with the pointer moved to the area's middle, and is done after 1.2 s
  without movement. The tray has Scrolling Capture (greyed out, "Not
  available on Wayland", on Wayland).
- **Step capture** goes through the upload group a gallery uses
  (`captures/steps.rs`, `uploads::finish_steps`), to the destination
  routed for "Screenshot.png". The step list is its own always-on-top
  window, kept out of the capture on Windows and hidden while the screens
  are read on Linux. The overlay's toolbar has Steps (starts a session
  with this capture) and, during one, Add to Steps as the default action
  (Enter). Finish's default title is "Steps <date>" with the date in the
  app language's medium style; Copy as Markdown is remembered
  (`stepsCopyMarkdown`). When the page can't be written, the steps' links
  are copied instead, and the notification says so.
