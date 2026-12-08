# Local transcripts and captions

Ofis AKT-69. Videos (and audio) can get a transcript made on the device,
uploaded as WebVTT captions next to the file and shown by the share page
(share-pages.md part 6, `files[].captions`). Nothing goes to a cloud
service. Off by default, and the setting says so plainly. Mac, desktop and
mobile; this file is the spec they follow.

## Setting

App-level, in General (Mac, desktop) / Settings > Uploads (mobile):

- **Transcribe videos on this device** (off by default). Footer: "Aktar
  makes captions for videos and audio on this device. Nothing is sent
  anywhere. The speech model is downloaded once (about 150 MB) when you turn
  this on." (Mac with the system speech model: "uses the speech model built
  into macOS" instead of the download sentence.)
- **Language**: Automatic (default) or one of the model's languages.

Turning it on prepares the model (download or system asset install) with
progress and Cancel; it is off again if that fails.

## Engines

- Mac: Apple's on-device speech (macOS 26 `SpeechAnalyzer` /
  `SpeechTranscriber` when available; else `SFSpeechRecognizer` with
  `requiresOnDeviceRecognition`; a language without on-device support says
  so and is not offered).
- Desktop (Windows, Linux): whisper.cpp through `whisper-rs`, model
  `ggml-base.bin` (multilingual) downloaded from the whisper.cpp model
  repository over HTTPS into the app data folder, checked against a pinned
  SHA-256 in the code; a mismatch deletes it and fails. Audio is decoded to
  16 kHz mono f32 (symphonia, or ffmpeg when present; video containers mp4,
  mov, webm, mkv; audio mp3, m4a, wav, ogg, flac).
- iOS: `SFSpeechURLRecognitionRequest` with on-device recognition (small
  Expo module). Android: whisper.cpp through `whisper.rn` with the same
  model download and SHA-256 pin. If a platform can't do it, the setting is
  hidden there.

## Flow

After a video or audio upload succeeds (not encrypted uploads, not file
requests' received files, not Share Once), when the setting is on and the
file is at most 2 hours long:

1. Transcribe in the background, lowest priority, one file at a time; the
   Library row shows "Transcribing…" and a progress bar where the engine
   reports one.
2. Write WebVTT: cues of at most 2 lines / 42 characters per line / 7
   seconds, from the engine's segments (word timings where available).
3. Upload `<file key>.vtt` (Content-Type `text/vtt; charset=utf-8`) to the
   same destination, and if the record has a share page, rewrite the page
   data with `files[0].captions = [{ "url": <vtt url>, "lang": <detected or
   chosen BCP 47>, "label": <language name in that language> }]` (the same
   page rewrite path Edit Gallery uses; galleries: the file's entry).
4. Record fields: `transcriptKey` (the .vtt key) and `transcriptLang`. The
   transcript text goes into the Library's text index (the OCR search,
   library.md) so the Library search finds videos by what was said.
5. Library: **Show Transcript** (text with timestamps, Copy, Save As…
   `.vtt` / `.txt`), **Transcribe** on older video records or after a
   failure, **Remove Captions** (deletes the .vtt, rewrites the page).

The .vtt is deleted with its file, goes to the trash with it, and is moved
with Replace File (a replaced video is transcribed again).

## Tests

- VTT writer: cue splitting, timestamps `HH:MM:SS.mmm`, escaping `-->`
  and `<`/`&`;
- shared vectors `docs/transcript-vtt-vectors.json` (segments in, VTT out)
  used by every platform;
- page data rewrite adds and removes captions without touching the rest.

## Mac implementation notes

- Code: `Sources/Aktar/Transcripts/` (`Transcript.swift`: WebVTT writer and
  reader, word grouping, eligibility, language labels; `SpeechEngine.swift`;
  `TranscriptQueue.swift`; `UploadManager+Transcripts.swift`),
  `SharePages/PageCaptions.swift` (the page data rewrite),
  `UI/Settings/TranscriptSettingsSection.swift`, `UI/Library/TranscriptViews.swift`.
  Tests: `Tests/AktarTests/TranscriptTests.swift` (the shared vectors, the
  page rewrite, eligibility, trash companions, the sync fields).
- Engine: on macOS 26 and later `SpeechAnalyzer` with a `SpeechTranscriber`
  (`audioTimeRange`, no volatile results) reading an `AVAudioFile`; the
  model is a system asset installed with
  `AssetInventory.assetInstallationRequest(supporting:)` /
  `downloadAndInstall()` (which also reserves the locale), its `progress`
  shown in Settings, Cancel cancels the task and the request's progress.
  Each final result is one segment (`result.range`). Before macOS 26:
  `SFSpeechRecognizer` with `requiresOnDeviceRecognition`, `addsPunctuation`,
  on an `SFSpeechURLRecognitionRequest`; its word segments are grouped
  into segments (`TranscriptWords`: a new one after a pause of 1 s, after
  `.?!`, or before 7 s / 84 characters). A language without on-device
  support isn't listed, and choosing one fails the preparation.
- Audio: the file's sound is exported to a temporary M4A
  (`AVAssetExportPresetAppleM4A`) first, for video and audio alike; a file
  without an audio track fails with "no sound".
- Permission: `NSSpeechRecognitionUsageDescription` (InfoPlist.xcstrings,
  17 languages); Speech Recognition is asked for when the setting is turned
  on. The older engine refuses to run without it; with the macOS 26 engine
  a denied permission doesn't stop the preparation (the engine reports its
  own error if it needs it). No sandbox entitlement is needed for either
  engine (no microphone: files only).
- Setting keys: `transcribeVideos` (Bool), `transcriptLanguage` ("" =
  Automatic). The queue (`transcriptQueue`) and the last outcome per record
  (`transcriptStates`: failed, tooLong, noSpeech) are in the defaults; new
  uploads are staged as APFS clones in
  `Application Support/Aktar/Transcripts/staging/` (capped at 8 GB, past it
  they're downloaded), and the .vtt is cached per record in
  `Application Support/Aktar/Transcripts/<id>.vtt` for Show Transcript.
- Queue: one at a time, `Task(priority: .background)`, waits on Low Power
  Mode, a hot Mac or a battery under 20% (the text index's rules). Turning
  the setting off drops the queue. Show Transcript, Transcribe and Remove
  Captions are in the Library row menu and the detail toolbar menu;
  Transcribe is offered only while the setting is on.
- Destinations: only those that address files by key and make links from
  it (`capabilities.keys && keyLinks`); custom uploaders, Immich, Nextcloud
  shares and pCloud get no captions. The .vtt is written with
  `Cache-Control: public, max-age=60` like pages.
- Page rewrite: `SharePages.settingCaptions` reads the page's data back
  with its keys in order (`JSJSON.parse`), sets or removes `captions` on
  every entry whose URL path ends with the file's key (after `thumb`,
  before `chapters` / `note`), and writes it back in place; the rest of
  the page is unchanged byte for byte (a test checks it equals a page
  built with the captions from the start). Closed links are rewritten at
  `.closed`; open ones are purged. Edit Gallery, Share as Gallery and the
  bucket browser's gallery carry the captions of records that have them.
- Text index: the transcript text is stored in `TextIndex.sqlite` with
  engine `speech`; Clear Index / Rebuild Index and the image counts leave
  those rows. Like image text it's cut at 32,000 characters, so search
  covers about the first half hour of a long video.
- Following the file: deleted with the file (Library, expiry sweeps, the
  bucket browser), moved to and restored from the trash with it
  (`Trash.companionSuffixes` lists `.vtt`), moved with Move to Folder.
  Replace File keeps the key, so the old .vtt is deleted and the file is
  transcribed again (even with the setting off when it had captions).
- History Sync: `transcriptKey` and `transcriptLang` are optional `file.v`
  fields (history-sync.md); no new vector was needed.

### Deviations on the Mac

- "Automatic" is the first of the Mac's preferred languages that the
  engine has: Apple's on-device engines don't detect the language.
- The footer says the model is built into macOS; on macOS 26 macOS itself
  may download the asset the first time, which the preparation progress
  shows.
- No progress bar before macOS 26 until the recognizer reports words.
- An empty transcript (no speech found) uploads nothing and records
  "noSpeech"; the writer returns `WEBVTT\n` for no cues (no vector covers
  that case).

## Desktop notes (Windows and Linux, 2026-12-08)

Built in the desktop repo (`src-tauri/src/transcripts`); where it differs:

- whisper.cpp is built with `GGML_NATIVE=OFF` (`.cargo/config.toml`), so
  it needs an x86-64 CPU with AVX2, BMI2, FMA and F16C (Haswell, 2013, and
  later); on other CPUs the setting is hidden. The Cargo feature
  `local-transcripts` (on by default) builds it; without it the setting is
  hidden too.
- Symphonia reads mp4/mov/m4a, mkv/webm (Vorbis), ogg, mp3, wav, aiff,
  caf and flac; Opus (webm, ogg) and other codecs need ffmpeg on PATH,
  which Settings says when it's missing.
- The queue lives in memory: uploads staged for it that the app quit
  before reading are dropped at the next launch (Transcribe does them
  again). There's no per-record outcome kept; a failure is a notification.
- The .vtt is written without `Cache-Control`; Move to Folder moves it,
  but the page's caption link isn't rewritten by the move.
- Remove Speech Model in Settings deletes the model (the setting goes off).
