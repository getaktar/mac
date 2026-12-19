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

d-upload was skipped: the local API token in the M2's
`~/.config/aktar/cli.json` is out of date ("Missing or invalid API token"),
and reading the Keychain item over SSH would bring up a prompt at the
machine. With a fresh token there (Settings > Local API) and the moto
server running (`~/AktarQA/moto/bin/moto_server -p 9000`, bucket
`aktar-test`, a destination pointing at it) the script runs the step.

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

1. **No Library at launch** (`AktarApp.swift`, `AppDelegate.swift`). An
   empty `MenuBarExtra` that is never inserted is the first scene, so
   SwiftUI presents nothing at launch. (`defaultLaunchBehavior(.suppressed)`
   would say the same but needs macOS 15, and a `SceneBuilder` can't fall
   back with `#unavailable`.) The app opens the Library itself at launch
   when there is no destination yet (a new install), and in
   `applicationShouldHandleReopen` when Aktar is opened again with no window
   on screen. Gain: about 55 MB at idle (with fix 3).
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

## Checks

- Unit tests: 1074, 0 failures, 64 skipped (`xcodebuild build`, then
  `test`).
- On the M2 with the QA build: nothing on screen after launch; the panel
  opens with its content (320 x 555, 41 accessibility elements) right after
  launch and again after its content was let go; Settings (202 elements)
  and the Library (1087) open with their content, also on the second and
  third opening; `open -a Aktar` with no window open shows the Library;
  with `destinations.json` moved aside (new install) the Library opens at
  launch (the file was put back unchanged).

## Risks

- **Behaviour change:** an existing user no longer sees the Library at
  every launch or login. It looks like it was never meant to happen
  (nothing in the docs asks for it), but it's what users have seen so far.
- View state that lived only in the window's views (scroll position, a
  half-typed search, the selected row) starts fresh when the Library or
  Settings is opened again. Settings and Library choices kept in AppStorage
  or AppState are unaffected.
- The hidden `MenuBarExtra` is an unusual use of the scene; checked on
  macOS 27 only. macOS 14 and 15 (the deployment target is 14) are
  untested.
- The panel's content is rebuilt on the first open after 20 s closed; the
  open looked instant on the M2, but it wasn't timed.
- A drag from Finder onto the panel, the panel's keyboard shortcuts
  (Command-V, Command-comma, Command-Q) and an upload while the panel is
  closed and its content let go weren't tried by hand.

## Not done / untested

- d-upload (see Method), so memory after an upload (thumbnail, text index,
  Vision) isn't measured.
- A login-item launch (only `open -g`); a large history (thousands of
  uploads) for fix 4 and for the Library's own `@Query`, which loads the
  whole history while the Library is open.
- Limits for the thumbnail `NSCache`s (`countLimit`) and lighter Library
  rows could lower the peak while the Library is open; not tried.

## Recommendation

Take fixes 1 to 4 into the next release after a short device QA of the
points under Risks (macOS 14 or 15 if a machine is available). They take the
app from about 78 MB to about 23 MB in the menu bar, under ShareX's 70 MB,
and from 118 MB to about 87 MB after the windows were used. Run
`scripts/measure-memory.sh` before each release to catch regressions.
