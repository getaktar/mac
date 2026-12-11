# Screen recording, upload while recording, conversion, MCP tools

Planned 2026-12-09 (Ofis group 1 of the December release plan). Covers Ofis
AKT-63 (C1 video recording), AKT-67 (C5 upload while recording), AKT-72
(C10 format conversion) and AKT-121 (I8 more MCP tools). Group 2 builds on
it: GIF (AKT-64), webcam, clicks and keys (AKT-65), the trim editor
(AKT-66), chapters (AKT-132).

Mac first, as the reference; desktop (Windows, Linux) follows from this
file. Mobile already records the screen (aktar-screen-recording module) and
only gets part 3 (conversion).

| Part | Mac | Windows | Linux | iOS | Android |
|---|---|---|---|---|---|
| 1. Recording | yes | yes | yes | (exists) | (exists) |
| 2. Upload while recording | yes | yes | yes | no | no |
| 3. Conversion per destination | yes | yes | yes | yes | yes |
| 4. Local API and MCP tools | yes | yes | yes | n/a | n/a |

## 1. Recording (AKT-63)

### Starting

- A new shortcut **Record Screen** (unset by default, like Capture), a
  **Record** button in the panel next to Capture, and Record Screen in the
  panel's More menu (Mac) / the tray menu (desktop).
- It opens the capture overlay of capture-editor.md in record mode: the
  same still, magnifier, drag for an area, click for a window, F / Enter
  for the display under the cursor, R for the last area, Esc to cancel.
  The toolbar under the area shows the recording options (below) and
  **Record** as the default (Enter).
- In the normal capture overlay, **V** switches to record mode with the
  current area (the toolbar gets the Record button).
- "Capture delay" (capture-editor.md) applies: the countdown shows before
  the first frame.
- Window mode records that window alone, following it when it moves (Mac:
  `SCContentFilter(desktopIndependentWindow:)`; Windows: Graphics Capture
  of the window's `HWND`; X11: the window's rectangle, not followed;
  Wayland: no window mode, the portal's own picker is offered instead).
- Area mode records a fixed rectangle of one display. An area across two
  displays is clipped to the display the drag started on.

### Options (Settings > Recording, and in the toolbar)

| Setting | Values | Default |
|---|---|---|
| Video format | MP4 (H.264), MP4 (HEVC) | H.264 |
| Frame rate | 30, 60, 120 fps | 60 |
| Quality | Standard, High | Standard |
| System audio | on / off | on |
| Microphone | off / a device | off |
| Show the cursor | on / off | on |
| Upload while recording | on / off | on (part 2) |

- HEVC is offered only where an encoder exists (Mac always; Windows when
  Media Foundation has an HEVC encoder; Linux never in v1). When the
  recording goes to a destination whose conversion turns video into H.264
  (part 3), H.264 is used whatever the setting, so the upload can run
  while recording.
- 120 fps is offered when the display's refresh rate allows it; otherwise
  the menu shows 30 and 60 only. Frames are only produced when the screen
  changes, so the file is still small on a still screen.
- Size: the area in pixels (Retina pixels on the Mac), rounded down to an
  even number, capped at 4K on the longest side (scaled down above that).
- Bitrate: Standard is about 0.07 bits per pixel per frame, High 0.15
  (H.264), HEVC 60% of that. Audio AAC 48 kHz, 128 kbit/s stereo for
  system audio, mono for the microphone; when both are on they're mixed
  into one track.

### While recording

- The menu bar item (Mac) / tray icon turns into a red dot with the
  elapsed time; clicking it shows Stop, Pause / Resume, Restart, Cancel.
- A thin border around the area (outside it, excluded from the recording:
  Aktar's own windows are never recorded) and a small control bar beside
  it with the time, Pause, Stop, Cancel and the microphone toggle. The bar
  can be dragged. Linux can't keep a window out of a recording, so there
  the bar is only shown where it stays out of it: on X11 beside an area or
  a window with room for it; never for a whole screen on X11 and never on
  Wayland (the compositor would place it, usually in the middle). The
  tray's red dot (Stop, Pause / Resume, Restart, Cancel), the Record
  shortcut and the panel's Record button control the recording then.
- The Record Screen shortcut again stops. There is no Esc to stop (Esc
  belongs to the app being recorded).
- Pause stops the frames and the audio; the file has no gap (timestamps
  are shifted). Restart throws away what was recorded (and aborts the
  upload) and starts again with the same area. Cancel asks once when
  longer than 10 seconds, then throws it away.
- Stop: the file is closed, then "After a capture" (capture-editor.md)
  decides as for screenshots: Upload right away (default), Show the quick
  access card, Open the editor (until the trim editor of AKT-66 exists,
  this setting shows the card for recordings).
- A recording ends by itself when the disk has less than 1 GB free (the
  file is kept and handled as after Stop, with a note), or when the window
  being recorded closes.

### The file

- Named like macOS names its own: `Screen Recording 2026-12-09 at
  14.03.12.mp4` (English, local time), H.264 or HEVC video, AAC audio.
- Written as a **fragmented MP4**: one init segment (`ftyp` + `moov`)
  followed by fragments (`moof` + `mdat`) of about 2 seconds. Every
  browser plays it, it's playable even if the app crashes mid-way, and
  the bytes are final as soon as they're written, so part 2 can upload
  them.
- Kept in the captures folder like a screenshot: `Captures/<id>/
  recording.mp4` plus a `thumbnail.png` (the first frame, 320 px), and
  shown in Recent Captures and the quick access card with a duration
  badge. "Keep captures for" applies.
- Routed as a video ("Use for", destination-automation.md); the
  destination's video processing (part 3), path template, share page,
  thumbnails, transcripts and mirrors work as for any video.

### Permissions

- Mac: Screen Recording (already needed by the capture overlay); the
  microphone needs `NSMicrophoneUsageDescription` and the
  `com.apple.security.device.audio-input` entitlement, asked the first
  time the microphone is turned on. System audio needs nothing more.
- Windows: none (Graphics Capture shows its yellow border on Windows 10;
  on 11 it's turned off with `IsBorderRequired = false` where allowed).
  Microphone: the Windows privacy setting; when off, the toolbar says so.
- Linux: the ScreenCast portal (GNOME and KDE ask; "remember" is asked
  for with a restore token so the next recording doesn't ask again).
  Microphone and system audio through PipeWire.

### Platform notes

- **Mac**: ScreenCaptureKit (`SCStream`, macOS 14 is the minimum, so not
  `SCRecordingOutput` which is 15+) for video and system audio
  (`capturesAudio`, `excludesCurrentProcessAudio`), `AVCaptureSession`
  for the microphone, `AVAssetWriter` with
  `outputFileTypeProfile = .mpeg4AppleHLS` and the segment delegate
  (`assetWriter(_:didOutputSegmentData:segmentType:...)`) to get the init
  segment and fragments, written to the file and handed to part 2.
- **Windows**: Windows.Graphics.Capture frames (Direct3D11), encoded with
  a Media Foundation Sink Writer to fragmented MP4
  (`MFTranscodeContainerType_FMPEG4`), hardware encoder when present.
  System audio through WASAPI loopback, the microphone through WASAPI
  capture, mixed before the AAC encoder.
- **Linux**: the ScreenCast portal gives a PipeWire stream; encoding
  through GStreamer (WebKitGTK, which Tauri needs, already brings
  GStreamer's core and base plugins). See "Decisions" 1.

## 2. Upload while recording (AKT-67)

The link is ready when Stop is pressed, however long the recording.

### When

All of these:

- "Upload while recording" is on and "Copy the link right away"
  (capture-and-instant-links.md) is on;
- "After a capture" is Upload right away;
- the destination the recording is routed to is S3-compatible (R2, B2,
  S3 and the presets) and multipart works there (every preset in
  s3-providers.json does);
- nothing has to change the file before it goes up: no conversion in
  part 3 that would re-encode, no Before Upload script, no encrypted link
  (AKE1 encrypts records of the whole file), no watermark-like video
  step.

Otherwise the recording is uploaded after Stop like any file, with the
usual instant link (the link is copied at Stop, the bytes follow).

### How

1. When recording starts, the key is made as for any upload of
   `Screen Recording <date>.mp4` (path template, `{short}`), and a
   multipart upload is created (`CreateMultipartUpload`, Content-Type
   `video/mp4`, the destination's cache and metadata headers).
2. Fragments are collected until a part holds at least 8 MiB (S3's
   minimum is 5 MiB for every part but the last), then that part is sent.
   Parts go one at a time, in order; a failed part is retried with the
   multipart retry rules that exist today.
3. Stop: the last fragment is written, the rest (any size) is sent as the
   last part, `CompleteMultipartUpload`, and the link is copied at once
   (the instant link moment). When the remaining bytes need more than a
   moment (slow network), the link is still copied at Stop and the job
   finishes in the background exactly like an instant link upload: it
   shows in the panel, Undo works, the outbox keeps it across a restart.
4. The share page, thumbnail, transcript and mirrors are made after
   completion, as for any upload.
5. Pause sends nothing new; Restart and Cancel abort the multipart upload
   (`AbortMultipartUpload`) and leave no history record.

### Offline and failures

- The multipart session is saved on disk as today (`MultipartSession`,
  with `sourcePath` the recording's file) after each part, so a crash or
  restart resumes from the parts the provider has.
- When a part keeps failing (offline), recording goes on; parts wait and
  are sent when the network is back, or after Stop through the outbox.
- If the provider refuses multipart for this upload (an error other than
  a network one), the session is aborted and the file is uploaded after
  Stop the normal way. The notification doesn't mention it.

### Mac code

`Capture/Recording/`: `RecordingSession` (state machine: preparing,
recording, paused, stopping, finished, failed), `ScreenRecorder`
(SCStream and AVAssetWriter), `MicrophoneSource`, `RecordingControls`
(bar and border windows), `LiveUpload` (the parts as above, on top of
`MultipartUpload.swift`'s existing calls), `RecordingSettings`.

## 3. Conversion per destination (AKT-72)

Today a destination's Image Processing can turn photos into JPEG (HEIC
included), WebP, AVIF or PNG. Two siblings join it, same place in the
destination's settings ("Media processing" section), same JSON object
style, shared by every platform:

```json
"videoProcessing": { "format": "original" | "mp4" },
"audioProcessing": { "format": "original" | "wav" }
```

Both absent or `original` means as today. Unknown values read as
`original` (a newer app's value doesn't break the destination list).
They're carried in the QR destination transfer like `imageProcessing`.

- **Video `mp4`**: the result is an MP4 with H.264 video and AAC audio,
  the format every browser, chat app and phone plays.
  - Already H.264 + AAC (or no audio) in MP4: untouched.
  - H.264 / AAC in a MOV: remuxed into MP4 without re-encoding (fast,
    lossless).
  - Anything else the platform can decode (HEVC, ProRes, VP9 in WebM,
    and so on): re-encoded to H.264 at the source's size (capped at 4K)
    and frame rate, quality as "High" in part 1, AAC 128 kbit/s.
  - What the platform can't decode: uploaded as it is, with a note in
    the notification ("Couldn't convert to MP4: kept the original").
  - The key's extension becomes `.mp4`, the Content-Type `video/mp4`.
- **Audio `wav`**: AIFF, AIFC and CAF become WAV (PCM, same sample rate,
  channels and bit depth, 16-bit when the source is compressed). Other
  audio (MP3, AAC, FLAC, Opus, WAV) is untouched. Extension `.wav`,
  Content-Type `audio/wav`.
- **Images**: nothing new; the Settings section shows a hint under the
  image format that JPEG turns HEIC photos into JPEG (the C10 item's
  HEIC case).
- Conversion runs where image processing runs today (after routing,
  before the Before Upload script and the sensitive info check), on a
  temporary file, and the instant link uses the converted name.
  Duplicate reuse hashes the converted file.
- Progress: the panel's row shows "Converting..." with a percentage
  during a re-encode.
- Not applied to: Replace File (the user picked the exact bytes), a
  watched folder with "keep originals" unchanged (it is applied, like
  image processing today: same rule as image processing in every case).

Platforms:

- Mac and iOS: `AVAssetExportSession` (passthrough preset for the remux,
  H.264 preset for a re-encode), `AVAudioFile` / `ExtAudioFile` for WAV.
- Windows: Media Foundation Transcode API. HEVC needs the "HEVC Video
  Extensions" from the Store; without them an HEVC file is kept as it is
  with the note.
- Linux: GStreamer `decodebin` to the same H.264 encoder as part 1; when
  none is installed, kept as it is with the note (see "Decisions" 1).
- Android: Media3 Transformer in a small Expo module; WAV from AIFF in
  TypeScript (it's a header change and a byte swap).

## 4. Local API and MCP tools (AKT-121)

The CLI's MCP server (`aktar mcp`, cli/src/mcp.ts) calls the app's local
API, so each tool needs an endpoint. New endpoints (Mac and desktop, same
JSON), full access tokens only unless marked read:

| Endpoint | Does | MCP tool |
|---|---|---|
| `POST /v1/captures {"display": n?, "windowTitle": "..."?, "upload": bool}` | a screenshot of a display (default: the main one) or of the first window whose title contains the text, no overlay; with `upload` it goes up like a capture and the reply is the upload, otherwise the PNG | `capture_screenshot` |
| `POST /v1/recordings {"display": n?, "windowTitle": ...?, "audio": bool, "maxSeconds": n}` | starts a recording (part 1) without the overlay; 409 when one runs | `start_recording` |
| `POST /v1/recordings/current/stop` | stops it; reply: the upload (link) as for `POST /v1/uploads` | `stop_recording` |
| `GET /v1/recordings/current` (read) | state and elapsed seconds, or `null` | `get_recording` |
| `POST /v1/text-recognition` (raw image bytes) (read-only tokens allowed: it changes nothing) | the text in the image, lines with boxes, on the device | `read_text` |
| `POST /v1/galleries {"uploadIds": [...], "title": "..."}` | a gallery page of uploads already made (share-pages.md part 2) | `create_gallery` |
| `POST /v1/uploads/{id}/share-page` | the upload's share page (made if the destination allows), its link | `create_share_page` |
| `POST /v1/file-requests {"destinationId", "expiresIn", "maxFiles", "maxBytes", "note"}` | a file request link (share-pages.md part 4) | `create_file_request` |
| `GET /v1/stats?days=30` (read) | uploads, bytes, per destination, short link clicks known to the app | `get_stats` |

Rules:

- Screenshots and recordings started through the API show the same
  recording indicator as part 1 and a notification "<client name> took a
  screenshot" / "is recording the screen", with the token's name (the
  access log records it as well). They can't be made silent.
- `maxSeconds` defaults to 60 and is capped at 600, so a forgotten
  recording ends by itself.
- MCP tool descriptions say plainly that the screen is captured, so an AI
  client asks its user first (MCP clients show tool calls for approval).
- The CLI gets the same commands: `aktar capture`, `aktar record start` /
  `stop`, `aktar ocr <file>`, `aktar gallery`, `aktar request`,
  `aktar stats`. The CLI's minimum app version check (`/v1/hello`) tells
  the user to update when the app lacks an endpoint.
- Raycast, Obsidian, VS Code and the other clients are not changed in
  this group.

## Order of work

1. Mac: part 1, then part 2, then part 3, then part 4 (endpoints, then
   CLI and MCP).
2. Desktop: the same order, Windows and Linux together.
3. Mobile: part 3.
4. Site: features page, compare pages (recording rows), changelog, 17
   languages; CLI README and the MCP directory listings' tool lists.

## Tests

- Unit: settings parsing (lenient), the toolbar's options, key and name,
  part sizing (8 MiB parts, last part any size, part numbers), the
  multipart session saved after each part and resumed, abort on Cancel,
  the "when" rules of part 2, conversion choices (which inputs are
  untouched, remuxed, re-encoded) with small sample files in the test
  bundle, the WAV header, the endpoints' JSON and token rules.
- Integration (`scripts/test-integration.sh`, the fake S3): a recording
  fed with generated frames uploads while running and the completed
  object equals the local file byte for byte; offline in the middle,
  resumed after.
- Device QA (Developer ID QA build on the M2 for Screen Recording and the
  microphone; aktar-win; the Linux VM with GNOME Wayland and X11): every
  mode, 30/60/120 fps, both audio sources, pause, restart, cancel, a
  20-minute recording with the link opened before the upload finished,
  network cut during a recording, the file played in Safari, Chrome and
  Firefox, a MOV/HEVC from an iPhone and an AIFF through a converting
  destination.

## Mac implementation (2026-12-09, parts 1 and 2)

Where the code is (`Sources/Aktar/Capture/Recording/`):

- `RecordingSettings.swift`: the settings, `RecordingOptions`, and the
  tested math (`RecordingMath`: size, bitrate, frame rates, names;
  `RecordingClock`: pauses taken out; `AudioMixTimeline`: the mix).
- `FragmentedMP4Writer.swift`: AVAssetWriter with the `mpeg4AppleHLS`
  profile, 2 s segments, key frames at most 2 s apart; each segment is
  appended to the file and handed to `onSegment`.
- `ScreenRecorder.swift`: SCStream (420v, BT.709, Aktar's own app
  excluded) plus an AVCaptureSession for the microphone.
- `RecordingSession.swift`: the state machine, the captures folder,
  "After a capture", disk and `maxSeconds` limits.
- `RecordingControls.swift`, `RecordingOptionsButton.swift`: border,
  control bar, menu bar item, the overlay's Options menu.
- `LiveRecordingUpload.swift`: part 2.

Decisions and deviations:

- **Menu bar.** A second status item (red dot and time, orange while
  paused) shows while recording, with Stop, Pause / Resume, Restart and
  Cancel; Aktar's own item is left alone.
- **Overlay.** V switches between screenshot and record mode; the record
  toolbar has Record (default), Options (frame rate, system audio,
  microphone, cursor) and Screenshot (back to screenshot mode). A hint
  line at the top says what record mode does.
- **Captures folder.** A recording is `recording.mp4` plus its first
  frame as `original.png` (1280 px at most), so Recent Captures and the
  quick access card show it without changes. Its date is the file's
  creation date, set to the moment it started: the upload's name, and so
  the key made at the start for part 2, come from it. Edit and Pin are
  hidden for recordings; Copy puts the file on the clipboard; Save As
  copies the MP4.
- **Window recording** follows the window (`desktopIndependentWindow`,
  shadow left out); its end (window closed) stops the recording with a
  notification.
- **Part 2 hand-over.** While recording, `LiveRecordingUpload` sends
  8 MiB parts from the file and keeps the `MultipartSession` in the store
  (file size 0 until Stop). At Stop the session gets the final size and
  goes into the upload as `UploadInput.multipartSession`; the job takes
  it as its own session, so the existing resume path lists the provider's
  parts, sends the rest and completes, whatever the file's size (the
  64 MiB multipart threshold doesn't apply to such a job). The key is
  made at the start from the template and name like the pipeline makes
  it (`UploadManager.generatedKey`), and the pipeline accepts the session
  because its key basis (template and name) and "Delete after" folder
  match. Duplicate reuse is skipped for these uploads (it would hash the
  whole file before the link is copied). Recordings started through the
  local API don't upload while recording.

## Decisions (2026-12-09, Mert)

1. **Linux encoder.** Use the H.264 encoder GStreamer has (VA-API,
   `x264enc`, `openh264enc`, in that order); when there is none, record
   WebM (VP9 or VP8 + Opus, from plugins-good) and say so in Settings >
   Recording ("Install an H.264 encoder for MP4"). The .deb and .rpm
   depend on an H.264 encoder package (`gstreamer1.0-plugins-ugly` on
   Debian/Ubuntu, `gstreamer1-plugin-openh264` on Fedora); AppImage users
   install it themselves. Upload while recording works for WebM too.
   Conversion to MP4 (part 3) without an encoder keeps the original.
2. **Windows HEVC.** HEVC is offered only when Media Foundation has an
   HEVC encoder; H.264 stays the default.
3. **Screenshots and recordings through the API** are allowed for full
   access tokens, always with the recording indicator and the
   notification naming the token; there is no per-token switch.

## Desktop implementation (2026-12-09, Windows and Linux, parts 1 to 4)

Where the code is (`windows/src-tauri/src/`):

- `recording/mod.rs`: the settings, `RecordingOptions`, the same tested
  math as the Mac (size, bitrate, frame rates, names, `RecordingClock`,
  `AudioMixTimeline`), the `Target`s and the `Recorder` trait each
  platform implements.
- `recording/session.rs`: the state machine, the ticker (`maxSeconds`,
  disk under 1 GB), Stop/Pause/Restart/Cancel (confirm over 10 s), the
  hand-over to "After a capture" and to part 2; `recording/controls.rs`:
  the control bar and border windows; `recording/commands.rs`: the
  frontend's commands. The tray (`tray.rs`) carries the red dot, the
  time and the recording items.
- `recording/capture_windows.rs`: Windows.Graphics.Capture frames into a
  Media Foundation Sink Writer (fragmented MP4, H.264 + AAC), WASAPI
  loopback and the microphone mixed by `AudioMixTimeline`. The writer
  goes back once at Stop to write the duration into `mvhd`. That write is
  kept (Explorer and some players read it) and noted in
  `Progress::rewritten_below`; part 2 sends the parts it touched (part 1)
  again at Stop, before the job takes the session over. The sink also
  writes every `tfhd` 4 bytes longer than its flags say, which Safari,
  iPhone and QuickTime refuse (error -12842) while Chrome and ffmpeg play
  it: `fix_fragment_headers` turns those bytes into a sample description
  index (flag 2, value 1) as each fragment is written. HEVC: Windows' fragmented writer
  refuses it even with an HEVC encoder, so `hevc` is probed with a real
  writer and is false in practice.
- `recording/capture_linux.rs` and `recording/gst_linux.rs`: GStreamer
  (`ximagesrc` on X11, `pipewiresrc` from the ScreenCast portal with a
  restore token on Wayland), `mp4mux fragment-duration=2000
  streamable=true` into an appsink, so every byte is final when written.
  Encoder order VA, VA-API, x264, openh264; WebM (VP8 + Opus) without one.
  System audio is the default sink's monitor through PulseAudio/PipeWire.
  Microphones are the PulseAudio provider's sources (`pulsesrc device=`);
  PipeWire's provider lists them again without `internal-name` and is
  skipped. The bar and the border are pinned by their minimum and maximum
  size, as GTK opens a window that can't be resized at least 200 pixels
  tall; the border ignores the pointer only after it's shown (tao has no
  GDK window before). Cancel and Restart end the stream (EOS, up to 2 s)
  before the pipeline goes to Null, as Stop does: `pipewiresrc` set to Null
  while it streams deadlocked (PipeWire 1.6.2, GStreamer 1.28.2).
  Pause on Wayland doesn't touch the pipeline's state: a portal stream
  never comes back once `pipewiresrc` is paused (KDE 6.6), so the encoded
  buffers of the paused stretch are dropped before the muxer and later
  ones are moved back by the time paused (`PauseGate`); video then waits
  for a key frame (a GstForceKeyUnit is sent up), about half a second of
  still picture. X11 pauses the pipeline as before.
- `recording/live_upload.rs`: part 2, the same rules as the Mac. A list
  of parts the SDK can't read (moto names its root `ListPartsResponse`)
  aborts the upload and starts a new one, as the Mac does since 0.18.1.
- `media_processing/`: part 3 (`transcode_windows.rs` Media Foundation,
  `transcode_linux.rs` GStreamer; WAV in shared code).
- `local_api/capture_routes.rs`: part 4.
- Frontend: the overlay's record mode (V, Options, Record), the control
  bar and border pages (`src/windows/capture/RecordingBar.tsx`),
  Settings > Screen Recording, the panel's Record button, duration
  badges, the destination form's Video and Audio section.

Where it differs from the Mac:

- Wayland has no window mode (the portal picks a screen; "Record Screen"
  from the API with a window asks the portal). An area on Wayland is
  cropped only when the portal's stream is the monitor the area is on,
  otherwise the whole stream is recorded. No border window on Wayland.
- X11 window recordings record the window's frame at the start; they
  don't follow the window. Windows keeps the start size and crops or pads.
- Linux offers up to 60 fps; Windows offers 120 when the display does.
- WebM and MKV inputs are always re-encoded by part 3; Linux packages
  depend on plugins-good/ugly/pipewire (.deb) and plugins-good,
  bad-free, openh264, pipewire-gstreamer (.rpm), with libav recommended
  for AAC (Opus in MP4 without it).
- "Open the editor" after a recording shows the quick access card, as
  the editor doesn't take videos.

## Mobile implementation (2026-12-10, part 3)

- Settings: `videoProcessing` / `audioProcessing` on the destination, read
  leniently (`src/lib/upload/mediaConversion.ts`), the form's "Video and
  Audio" section after Image Processing, and the QR transfer only when on
  (as on the Mac). Copy in `src/i18n/conversion-strings.ts`.
- Where: `run` in `src/lib/upload/manager.ts`, after image processing and
  before the metadata removal (the copy loses its location like any other
  file); not for a ZIP, a processed photo, Replace File or an exact key.
- Which files: the same rules as the desktop's `video_plan` in TypeScript;
  the codecs come from the native module (`mediaCodecs`: iOS FourCCs, AAC
  as `mp4a`; Android's MIME types mapped to `avc1`, `hvc1`, `mp4a`). WebM
  and MKV are converted on Android only (iOS can't decode them, as the
  Mac).
- iOS (`modules/aktar-file-processing/ios/MediaConverter.swift`): the Mac's
  `MediaConverter`: passthrough export for a remux, the 4K H.264 preset
  for a re-encode, `AVAudioFile` for WAV (any codec Core Audio decodes,
  IMA4 included). Progress polled from the export session.
- Android (`MediaConverter.kt`): Media3 Transformer 1.9.1 (the version
  expo-video uses: every Media3 module must match), H.264 and AAC, which
  it transmuxes on its own when the input already has them. The re-encode
  bitrate is "High" (0.15 bits per pixel per frame); Android's own quality
  floor can raise it for low frame rates. Media3 reserves about 390 KB of
  `free` space before `mdat` so `moov` is at the front (plays while
  downloading). WAV is written in TypeScript (`writeWAV`): PCM of any byte
  order, float (64-bit becomes 32-bit) and G.711 (to 16-bit); a compressed
  AIFC or CAF (IMA4, AAC, ALAC) is kept as it is with the note.
- The note ("Couldn't convert {0}: kept the original.") is said with the
  "Uploaded" or "Already uploaded" toast of a single upload (there is one
  toast at a time), right away for batches and galleries.
- Tests: `pnpm verify-logic` ("conversion:" checks: settings, plans, the
  WAV header, AIFF / AIFC / CAF samples, the QR transfer, the copy).
- Device QA (M2, 2026-12-10): iPhone 16 Pro simulator (iOS 18.6) and the
  Pixel_API_36_QA emulator, uploads to moto. HEVC MOV to H.264 MP4 (same
  length, plays), H.264 MOV moved without re-encoding (Android: audio and
  video bytes the same), AIFF 16-bit, CAF 24-bit and µ-law AIFC to WAV,
  IMA4 to WAV on iOS and kept with the note on Android, the form and the
  stored JSON. Not tried: WebM on Android (no sample made), a cancel
  during a conversion, the "Converting..." row (the simulator and the
  emulator finished before a screenshot).

