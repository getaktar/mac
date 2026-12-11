# GIF, webcam, clicks and keys, the trim editor

Planned 2026-12-10 (Ofis group 2 of the December release plan). Covers
AKT-64 (C2 GIF recording and MP4 to GIF), AKT-65 (C3 webcam bubble, clicks,
keystrokes, cursor highlight) and AKT-66 (C4 trim editor). Builds on
screen-recording.md. The group's AI items (AKT-130 smart file names,
AKT-131 alt text, AKT-132 chapters) are on hold: Mert decided on
2026-12-10 not to add AI for now.

| Part | Mac | Windows | Linux | iOS | Android |
|---|---|---|---|---|---|
| 1. GIF | yes | yes | yes | yes | yes |
| 2. Webcam, clicks, keys, cursor | yes | yes | yes (see notes) | no | no |
| 3. Trim editor | yes | yes | yes | yes | yes |

Mac first, as the reference; desktop follows; mobile gets parts 1 and 3
(Mert, 2026-12-10: GIF on the phones too).

## 1. GIF (AKT-64)

A GIF is made from an MP4, never recorded frame by frame: recording stays
the part 1 recorder, and the GIF is a conversion at Stop or later.

- **Record as GIF**: Settings > Recording gets **Format: Video (MP4) /
  GIF**, and the overlay's record toolbar Options menu has the same
  choice. With GIF, Stop makes the GIF from the recording and the GIF is
  what "After a capture" handles (upload, card, editor). The MP4 stays in
  the captures folder as the source (Edit Again, Save Video).
  Upload while recording is off for GIF recordings (the bytes aren't the
  final file); the link is still copied at Stop as an instant link.
  System audio and the microphone are greyed out for GIF.
- **Convert to GIF**: on a video in Recent Captures, the quick access card
  (More), the trim editor (Export as GIF) and the Library's upload menu
  (it downloads the file first when it isn't on this device). The GIF is
  uploaded as a new upload (its own link); the video stays.
- **Options** (Settings > Recording, GIF section): Frame rate 10 / 15 /
  20 / 25 fps (default 15), Width Original / 1280 / 960 / 640 / 480 px
  (default 960, never upscaled), Quality Standard / High (High: dithering
  and a palette per frame; Standard: one global palette plus per-frame
  palettes only on scene changes, no dithering), Loop on (default) / off.
- **Encoder**: a shared Rust crate `gif-core` (desktop's crates/, copied
  into mac/rust like sftp-core, same build script pattern): input RGBA
  frames with timestamps, output a GIF file. `gif` 0.14 (MIT/Apache) for
  the format, `quantette` 0.6 (MIT/Apache, Wu + k-means, Floyd-Steinberg)
  for palettes. Not imagequant/gifski (GPL). Frame differencing: pixels
  unchanged since the last frame become transparent, and the frame is
  cropped to the changed rectangle, so a still screen costs almost
  nothing. Identical frames are merged into one longer delay. GIF delays
  are in hundredths of a second: the accumulated rounding error is
  carried, so the total length matches the video.
- **Decoding**: Mac AVAssetReader (BGRA, scaled), Windows Media Foundation
  Source Reader (RGB32 with the video processor), Linux GStreamer
  (`uridecodebin ! videoconvert ! videoscale ! videorate ! appsink`).
  Frames are sampled at the GIF frame rate, not every source frame.
- **Limits**: a GIF over 60 seconds asks first ("GIFs this long are large;
  an MP4 is usually 10 times smaller"); the encoder stops at 100 MB and
  says so. Progress shows in the panel row as "Making GIF... 40%"; Cancel
  stops it.
- Name: the recording's name with `.gif`; Content-Type `image/gif`. The
  destination's image processing doesn't touch GIFs (as today).
- **Phones**: Settings > General > Screen Recording gets **Format: Video
  (MP4) / GIF** (the GIF is made after Stop, from the recording), and a
  video gets **Make GIF** in the upload screen (next to Edit), in the trim
  editor (Export as GIF) and in the Library's upload menu (a new upload).
  The same options (frame rate, width, quality, loop) sit in that
  Screen Recording section. Decoding: iOS AVAssetReader, Android
  MediaMetadataRetriever `getFrameAtTime` is too slow, so `MediaExtractor`
  + `MediaCodec` to an `ImageReader` (RGBA). Encoding: the same gif-core,
  in the mobile app's Rust module the way aktar-sftp is built (iOS
  XCFramework slice, Android `.so` per ABI through JNI/UniFFI).
- Local API / MCP: `POST /v1/recordings` takes `"format": "gif"`; a new
  `POST /v1/uploads/{id}/gif` converts an upload that's a video
  (MCP `convert_to_gif`, CLI `aktar gif <upload|file>`).

## 2. Webcam bubble, clicks, keystrokes, cursor highlight (AKT-65)

All four are drawn by Aktar windows that are **included** in the
recording (unlike the control bar and border, which stay excluded). Each
is a setting in Settings > Recording and a toggle in the overlay's
Options menu, all off by default.

- **Webcam**: off / a camera. A round bubble (Small 160, Medium 240,
  Large 320 points; default Medium) in the bottom-left corner of the
  recorded area, draggable during recording (it remembers its corner),
  mirrored like a selfie view. Shape Round / Rounded square. When the
  area is too small for it (under 3x its size), it's placed outside the
  area and a note says it won't be in the recording. The camera starts
  with the recording and stops with it; macOS asks for the camera the
  first time (`NSCameraUsageDescription`, entitlement
  `com.apple.security.device.camera`). Windows and Linux: a Tauri window
  with `getUserMedia` (WebView2 asks once; WebKitGTK through the
  permission request handler), so no native camera code.
- **Show clicks**: a ring (40 px, the accent color, 0.4 s fade) where the
  mouse is pressed; a second color for right clicks. Mac: a global
  `NSEvent` monitor for mouse down/up (no permission needed). Windows: a
  low-level mouse hook (`WH_MOUSE_LL`, no permission). Linux X11:
  XInput2 raw events; Wayland: not available (no global input), the
  setting says so.
- **Highlight the cursor**: a soft yellow circle (60 px, 30% opacity)
  that follows the pointer while recording. Same event sources as clicks
  (mouse moved), throttled to the frame rate.
- **Show keystrokes**: the keys pressed, shown as keycaps in a pill at the
  bottom center of the area (fades after 1.5 s; held modifiers stay),
  e.g. `⌘ ⇧ 4`, `Ctrl C`, typed text grouped as words. **Off by default
  and asks for permission only when turned on** (Mert, 2026-12-10): Mac
  Input Monitoring (`CGEventTap` listen-only, `CGRequestListenEventAccess`);
  Windows a low-level keyboard hook (`WH_KEYBOARD_LL`, no OS prompt, so
  Aktar shows its own one-time explanation); Linux X11 XInput2; Wayland
  not available. Keys are only listened to while a recording runs, never
  logged or stored, and password fields are skipped where the OS says so
  (Mac: secure input is on, `IsSecureEventInputEnabled`; then the pill
  shows a lock). Options: All keys / Only shortcuts (keys with Cmd, Ctrl
  or Alt) (default Only shortcuts).
- Mac: SCContentFilter is built with Aktar's app excluded except these
  windows (`excludingApplications:exceptingWindows:`); desktop: the
  control bar and border keep `WDA_EXCLUDEFROMCAPTURE`, these don't.
  Linux can't exclude windows at all, so nothing changes there.
- Local API: `POST /v1/recordings` takes `"webcam": bool`, `"clicks":
  bool`, `"keys": bool` (keys only when the permission is already given;
  the API never asks).

## 3. Trim editor (AKT-66)

Opens for a video: after a recording when "After a capture" is Open the
editor (the card's Edit for recordings, which part 1 hid), Edit in Recent
Captures, and Edit Again in the Library for a video upload (keeps the
same link, as images do). On phones: Edit on a video in the upload
screen (before upload) and Edit Again in the Library.

- **Timeline**: a filmstrip of thumbnails with the waveform under it,
  a playhead, play/pause (Space), frame step (arrow keys), and zoom.
- **Trim**: drag the start and end handles. **Cut**: select a range
  (drag on the timeline, or I / O keys for in and out) and Delete; cut
  ranges show as gaps and can be restored (click the gap, Restore).
- **Mute**: the whole video (a toggle) or a selected range (Mute Range).
- **Speed**: 0.5x, 1x, 1.5x, 2x for the whole video (audio pitch kept;
  muted above 2x). Per-range speed is out of scope.
- **Undo / Redo** of every edit; the original is always kept (captures
  folder / the phone's temporary copy), so edits stay editable until
  the capture expires.
- **Export**: Upload (or Save and Replace for Edit Again), Save As, Copy,
  and Export as GIF (part 1). Output MP4 H.264/AAC at the source's size;
  when only the start and end are trimmed at key frames and nothing else
  changes, it's a passthrough cut (no re-encode), otherwise re-encoded
  with the recording's "High" bitrate.
- **Platforms**:
  - Mac and iOS: `AVMutableComposition` (time ranges inserted in order,
    `scaleTimeRange` for speed, audio mix volume 0 for muted ranges),
    `AVAssetExportSession` (passthrough when possible). The editor UI is
    SwiftUI with `AVPlayerView` / `AVPlayerLayer`; filmstrip from
    `AVAssetImageGenerator`, waveform from `AVAssetReader` PCM peaks.
  - Android: Media3 Transformer (already in the module, 1.9.1):
    `Composition` of `EditedMediaItem`s with `ClippingConfiguration`
    per kept range, `setRemoveAudio` / a silence `AudioProcessor` for
    muted ranges, `SpeedChangeEffect` for speed. UI in React Native with
    expo-video, thumbnails from expo-video-thumbnails, waveform from
    the module (`MediaExtractor` + `MediaCodec` PCM peaks).
  - Windows: Media Foundation Source Reader with the kept ranges (seek,
    read, timestamps shifted), into the Sink Writer used for recording
    (re-encode) or a remux when nothing but the ends changed. Speed:
    timestamps scaled, audio through a resampler (`CLSID_CResamplerMediaObject`)
    with pitch kept by WSOLA in shared Rust (`media_processing/tempo.rs`,
    also used on Linux).
  - Linux: GStreamer, one pipeline per kept range concatenated with
    `concat`, `scaletempo` for speed, `volume` for muted ranges.
  - The editor UI on Windows and Linux is a Tauri window (React), the
    video played by the webview from the local file (asset protocol);
    filmstrip and waveform come from Rust.
- The edit list (`ranges`, `muted`, `speed`) is saved next to the
  capture as `edits.json`, so Edit Again reopens it as it was.

## Order of work

1. Mac: part 3 (the editor gives the GIF its Export button), then part 1
   (gif-core, Settings, Convert to GIF, API), then part 2.
2. Desktop: the same order, from this file.
3. Mobile: part 3, then part 1.
4. CLI (`aktar gif`, the API flags) and the site.

## Tests

- gif-core: unit tests in Rust (palette, frame differencing, delays add
  up to the length, transparency, loop flag), run in the desktop repo and
  `swift test` through the FFI for one round trip.
- Edit lists: pure functions (kept ranges from cuts, time mapping with
  speed, passthrough detection) tested on every platform the same way
  (Swift, Rust, TypeScript verify-logic).
- Device QA on the M2, aktar-win, the Linux VM, the iOS simulator and the
  Android emulator, as for group 1.

## Mobile implementation

iOS and Android, parts 3 and 1 (part 2 has no phone counterpart).

- Edit lists: `src/lib/video/edits.ts` (pure, checked in
  `scripts/verify-logic.mjs`): kept ranges, time mapping with speed,
  export segments split at mute boundaries, and the plan: unchanged,
  passthrough (one range, speed 1, sound untouched, ends at the file ends
  or within half a frame of a key frame) or re-encode. `edits.json` uses
  the Mac's format (`start`, `end`, `cuts`, `muted`, `mutedRanges`,
  `speed`; `ranges` written, never read) and is read leniently.
- Editor: `src/app/video-editor.tsx`, a full-screen modal on expo-video
  (`useVideoPlayer`, `generateThumbnailsAsync` for the filmstrip). The
  preview skips cuts and mutes muted ranges while it plays. The waveform
  and key frames come from `modules/aktar-file-processing`
  (`videoInfo`, `audioPeaks`).
- Export (`exportEditedVideo` in the same module): iOS uses
  AVAssetExportSession, passthrough with a time range or an
  AVMutableComposition (ranges in order, `scaleTimeRange` for speed, an
  audio mix at volume 0 for muted ranges). Android uses its own
  MediaExtractor + MediaMuxer remux for passthrough and Media3 Transformer
  1.9.1 otherwise (clipped items in one sequence, a constant
  SpeedProvider, and muted ranges zeroed by one audio processor on the
  composition: per-item audio effects with a speed stalled the export).
  A failed passthrough is retried as a re-encode.
- Where it opens: before upload when the Upload tab's "Edit videos before
  upload" is on and one video is picked, and Edit Again on a video in the
  Library (Save and Replace keeps the link). Screen recordings and
  trimmed videos are kept as captures (`Captures/<id>/original.<ext>` +
  `edits.json`) under "Keep captures for".
- GIFs: `modules/aktar-gif`. `rust/gif-core` is an exact copy of
  `windows/crates/gif-core` (`scripts/sync-gif-core.sh`, checked by
  verify-logic); `rust/aktar-gif-ffi` adds a C ABI for iOS and JNI plus
  YUV to RGBA (with rotation) for Android. `scripts/build-gif-core.sh`
  builds an XCFramework at `pod install` and before each Xcode build, and
  a `.so` per ABI before each Gradle build. Frames come from
  AVAssetReaderVideoCompositionOutput (BGRA, upright) on iOS and
  MediaCodec (YUV420 flexible images) on Android.
- GIF settings in Settings > General > Screen Recording: Format (MP4 or
  GIF), frame rate, width, quality, loop. They also apply to Make GIF in
  the Library (a new upload; a video that isn't on the phone is
  downloaded first) and Export as GIF in the editor. A GIF recording has
  no microphone.
- Not on phones: Save As / Copy, Edit Again for a GIF, and a GIF job
  doesn't stay in the outbox across restarts.

## Mac implementation (2026-12-10)

Where the code is (`Sources/Aktar/Capture/Recording/` unless noted):

- `VideoEdits.swift`: the edit list (`start`/`end` handles, `cuts`,
  `muted`, `mutedRanges`, `speed`) and its pure functions: kept ranges,
  output length, source/output time mapping with speed, the next playable
  time, muted ranges in output time, `isUnchanged`, `passthroughRange`
  (only the ends moved, both on key frames or the file's ends, speed 1,
  nothing muted in what's kept), key frame snapping; `EditHistory` (undo
  and redo, 200 steps) and `WaveformPeaks`. Tested in `TrimEditorTests`.
- `VideoEditExport.swift`: copy (unchanged), passthrough
  (`AVAssetExportSession` passthrough with a time range) or re-encode: an
  `AVMutableComposition` of the kept ranges, `scaleTimeRange` for speed,
  an audio mix with volume 0 over muted ranges, read with
  `AVAssetReader` (`AVAssetReaderAudioMixOutput` with
  `audioTimePitchAlgorithm = .spectral`, so the pitch stays) and written
  with `AVAssetWriter`: H.264 at the source's size with
  `RecordingMath.bitrate(.high)`, AAC 48 kHz 128 kbit/s stereo, key frames
  at most 2 s apart, `shouldOptimizeForNetworkUse`. Whole-video mute (or
  speed above 2x) leaves the audio track out.
- `TrimEditor.swift`: the window (one per capture), `TrimEditorModel`
  (the player plays the source and skips what is cut, mutes muted ranges,
  plays at the speed with `.spectral` pitch), the timeline (40 filmstrip
  frames from `AVAssetImageGenerator`, a 1200-bucket waveform read at
  8 kHz mono, zoom 1x to 16x in a horizontal scroll view).
  Keys: Space, Left / Right (a frame), I, O, Delete, M, Cmd-Z,
  Shift-Cmd-Z, Cmd-+ / Cmd--.
- `GIFMaker.swift`, `GIFTasks.swift`: AVAssetReader (BGRA, the source's
  size) into `GifWriter` (gif-core through UniFFI): frames the frame rate
  doesn't want are skipped before they're copied; gif-core scales them.
  `GIFTasks` runs them with the panel's "Making GIF... 40%" rows and
  Cancel, the 60-second question and the Library's Convert to GIF
  (the capture's video when it's on this Mac, else
  `downloadForTranscript` first).
- `RecordingEffectsMath.swift` (tested in `RecordingEffectsTests`): the
  bubble's place (`WebcamBubble.frame`: the remembered corner 16 pt in,
  or beside the area when it's under 3 times the bubble, on the other
  side when the screen edge is in the way), the nearest corner after a
  drag, keycaps (`KeystrokeFormatter`, Carbon key codes) and what the pill
  shows (`KeystrokeDisplay`: shortcuts, typed words up to 24 characters,
  1.5 s fade, held modifiers, the lock for secure input).
- `RecordingEffects.swift`: one transparent window over the area for the
  cursor highlight, the click rings and the keystroke pill (redrawn on a
  timer at the frame rate, 30 to 60 Hz), the webcam bubble window
  (`AVCaptureVideoPreviewLayer`, mirrored, `performDrag`), global and
  local `NSEvent` monitors for mouse downs, and a listen-only
  `CGEvent` tap for keyDown and flagsChanged. `ScreenRecorder.make` takes
  their window IDs and passes them as `exceptingWindows` (it asks
  ScreenCaptureKit again for up to 0.5 s until the new windows are
  listed).
- Rust: `rust/gif-core` is a copy of desktop's `crates/gif-core`
  (`scripts/sync-sftp-core.sh` copies and checks it with the other two);
  `rust/aktar-sftp-ffi` wraps it as `GifWriter` (create, `wantsFrame`,
  `addFrame`, `finish`, `cancel` from any thread), `GifSettings`,
  `GifResult`, `GifFfiError` and `gifOutputSize`. One static library, as
  before; its `rust-version` is 1.90 now (quantette).
- Settings: `RecordingToolsSettings.swift` (`RecordingEffectsCard`,
  `RecordingFormatCard`) under Settings > Recording; the overlay's
  Options menu (`RecordingOptionsButton`) has Format, Webcam, Show
  Clicks, Highlight the Cursor and Show Keystrokes.

Decisions and deviations:

- **Captures folder.** `edits.json` and `edited.mp4` (the last export)
  sit next to `recording.mp4`, which is never changed; `rendered.png` is
  the export's first frame (thumbnails). Saving unchanged edits removes
  all three. A recording made as a GIF has `recording.gif` too, and then
  upload, Copy, Save and the card's drag use the GIF; the trim editor's
  Save As always saves the video, and saving a trim makes the GIF again.
- **Edit and Edit Again.** Edit on a recording opens the trim editor
  (the card's Edit, Recent Captures, "After a capture" set to the
  editor). Edit Again in the Library works for uploads whose capture is
  on this Mac, as for images; Save and Replace sends the video (or the
  GIF, when the upload is the GIF) to the same key.
- **Passthrough.** The trim handles snap to key frames within about
  half a percent of the visible timeline (at least 0.1 s), so a plain
  trim usually stays a passthrough. The recorder writes a key frame at
  least every 2 s.
- **Record as GIF.** Format: GIF turns system audio and the microphone
  off (greyed out in Settings and in the Options menu) and skips upload
  while recording. At Stop the capture is saved, the GIF is made with a
  row in the panel, then "After a capture" handles it. The link is copied
  when that upload starts (after the GIF exists), not at Stop: the
  upload pipeline needs the file to make the key. Recordings started
  through the API with `"format": "gif"` make the GIF before they answer.
- **Convert to GIF** is in Recent Captures, the card's More menu, the
  trim editor (Export as GIF..., after saving the edits) and the
  Library's menus (video uploads). Its upload has no `captureId`, so Edit
  Again doesn't offer the trim editor for the GIF.
- **Effects in window recordings.** A window recording uses
  `desktopIndependentWindow`, which has that window alone in it, so the
  bubble, clicks, highlight and keys are only made for area and screen
  recordings.
- **Keystrokes.** Turning the setting on (Settings or the Options menu)
  calls `CGRequestListenEventAccess`; Settings shows an Input Monitoring
  note with Open System Settings until it's given. At the start of a
  recording without the permission, keys are left out silently. The
  event tap exists only between the start and Stop/Cancel. Input
  Monitoring has no usage description key and listen-only taps need no
  entitlement in the sandbox. `NSCameraUsageDescription` now also names
  the webcam bubble (17 languages in InfoPlist.xcstrings).
- **Local API.** `POST /v1/recordings` reads `format` ("mp4" or "gif",
  else 400), `webcam` (true uses the camera set in Settings, else the
  first one), `clicks` and `keys` (keys only when Input Monitoring is
  already given). `POST /v1/uploads/{id}/gif` answers with the new
  upload, as `POST /v1/uploads` does.

## Desktop implementation (2026-12-10, Windows and Linux, parts 1 to 3)

Where the code is (`windows/`):

- `crates/gif-core` (`aktar-gif-core`): the shared encoder. `GifEncoder`
  takes RGBA or BGRA frames with millisecond timestamps (`wants_frame`
  samples them at the GIF's frame rate), `finish(end_ms)` writes the
  last delay. Frame differencing against what's drawn (a tolerance of 3
  per channel), cropping to the changed rectangle, identical frames
  merged, delays from a rounded timeline so the total matches the video
  to within 20 ms (the last frame lasts at least 2 hundredths). Standard:
  a Wu palette per scene (a scene change is half the pixels changed);
  High: a k-means palette per frame with Floyd-Steinberg. The size cap
  is checked after each frame; cancel and errors remove the file. 22
  tests, clippy in CI. 10 s of 1080p at 15 fps to 960 px: about 1.4 s.
  The Mac copies it into mac/rust like sftp-core; mobile builds it in
  its Rust module like aktar-sftp (README).
- `src-tauri/src/gif_maker.rs`: the GIF settings, decoding through
  `media_processing::read_frames` (frames already at the GIF's size),
  the 60 s question and the messages. `uploads.rs` makes the GIF when an
  upload has `make_gif` (`JobState::Converting { gif: true }` shows
  "Making GIF... 40%", Cancel drops the task and its `CancelOnDrop`
  stops the encoder). The outbox keeps `make_gif`, so a restart makes
  it again.
- `media_processing/media_windows.rs`: Media Foundation Source Reader
  (RGB32 through the video processor) for frames, the editor's render
  (passthrough: the samples copied with shifted times when only the end
  is trimmed or the start is on a key frame; else re-encoded into the
  Sink Writer at the "High" bitrate, per kept range a seek, video times
  `offset + (t - start) / speed`, audio as PCM through `tempo.rs`).
  `media_linux.rs`: the same with GStreamer (decodebin into appsinks,
  appsrc into the recorder's encoders and `mp4mux`, WebM without H.264).
- `media_processing/tempo.rs`: WSOLA, shared by both.
- `video_edit/edits.rs` and `src/lib/videoEdits.ts`: the edit list, the
  same rules tested in Rust and TypeScript (`pnpm test`).
  `video_edit/commands.rs`: load, filmstrip (JPEG data URLs), waveform
  (Symphonia peaks), save (render then the action), cancel, and the
  Library's Convert to GIF. `src/windows/capture/VideoEditor.tsx`: the
  window.
- `recording/tools.rs`, `recording/keys.rs`, `input_windows.rs`,
  `input_linux.rs`: part 2 (the webcam bubble and effects windows, key
  labels, the hooks). `src/windows/capture/RecordingWebcam.tsx` and
  `RecordingEffects.tsx` draw them.

Where the desktop differs from the plan above, and why:

- **Instant link for Record as GIF**: copied when the GIF is made (the
  first upload step), not at Stop. The key needs the `.gif` name and
  the upload pipeline makes the GIF before it plans the key; making it
  at Stop instead would hold "After a capture" for seconds. With the
  quick access card or the editor, the GIF is made when it's first
  needed (Copy, Save, Upload) and kept as `recording.gif`.
- **Long GIFs**: asked at Stop for Record as GIF (no keeps the video,
  as an MP4 recording), and before Convert to GIF. The local API never
  asks.
- **Decoding**: frames are read at the GIF's size and every decoded
  frame is offered to `wants_frame`; there's no `videorate`.
- **Trim editor preview**: the webview plays the recording itself
  through the asset protocol (scope limited to the captures folder's
  `recording.mp4` / `recording.webm`), skipping cut parts in a
  `requestAnimationFrame` loop, with `playbackRate` (pitch kept by the
  browser) and `muted` over muted ranges. Zoom widens the timeline.
- **Render on Linux**: one decoding pipeline with a flushing seek per
  kept range, not `concat` + `scaletempo` + `volume`: the same tempo
  code as Windows, and exact sample counts per range. Passthrough on
  Linux re-muxes parsed H.264/AAC with `parsebin` when the start is on a
  key frame; anything else is re-encoded.
- **Faster speeds**: frames closer than one source frame apart after the
  speed change are dropped, so 2x of a 60 fps recording stays 60 fps.
- **Resampler**: not needed. Audio is decoded to 48 kHz float by the
  Source Reader / GStreamer and stretched by WSOLA only.
- **Edit Again on a GIF upload** (Record as GIF): Save and Replace makes
  a new GIF from the edited video and writes it over the GIF's key.
- **Convert to GIF in the quick access card**: a GIF button in Pin's
  place (recordings can't be pinned), not a More menu; the card has no
  menu.
- **Webcam**: the bubble window asks for the camera with `getUserMedia`;
  the window's permission handler allows the camera (WebView2's prompt
  doesn't fit a 160 px window), and WebKitGTK gets media streams turned
  on (they're off by default there). Cameras in Settings are their names
  (Media Foundation / GStreamer device monitor), matched to the
  browser's device labels. Moving the bubble keeps the nearest corner.
- **Clicks and keys on Windows**: `WH_MOUSE_LL` / `WH_KEYBOARD_LL`
  (the keyboard hook only while keystrokes are on), on their own thread;
  Aktar's one-time explanation is `keystrokesExplained`. The local API's
  `keys: true` only works once the user turned keystrokes on (Windows)
  or on X11. There's no OS signal for password fields on Windows or X11,
  so nothing is skipped there; Only shortcuts (the default) never shows
  plain typing.
- **Linux X11**: XInput2 raw events with the pointer read by
  `QueryPointer`; keys through the keyboard mapping (first keysym).
- **Effects window**: transparent from the start and shown only once its
  page has loaded (WebKitGTK put one white frame into the recording
  otherwise). A cursor that hasn't moved since the start has no highlight
  until it moves or clicks.
- **Window recordings**: the effects window stays where the window was at
  the start (it doesn't follow a moved window).


Device QA on the M2 (2026-12-10, Developer ID QA build from dist/qa):

- Local API: `record start` + `record stop` from the CLI made one upload
  (the `awaited` fix); `"format": "gif"` made and uploaded a 960 px looping
  GIF (68 frames, 220 KB for 25 s); `"format": "webm"` answered 400;
  `POST /v1/uploads/{id}/gif` made a new GIF upload in about 3 s and
  answered 400 for a PNG.
- Clicks and the cursor highlight are in the recording (checked frame by
  frame). Found and fixed: the last ring's faded frame stayed on screen
  because nothing redrew after the ring list became empty.
- Trim editor from Recent Captures > Edit...: select, Delete cuts (8.4 s
  to 6.4 s), Upload made a new upload of `edited.mp4` (H.264 High,
  3840x2482) with `edits.json` and `rendered.png`. Mute controls are now
  disabled for a video without sound.
- Not tried on the device: the webcam bubble (macOS's camera prompt can't
  be answered by synthetic clicks; an API start with `"webcam": true`
  waits until it's answered), Show Keystrokes (Input Monitoring isn't
  given to the QA build), speed, mute, undo, saving and reopening edits,
  Replace on an upload, the Settings cards.
