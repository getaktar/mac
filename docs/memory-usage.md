# Memory use of the Mac app

A study of 2026-12-19: how much memory Aktar for Mac holds while it sits in
the menu bar, what holds it, and the cheap fixes on the local `ram-study`
branch. For comparison: the desktop app (Windows) idles at about 178 MB
private memory, ShareX at about 70 MB.

## Method

`scripts/measure-memory.sh LABEL PATH/TO/Aktar.app [RUNS] [SETTLE]` runs on
the development Mac and drives the M2 test Mac over SSH; the app is never
started on the development Mac. It copies the app to `~/AktarQA/mem/LABEL`
on the M2, and for each run quits any Aktar, launches the copy in the
background (`open -g`, nothing asked for, as at login) and reads the
physical footprint (`vmmap --summary`, "Physical footprint", the number
Activity Monitor shows as Memory) after each state:

| State | What happens before the reading |
|---|---|
| a-idle | SETTLE seconds after launch |
| b-panel | the menu bar panel opened (menu bar item pressed through Accessibility), closed 3 s later, then SETTLE seconds |
| c-windows | Settings opened (`aktar://settings`) and closed, the Library opened (`aktar://library`) and closed, then SETTLE seconds |
| d-upload | one PNG uploaded through the local API, then SETTLE seconds |

It prints the median per state; the raw numbers go to
`dist/memory/LABEL.tsv`, a `footprint` report per run and state to
`dist/memory/LABEL/`, and the windows on screen after launch to
`dist/memory/LABEL/windows.txt`. `scripts/memory/mem-ax.swift` is the
Accessibility helper it builds on the M2 (press the menu bar item, list the
windows with their element count, press every close button).

All numbers below: M2 Pro, macOS 27.2.1, the QA history there (100
uploads, 3 destinations), 5 runs, SETTLE 30 s, Developer ID builds
(baseline: the notarized 0.33.0 export; fixes: a `dist/qa` archive of
`ram-study`). Runs vary by about 1 MB in a and b and by up to 8 MB in c.

d-upload needs the local API token in the M2's `~/.config/aktar/cli.json`,
which was out of date, and reading the Keychain item over SSH would bring
up a prompt at the machine. The device QA of 2026-12-19 ran it through a
local copy of the script that uploads with `aktar://upload-clipboard`
instead (a PNG put on the clipboard, the confirmation's Upload button
pressed through Accessibility), against the moto server
(`~/AktarQA/moto/bin/moto_server -p 9000`, bucket `aktar-test`). With a
fresh token the committed script runs the step through the local API.

## Numbers

Median physical footprint in MB (peak in brackets):

| State | 0.33.0 (main) | ram-study, first build | ram-study, second build |
|---|---|---|---|
| a-idle | 77.6 (81.2) | 22.4 (22.5) | 22.9 (23.0) |
| b-panel | 78.7 (81.2) | 32.1 (32.4) | 31.1 (32.3) |
| c-windows | 117.5 (120.5) | 85.1 (102.2) | 86.8 (98.0) |

The first build has fixes 1 to 4 below, the panel kept for 60 s after
closing; the second keeps it 20 s and also called
`malloc_zone_pressure_relief` after a window or the panel let go of its
content. That call made no measurable difference, so it was taken out
again; the branch is the second build without it (not measured again: the
change only removes the call).

### Device QA rerun, same day

Measured again during the device QA (below) on the same M2 and QA data,
which by then had 158 uploads; SETTLE 30 s, upload through
`aktar://upload-clipboard`. The baseline idles much higher than in the
first table (131 against 77.6 MB) with the same build, so compare the
columns of one table, not across tables.

| State | 0.33.0 (main), 3 runs | ram-study, 3 runs |
|---|---|---|
| a-idle | 131.2 (131.3) | 22.6 (23.1) |
| b-panel | 130.0 (134.3) | 33.8 (34.7) |
| c-windows | 166.7 (173.3) | 89.5 (104.0) |
| d-upload | 186.8 (263.4) | 102.1 (177.5) |

With 5000 more uploads (copies of the QA rows added to the history
store with new ids, 5166 in all; the store was put back afterwards), 2
runs each:

| State | 0.33.0 (main) | ram-study |
|---|---|---|
| a-idle | 198.4 (199.2) | 30.4 (45.1) |
| b-panel | 185.7 (202.8) | 40.6 (45.1) |
| c-windows | 317.1 (323.2) | 85.1 (126.3) |
| d-upload | 332.4 (368.0) | 101.2 (177.7) |

The ram-study column of these two tables is commit 9b13053 (still with
the hidden `MenuBarExtra`, see "Status item name" below). In two of the
five baseline runs the upload didn't happen (the confirmation wasn't
pressed), so its d-upload medians come from the runs with an upload (the
big-history median is one run).

The final build (644197f, no extra scene), 2026-12-20, same data, 3 runs
each, every upload done:

| State | 0.33.0 (main) | ram-study 644197f |
|---|---|---|
| a-idle | 129.7 (129.7) | 22.2 (22.8) |
| b-panel | 128.5 (132.8) | 32.9 (33.8) |
| c-windows | 166.3 (172.8) | 88.8 (102.7) |
| d-upload | 183.8 (258.9) | 102.9 (180.3) | With a large history the Library itself costs most
(26372 accessibility elements in the baseline's Library at launch); the
panel's four-row fetch keeps b-panel about 10 MB above a-idle.

The app extensions run in their own processes and aren't in these numbers:
AktarFinderSync about 8 MB, AktarWidgets about 14 MB (while macOS keeps them
loaded).

## What holds the memory

From `footprint`, `vmmap` and `heap` on the M2 (no MallocStackLogging, so
`heap` names classes, not call sites):

- **The Library window opened at every launch.** SwiftUI shows an app's
  first scene at launch when nothing was restored, and the Library
  (`Window("Library")`) was the first scene. So every launch, including at
  login, put the Library on screen and built its whole view tree. This is
  also a visible behaviour bug: in every launch on the M2 the Library was on
  screen 8 s after `open -g`. About 55 MB of the 77.6 MB idle footprint.
- **Closed windows keep their views.** SwiftUI keeps a `Window` scene's
  window and its view tree after the window is closed. `heap` after opening
  and closing Settings and the Library: 27 MB more live objects (SwiftUI
  attribute graph, `PropertyList.Element`, `ViewGeometry`, layout engines,
  text layout), the same after three more open/close rounds (kept, not
  leaked per opening).
- **The menu bar panel's content was built at launch** (its SwiftUI view
  also turns `aktar://settings` and `aktar://library` into windows), and its
  `@Query` fetched every upload outside the trash to show four rows. On the
  M2's 100 uploads that is small; it grows with the history and stays for
  the whole run.
- **malloc keeps freed pages.** After the fixes, the live heap after
  c-windows is 28.5 MB, but "Malloc Small" is 62 MB dirty: freed memory in
  partly used pages stays with the process. A pressure relief call didn't
  return a measurable amount. This is why c-windows stays at about 85 MB
  even though the views are gone; the peak (about 100 MB) is while the
  Library is open.
- **One-time costs that stay:** Swift type metadata (5 MB after the
  windows), Objective-C method caches (1.6 MB), SF Symbols parsed by CoreSVG
  (about 2 MB), libraries' `__DATA` (7 MB). Nothing to gain there cheaply.
- **Not a factor at idle:** Vision/OCR and speech models (only loaded when
  text recognition or transcripts run), share page previews (no WebKit view
  is created at launch), thumbnail caches (`ThumbnailStore` and
  `RemoteThumbnailLoader` use `NSCache` without a limit; "CG Image" stayed
  at 128 KB here, but a large Library could fill them until memory
  pressure).

## Fixes on `ram-study`

1. **No Library at launch** (`AktarApp.swift`, `AppDelegate.swift`). The
   Library stays the first scene. A `SceneBuilder` can't use `#available`,
   so `AktarMain` picks one of two App types: on macOS 15 and later
   `AktarApp` marks the Library `defaultLaunchBehavior(.suppressed)`; on
   macOS 14 `AktarLegacyApp` lets SwiftUI present it and
   `ReleasedWhenClosed` hides that window (alpha 0) before it's drawn and
   closes it on the next run loop turn, without building its content
   (`LaunchPresentation`). Any window request (a new install,
   aktar://library, the panel, reopening Aktar) and the end of launch (2 s
   after `applicationDidFinishLaunching`) end the suppression, and a
   request that comes in before the close keeps the window, so a Library
   someone asked for always shows. The app opens the Library itself at
   launch when there is no destination yet (a new install), and in
   `applicationShouldHandleReopen` when Aktar is opened again with no window
   on screen; a minimized Library or Settings is brought back instead
   (AppKit does it when that returns true). Gain: about 55 MB at idle
   (with fix 3).
2. **Closed windows let go of their content** (`UI/ReleasedWhenClosed.swift`,
   used for the Library and Settings). The content is swapped for an empty
   view on `willClose` and built again when the window comes back. Gain:
   about 40 MB fewer live objects after the windows were used; in footprint
   it shows as about 31 MB less in c-windows (117.5 to about 86), the rest
   stays as free malloc pages.
3. **Panel content only while the panel is open**
   (`UI/MenuBar/MenuBarPanelController.swift`). A small listener view, always
   there, opens windows for `.aktarOpenWindow`; `MenuBarView` is built when
   the panel opens and let go of 20 s after it closes. Gain: part of the
   55 MB at launch; after the panel was used the footprint stays about 8 MB
   above idle (b-panel minus a-idle), mostly free malloc pages. Letting go
   of the content after closing gains only about 1 MB of footprint (first
   build, content still kept at the reading: 32.1; second build, let go:
   31.1).
4. **The panel fetches four uploads** (`History/RecentUploads.swift`,
   `MenuBarView.swift`, test `MenuBarRecentRecordsTests`). Gain: not
   measurable on 100 uploads; it keeps the panel's cost flat for large
   histories.

### Status item name (found in device QA, fixed)

The first version made an empty `MenuBarExtra` with `isInserted: false`
the first scene. Its status item came before the panel's, so it took the
autosave name "Item-0" (the panel's item until then) and saved
`NSStatusItem VisibleCC Item-0 = 0`; the panel's item became "Item-1".
Seen on the M2: after a ram-study run, 0.32 and 0.33.0 started with no
menu bar icon at all (Accessibility showed no item) until the key was
removed. So any later build without the hidden scene, and every downgrade,
would have lost the icon; an upgrade would have moved the user's saved
position and visibility for the icon onto the hidden item. An empty
`Settings` scene first was tried as a replacement: SwiftUI presented a
blank "Aktar Settings" window at launch. `applicationShouldOpenUntitledFile`
returning false doesn't stop a `Window` scene either. The fix is fix 1 as
described above: no extra scene or status item, the panel's item is
"Item-0" as in 0.33.0.

## Checks

- Unit tests: 1074, 0 failures, 64 skipped (`xcodebuild build`, then
  `test`), again after the status item fix. In that run
  `TrimEditorTests.testReencodeWithCutsAndSpeed` hung for 20 minutes
  (CoreAudio "HALC" errors in the log); the rest passed with it skipped,
  and it passed alone in 3 s.
- On the M2 with the QA build: nothing on screen after launch; the panel
  opens with its content (320 x 555, 41 accessibility elements) right after
  launch and again after its content was let go; Settings (202 elements)
  and the Library (1087) open with their content, also on the second and
  third opening; `open -a Aktar` with no window open shows the Library;
  with `destinations.json` moved aside (new install) the Library opens at
  launch (the file was put back unchanged).
- Device QA by hand on the M2 (macOS 27.2.1, Developer ID QA builds, moto
  destination), 2026-12-19:
  - Launched by launchd as a login item would be (a temporary LaunchAgent,
    parent pid 1) and with `open -g`: no window, menu bar icon present.
  - Panel: opens with its content right after launch and after more than
    20 s closed; a file dragged from Finder onto it uploads (link copied,
    Undo shown); Command-V uploads the clipboard file, Command-comma opens
    Settings (on the M2's Turkish Q layout the comma is key code 42),
    Command-Q quits; an upload that finished while the panel's content was
    let go shows at the top with "Link copied" when the panel opens.
  - `open -a` with no window opens the Library; with Settings open neither
    `open -a` nor a Dock click opens a second window; a minimized Settings
    or Library comes back on a Dock click or `open -a` (before the fix in
    9b13053 nothing happened; 0.33.0 brings it back).
  - No destination: the Library opens at launch.
  - Library and Settings come back with their content after being closed;
    the Library's search text and the Settings tab (back to General) are
    lost, as expected; the Library's selected row stayed.
  - Status item: one Aktar item, at the same place as 0.33.0's;
    0.33.0 -> ram-study -> 0.33.0 keeps the icon visible and leaves no
    `NSStatusItem` key behind; with `VisibleCC Item-0 = 0` (the user hid
    the icon in 0.33.0) ram-study's icon stays hidden too, so the user's
    choice carries over. A custom saved position couldn't be set on macOS
    27 (neither the `Preferred Position` key nor a Command-drag moved the
    icon), so position is covered only by the item keeping the name
    "Item-0".
  - The final build (644197f, with a temporary launch switch, not
    committed, that forces the macOS 14 path) on 2026-12-20, both paths:
    launched by launchd: no window, one menu bar item; the panel opens
    with its content; `open -a` with no window opens the Library; with
    Settings open a Dock click opens nothing more; a minimized Settings
    comes back on a Dock click and on `open -a`; no destination opens the
    Library; a cold launch with aktar://library and `open -a` 0.3 s and
    1 s after launch all show the Library with its content (1088
    elements); `open -g` alone shows nothing. 0.33.0 -> ram-study ->
    0.33.0 kept the icon and left no `NSStatusItem` key. The macOS 14
    path idled at 26 MB in an earlier build. It can't be checked on
    macOS 14 itself (the M2 is on 27.2.1).

## Risks

- **Behaviour change:** an existing user no longer sees the Library at
  every launch or login. It looks like it was never meant to happen
  (nothing in the docs asks for it), but it's what users have seen so far.
- View state that lived only in the window's views (scroll position, a
  half-typed search, the selected row) starts fresh when the Library or
  Settings is opened again. Settings and Library choices kept in AppStorage
  or AppState are unaffected.
- The launch suppression is checked on macOS 27 only. macOS 15 uses the
  documented modifier; macOS 14 (the deployment target) depends on
  `LaunchPresentation` closing SwiftUI's launch window, untested on a real
  macOS 14. It may show the Dock icon for a moment while that window
  exists, and on macOS 14 a Library restored from saved window state is
  closed too.
- The panel's content is rebuilt on the first open after 20 s closed; the
  open looked instant on the M2, but it wasn't timed.
- An upload that is still running while the panel's content is let go
  wasn't tried (moto finishes too fast); one that started and finished
  while it was let go was.

## Not done / untested

- A real login (the M2 is someone's work Mac; launchd was used instead).
- macOS 14 and 15 themselves (only macOS 27; the 14 path was forced).
- Limits for the thumbnail `NSCache`s (`countLimit`) and lighter Library
  rows could lower the peak while the Library is open; not tried.

## Recommendation

Take fixes 1 to 4 into the next release after a short device QA of the
points under Risks (macOS 14 or 15 if a machine is available). They take the
app from about 78 MB to about 23 MB in the menu bar, under ShareX's 70 MB,
and from 118 MB to about 87 MB after the windows were used. Run
`scripts/measure-memory.sh` before each release to catch regressions.
