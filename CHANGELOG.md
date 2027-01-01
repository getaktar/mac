# Changelog

All notable changes to Aktar are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.40.0] - 2027-01-01

### Added

- A gallery in the Library shows its files and its actions (Copy Link, Open in
  Browser, Edit Gallery) next to the list.

### Changed

- The Library's sidebar, toolbar and search field stay in place when you go
  from one page or view to another, which also makes switching faster. Typing
  in the search field on a page like Statistics searches History.
- Every Library page has its name in the title bar, and Copy URL and the other
  actions of an upload are in its details. In a bucket, the Trash and
  Requests, the page's own actions are below the list.
- The line between the list and the details can be dragged.
- Statistics fills the window, lines up its tables and cards, and labels the
  By Month chart with the number of uploads and their size.
- Starred, Requests and Galleries open with the first item selected.
- An upload's tags show as colored dots in the Library list, so its name has
  room.

### Fixed

- Broken Links: Retry checks only that link, Upload Again keeps the link in
  the list until the new file is uploaded, and the search field works there.
- Statistics no longer jumps to the top when a price or a bucket count
  changes.
- The Trash no longer says it's empty while it's loading, and destinations
  with nothing in the trash aren't listed.
- Overview lists all your destinations, and the Storage map no longer gives
  two of them the same color.
- In Overview, Storage map, Board and Collections, clicking a page in the
  sidebar opens it.
- Going back from a view without the sidebar no longer makes the window wider.
- If this Mac's history file is lost, emptied or put back from an older
  backup, History Sync brings the history back from what it knows instead of
  deleting it on your other devices.

## [0.39.1] - 2027-01-01

### Changed

- Small files don't wait for big ones: while three large uploads are going, a
  screenshot or another small file you upload starts right away. Up to six
  small files go up at once to R2, S3 and other S3-compatible storage.
- A new file starts uploading at once instead of being read through first to
  see if it was uploaded before.
- A watched folder's waiting files are one line in the Library, and thousands
  of them no longer slow the app down or hold back the Finder badges.
- Searching a large bucket, deleting many files from it, Clean Up's filters,
  History Sync, uploading a folder with its structure and finishing a long
  scrolling capture no longer make Aktar stutter.

### Fixed

- Two files with the same name uploaded at the same moment could get the same
  link; the second one is numbered now.
- If the history can't be read during a sync, the sync stops and tries again
  later instead of taking the missing uploads for deleted ones.
- A file changed while it's being uploaded is no longer remembered as the
  version from before the change.

## [0.39.0] - 2026-12-30

### Added

- Settings > Integrations lists the plugins for Raycast, VS Code, Obsidian,
  JetBrains, Logseq and Joplin, with the apps installed on your Mac first.
- AI Tools and Command Line, on the same page: whether the `aktar` command is
  installed (and, from Homebrew, whether an update is available), and the
  command or configuration that adds Aktar to Claude Code, Codex, Cursor or
  VS Code for the folder you choose.
- A button that opens the Shortcuts app, for Aktar's actions there.

### Changed

- The local API's port, tokens and access log moved to Settings >
  Integrations > Port and API Tokens.

### Fixed

- The Library could show uploads in the wrong order after History Sync changed
  the dates of several at once.

## [0.38.1] - 2026-12-29

### Changed

- The Library keeps up with a history of thousands of uploads: searching,
  tagging, starring, switching views and selecting many files at once no
  longer make it stutter, and Command-A on 5,000 uploads doesn't hang.
- Previews of large text files and pictures open right away.
- The bucket browser adds a finished upload to the list instead of loading
  the folder again, and dropping a large folder starts uploading sooner.
- Deleting many files from a bucket, and in Clean Up, is several times faster.
- A folder of photos or videos uploaded as a ZIP is packed without trying to
  compress them again, which only took time.
- SFTP transfers are up to three times faster on connections with some delay.
- WebDAV uploads no longer ask for folders that are known to be there.
- With many uploads or short links, the Finder badges and widgets are updated
  in the background.
- The capture editor stays smooth with backdrops and shadows, GIFs are made up
  to three times faster, Copy is quicker on large screenshots, and a long
  scrolling capture needs far less memory.
- Share pages: Download All fetches several files at a time, and the waveform
  is drawn for audio of up to 5 minutes and 20 MB.

### Fixed

- Uploading eight or more images at once with the sensitive info check on could
  stop every upload until Aktar was opened again.
- The messages shown when the capture tool isn't installed or doesn't open
  point to where the setting is now: Settings > Screenshots > Capture tool.
- A video whose location is removed gives the same file each time, so it's
  recognized as already uploaded, and its upload can go on after a restart.

## [0.38.0] - 2026-12-27

### Added

- New Note (the menu bar panel's More menu, File > New Note): write Markdown
  with a live preview, or plain text, and share it as a page. The draft is
  kept, and sharing it again updates the page at the same link.
- An HTML file's share page shows it as a page instead of as its source: a
  report from an AI agent, say, opens in the browser. It runs in a sandbox,
  cut off from your bucket's other files; Source shows the code. Scripts and
  styles have to be in the file itself.

### Changed

- Estimated costs in Statistics use Cloudflare R2's price from January 1,
  2027 ($0.0185 per GB-month). Subscriptions from before that pay $0.015
  until March 15, 2027.

### Fixed

- A watched folder that deletes uploads with their files asks about a large
  deletion also when it comes in bit by bit: files deleted one after another
  within a minute count as one. Some could be deleted from the bucket without
  asking.
- SFTP and SCP: about 1 in 256 ECDSA keys was refused with "The private key
  can't be read."

## [0.37.1] - 2026-12-26

### Fixed

- Deleting one file of a group for good from the Trash no longer deletes the
  gallery page the group's other files share. It goes with the last of them.
- With Trash on, deleting an upload that came from another device with History
  Sync takes it out of the history. The file went to the trash, but its entry
  stayed, and the Trash didn't restore it with its details.
- When a gallery's page can't be read, Edit Gallery says so instead of opening
  without the uploads the group reused from before, which saving then took off
  the page.

## [0.37.0] - 2026-12-25

### Changed

- Deleting an upload takes it off the gallery pages that show it. The page is
  written again at the same link, so no tile is left that fails to load, and
  restoring the file from the trash puts it back in its place. This covers
  galleries of files uploaded together and ones made with Share as Gallery,
  also while their link is closed, and files deleted by Undo, Delete After,
  the bucket browser and the local API. A shared gallery whose last file is
  deleted says that its link is closed, and opens again when a file is
  restored.
- A gallery page with one file left shows that file's name instead of
  "1 files".

### Fixed

- A file deleted while the rest of its group was still uploading, or while a
  gallery page with it was being written, no longer ends up on that page.
- Edit Gallery keeps a step guide's title, step numbers and captions. Saving
  used to turn the guide into a plain gallery. If the page can't be read,
  saving now stops with an error and the page stays as it was.
- Edit Gallery no longer opens a link again that was closed on another device.
- A gallery named through the local API keeps its name in Edit Gallery, and a
  shared gallery emptied there shows as closed in the Library.
- Galleries made with Share as Gallery go along with Move and Keep Links:
  Edit Gallery and Close Link change the page on the new destination.
- Closing a page's link twice in quick succession no longer loses the page,
  so Reopen Link brings it back.

## [0.36.1] - 2026-12-23

### Fixed

- The Library responds faster with a long history: selecting an upload took
  longer the more uploads there were. An upload in progress no longer
  updates the whole window several times a second.

## [0.36.0] - 2026-12-22

### Added

- pCloud as a destination. Sign in with pCloud opens pCloud's own page in
  the browser and comes back to Aktar with the account; no password or app
  key is typed or stored by Aktar, only pCloud's access token. Uploads go to
  a folder (`/Aktar` by default, made when missing), and each upload gets a
  pCloud public link: a page with a download button. Accounts in pCloud's
  Europe region are picked up from the sign-in.

### Fixed

- pCloud: Test Connection and uploads no longer fail with "File or folder
  not found. (2055)" when the file isn't there yet; pCloud answers that way
  now instead of the codes its documentation lists.

## [0.35.0] - 2026-12-20

### Changed

- Settings is laid out like System Settings. Destinations sits on top as a
  card with the default destination's name, and the other pages are in
  groups: Capturing (Screenshots, Screen Recording, Shortcuts), Sharing
  (Uploads & Links, Watched Folders), Your Data (Library, Sync, Privacy &
  Security) and App (General, Integrations, About).
- Each page shows its most used settings, and rows with an arrow open
  inner pages for the rest: Capture Options, Copy Text from Screen, Read QR
  Code and Step-by-Step Guides under Screenshots; Video, GIF and Webcam and
  Effects under Screen Recording. The back button returns to the page.
- General is short now: language, Open at login, the Dock icon and
  Updates. The three update settings are one choice: Install
  Automatically, Only Check or Off.
- Output and the upload settings are one page, Uploads & Links. Search
  Text in Images, Transcripts, Thumbnails and how the Library opens are on
  Library. The sensitive info check, macOS permissions and VirusTotal are
  on Privacy & Security. The Finder extension is on Integrations.
- Every page starts with a card that says what it's for.

### Added

- A search field on top of the Settings sidebar finds the page a setting
  is on.

## [0.34.0] - 2026-12-20

### Changed

- Aktar uses much less memory while it waits in the menu bar: about 22 MB
  instead of about 130 MB.
- The Library no longer opens when Aktar starts or when you log in: Aktar
  waits in the menu bar. A new install with no destination still opens it,
  and opening Aktar again shows it.
- Closed windows free their memory.

### Fixed

- Opening Aktar again brings back a minimized Library or Settings window.

## [0.33.0] - 2026-12-19

### Added

- Google Cloud Storage in the S3 Service list (Other S3-Compatible): the
  XML API endpoint with HMAC keys, path-style addressing, region `auto`.
  Lifecycle rules (Delete after) aren't offered: GCS's XML API wants its
  own lifecycle format.
- After Upload webhooks to Slack and Discord post a readable message
  (`<file name>: <link>`, the short link when there is one) instead of the
  JSON payload. Recognised by address, like a file request's notify URL.
- Settings > General > Show Dock icon: off keeps Aktar in the menu bar
  only, even while a window is open (getaktar/mac#3).

### Fixed

- The Dock icon appeared after clicking the menu bar icon and stayed until
  Aktar quit (getaktar/mac#3). Only titled, normal windows (Library,
  Settings, editors) show it now; panels (the menu bar panel, quick access,
  pins, capture overlays, recording controls) never do, and a window hidden
  without closing is noticed too.

## [0.32.0] - 2026-12-18

### Added

- Aktar Edge: an optional, open-source Cloudflare Worker
  ([getaktar/edge](https://github.com/getaktar/edge), MIT) that Aktar sets
  up in your own Cloudflare account, in front of your bucket. Set Up Aktar
  Edge… is in a destination's Advanced tab, and Set Up Cloudflare R2 has
  Also set up Aktar Edge. You paste one API token from a link that fills in
  its permissions; Aktar creates a D1 database, uploads the Worker, puts it
  on your bucket's own domain (every link is counted) or on a workers.dev
  address, and adds Turnstile for comments. The token isn't stored. Update
  Edge…, Remove Edge… and Forget Edge are in the same section. Aktar still
  runs no server: the Worker, its database and your files are all yours.
- Views and downloads: an upload's details show Views, Downloads and First
  viewed, and the Table has a Views column. Link previews and crawlers are
  counted apart as bots.
- Notifications for a first view, a reached download limit and a new
  comment, from events Aktar reads at launch and every 15 minutes. Also send
  to forwards them to ntfy or a webhook of yours, even while Aktar is
  closed.
- Download limits: Upload with a Download Limit… (in the menu bar panel and
  the File menu) allows 1 to 100 downloads; 1 makes a one-time link. After
  the last one the link answers 404 and the file is deleted. Limited Link…
  in the Library makes a limited copy of something already uploaded, while
  the file's own link keeps working. An upload's Edge links list every
  limited and long link with the downloads left or the end date, with Copy
  and Close.
- Private links longer than 7 days: Valid for 30 Days, Valid for 1 Year and
  Until a Date… in Copy Temporary Link, and 30 days and 1 year in the
  destination's and the panel's link choice. They're signed on your Mac
  with Edge's key, and Close ends any of them early.
- Comments and reactions on share pages: off until you turn them on for one
  page in the Library or for every new page in the Edge section. The
  details show the reaction counts and the comments, each with Delete.
  Rate limited, and checked with Turnstile when your token allowed it.
- Move and Keep Links…: moves a destination with Edge on your own domain to
  another S3-compatible service, such as from R2 to Backblaze B2. The
  Worker reads the new bucket first and the old one after it, so links
  work during and after the copy; Stop Reading the Old Bucket ends the
  fallback.
- Import from Another Service…: brings your files over from Zipline,
  chibisafe (v6 and v7) or XBackBone with their names and dates, and
  Zipline's view counts. With Edge on the target, the old addresses
  redirect to the new links once the old domain points at Cloudflare;
  without it, Export Redirect Map… saves them as CSV, a _redirects file or
  an nginx map. Importing the same address again skips what's already
  there.
- The local API and the aktar CLI reach Edge: views, `--downloads`,
  `--expires 1y` and comments (GET, PUT and DELETE
  /v1/uploads/{id}/comments).

### Changed

- A limited upload never goes to the Trash: deleting it deletes it for
  good, closes its limit and says so first. It also never gets a temporary
  link, a share page, a gallery or a Limited Link of its own.
- Deleting an upload for good, from the Library, the bucket browser, Bucket
  Cleanup, the local API, a watched folder or a mirror, has the Worker
  forget its counts and comments. These clean-ups are saved and retried at
  launch when the Worker or the bucket can't be reached.
- A link known to be used up shows Used up instead of Copy in the details,
  the Table, the Edge links and the menu bar's recent row, also after a
  restart, and bulk Copy URLs and Copy Markdown leave it out.
- Opening an upload in the Library no longer counts as a view: previews,
  the viewer and the transcript player read the bucket directly.
- Turkish: "bağlantı" instead of "link", the informal "sen" throughout, and
  typographic apostrophes.

### Fixed

- Deleting from the Table layout could crash the app.
- The Grid's and the Wall's thumbnails could spill past their column.
- The Trash showed the day before the deletion for some uploads.
- An R2 refusal without an error code (a malformed Access Key ID) now says
  to check the keys, and TLS or host-not-found errors show the system's
  message instead of a raw code.
- "Delete 1 files?" and other singular texts read in the singular.

## [0.31.0] - 2026-12-13

### Added

- New look across the app: a new accent color and status colors, and
  redesigned windows from the menu bar panel to Settings.
- Library views: besides the standard sidebar, list and details, the
  View menu offers twelve more layouts (Grid, Table, Wall, Timeline,
  Calendar, Board, Viewer, Columns, Collections, Overview, Storage map
  and Photos). Each window remembers its view; set the default in
  Settings > General.
- Board: one column per destination. Drag a card to another column to
  copy the file to that destination; the column shows the upload with
  its progress until the new card arrives.
- Storage map: shows what takes up the space per destination and can
  move old files to another destination. Small tiles hide their label,
  long destination names are cut in the middle, and the legend wraps and
  folds into "+N more" after eight destinations.
- Broken Links page with Ignore, and filters in Clean Up.

### Changed

- Menu bar panel: new destination card, drop zone tiles, status strips
  and rows.
- Welcome screen with Connect Storage, import and the guided Cloudflare
  R2 setup. Connect Storage and Add Destination open a provider grid,
  and the R2 setup has four steps with a step indicator and a bucket
  list.
- Destination form: an Essentials tab and an Advanced tab with a section
  sidebar that marks changed sections, sections per destination type,
  uploader import and JSON editing, and Test Connection results as a
  capability grid.
- Settings opens larger with colored sidebar tiles and card surfaces.
  General starts with an App group (language, open at login, updates),
  then Capture and the shortcuts. Destinations show provider tiles, a
  Default badge, one import menu and a Use For summary. Output picks the
  format with a segmented control, inserts template variables and shows
  a live preview.
- Redesigned capture overlay, quick access card, Pin, sensitive info
  review, recording controls, trim editor, transcripts, Combine and
  Split, the editor, Request Files, Share Text Once, Statistics, gallery
  editing, the bucket browser and Check Bucket.
- Statistics fills the window next to the Library sidebar.
- Library at narrow windows: side panels narrow and then fold behind a
  Details button, and the selection bar and View button shorten.
- Search help as grouped cards with term chips that add a filter or a
  date to the search.
- Copy Text from Screen and Read QR Code show their result in a
  floating card with a preview, a format switch for text, and Open Link
  and Copy for codes.
- Import from Another Device with a camera card and scan frame; the
  import review sums up what is ready, needs a key or can't be imported.
- Permission windows for Input Monitoring, camera, microphone and speech
  recognition, QR share, watched folder sheet and share page layout
  (top bar actions, design presets, footer) in the new design.
- Widgets with the Aktar mark and a title row, a thumbnail row in medium
  Recent Uploads, a filled Quick Upload button and per-destination bars
  in Storage.
- Finder menu items have symbols, and Copy Temporary Link in Finder
  offers the Library's five durations (5 and 15 minutes added).
- Reduce Motion: the countdown shows only the number, notices fade, and
  scrolling and progress no longer animate.
- German: Capture is now "Erfassen", so it differs from Record.

### Fixed

- Widgets: the large Recent Uploads and medium Storage headers stay
  inside the widget; small Storage drops the total beside its title and
  medium Storage shows four destinations in two columns.
- Settings shows the Finder extension as on when it is running, also on
  macOS 27 where the system reports it as off.
- Board: a card copied to another column no longer disappears into the
  Outbox, which listed uploads under way as Waiting.
- Cloudflare setup: the chosen bucket row reads as selected.

## [0.30.0] - 2026-12-11

### Added

- Screen recording (docs/screen-recording.md): a Record Screen shortcut,
  Record in the panel and Record Screen in its More menu, or V in the
  capture overlay. Drag an area, click a window (followed when it moves)
  or press F for the whole screen. Settings > Recording: H.264 or HEVC,
  30/60/120 fps, Standard or High quality, system audio, the microphone
  and the cursor. While recording, a red dot with the time in the menu
  bar and a control bar beside the area (Pause, Stop, Cancel, Restart);
  Aktar's own windows are never recorded. The MP4 is kept in Recent
  Captures and handled by "After a capture" like a screenshot.
- Upload while recording: on S3-compatible destinations the recording
  goes up in parts as it is made, so the link is ready when you press
  Stop, however long it was.
- Video and audio conversion per destination (Media processing): video
  to MP4 (H.264 + AAC; a MOV is remuxed without re-encoding) and AIFF/CAF
  to WAV. The panel shows "Converting..." during a re-encode.
- Local API endpoints for screenshots, recordings, text recognition,
  galleries, share pages, file requests and stats (for the CLI's MCP
  tools); screenshots and recordings through the API always show the
  recording indicator and a notification naming the token.
- Trim editor for screen recordings (docs/recording-tools.md, part 3):
  Edit on a recording (Recent Captures, the quick access card, "After a
  capture" set to Open the editor) and Edit Again in the Library for an
  uploaded recording (Save and Replace keeps its link). A filmstrip with
  the waveform, a playhead, Space to play, the arrows to step a frame,
  zoom; drag the yellow handles to trim (they snap to key frames), drag
  on the timeline or press I and O to select a range, then Delete cuts it
  out (a cut shows as a gap: click it, Restore) or M mutes it; Mute for
  the whole video; Speed 0.5x, 1x, 1.5x, 2x with the pitch kept; Undo and
  Redo. Upload, Save As..., Copy and Export as GIF. A trim at key frames
  is copied without re-encoding, anything else is H.264 + AAC at the
  recording's "High" bitrate. The original stays; the edit list is kept
  as `edits.json` so it reopens as it was.
- GIFs (part 1): Settings > Recording > Format: Video (MP4) or GIF, also
  in the record toolbar's Options; a GIF recording is made into a GIF at
  Stop (no sound, no upload while recording) and the MP4 stays as its
  source. Convert to GIF on a recording in Recent Captures, the quick
  access card (More), the trim editor and the Library's menu for any
  video upload (downloaded first when it isn't on this Mac): a new upload
  with its own link. Options: frame rate 10/15/20/25 fps, width
  Original/1280/960/640/480 px, quality Standard/High, loop. Asks first
  above 60 seconds, stops at 100 MB, "Making GIF... 40%" with Cancel in
  the panel. The encoder is the shared Rust gif-core (rust/gif-core, in
  the aktar-sftp-ffi library). Local API: `"format": "gif"` in
  `POST /v1/recordings` and `POST /v1/uploads/{id}/gif`.
- Webcam bubble, clicks, cursor highlight and keystrokes in recordings
  (part 2), all off by default, in Settings > Recording and the record
  toolbar's Options: a mirrored camera bubble (Small/Medium/Large,
  round or rounded square) in a corner of the area, draggable while
  recording (outside the area, with a note, when the area is too small);
  a ring where you click (another color for right clicks); a yellow
  circle around the pointer; the keys you press as keycaps at the bottom
  (Only shortcuts by default, or All keys with typed words; a lock while
  a password field has secure input). Keys need Input Monitoring, asked
  for only when the setting is turned on, and are only read while
  recording. Local API: `"webcam"`, `"clicks"`, `"keys"` in
  `POST /v1/recordings`.
- Sensitive info check for PDFs, text files, ZIPs and folders
  (docs/checks-and-extras.md, part 1): secret file names (`.env`, SSH and
  cloud keys, keystores...), keys and tokens in the text, the PDF's
  author and creator in its metadata (with XMP), named in one sentence
  ("report.pdf has 1 API key on page 3 and an author name in its
  metadata."). A folder can leave the flagged files out of its upload.
- Check Bucket (part 3) for S3 destinations, in the form and offered
  after the first good Test Connection: public listing and public write,
  CORS, the rule for unfinished multipart uploads (Add Rule) and Delete
  After's rules (Set Up Rules), versioning, r2.dev, egress, encryption
  and Object Lock, each with what to do about it. Local API
  `GET /v1/destinations/{id}/check`.
- Link health (part 2): once a day Aktar checks the links of the last 90
  days (and their short links), and notifies when one stopped working.
  Library > Broken Links with Re-upload, Copy New Link and Remove from
  History, Check Links Now, and Settings > General > Check shared links
  daily.
- Border and shadow in the editor (part 4), Split (rows and columns up to
  10 x 10, guides you drag; the parts as one gallery or saved to a
  folder) and Combine (2 to 20 images from Recent Captures, the Library
  or dropped on the editor; side by side, stacked or a grid with a gap, a
  background and alignment; a new capture whose images can still be
  moved).
- Finder badges and menu (part 5): an Aktar Finder extension marks
  uploaded files (and a clock while they upload) and adds Copy Link, Copy
  Temporary Link, Copy Short Link and Show in Aktar to their menu, Upload
  with Aktar to the others. Off until turned on in System Settings;
  Settings > General > Finder shows it.
- Widgets (part 6): Recent Uploads (click a row to copy its link), Quick
  Upload (Paste and Upload, Capture, Record Screen) and Storage (this
  month per destination, with the estimated cost).

## [0.29.0] - 2026-12-09

### Added

- Captions for videos and audio, made on this Mac (docs/local-transcripts.md):
  Settings > General > Transcribe videos on this device (off by default)
  and a Language (Automatic or one of the languages macOS transcribes on
  the device). Turning it on gets Apple's speech model ready, with
  progress and Cancel. After a video or audio upload (not encrypted ones,
  file requests' received files or Share Once, at most 2 hours) Aktar
  transcribes it in the background, uploads `<file>.vtt` next to it and
  adds the captions to its share page (galleries: that file's entry);
  nothing is sent to a speech service. The Library shows
  "Transcribing...", finds videos by what was said, and has Show
  Transcript (times, Copy, Save As .vtt or .txt), Transcribe (older
  uploads, or again after a failure) and Remove Captions. The captions
  follow their file on delete, trash, restore and moves; Replace File
  transcribes the new file again. History Sync carries `transcriptKey`
  and `transcriptLang`.
- Aktar's own capture: "Capture with" > Aktar, the default for new
  installs (existing installs keep their tool). The screen is frozen
  first, then you drag an area (Space moves it, Shift keeps it square,
  the arrows nudge it), click a window (with its shadow, a setting) or
  press F for the whole screen; R takes the last area again, C copies the
  color under the cursor, M measures in pixels, and a magnifier shows the
  pixel position and color. A toolbar under the area has Upload, Edit,
  Copy, Save... and Pin. Settings: After a capture (upload, quick access
  overlay or editor), Capture delay (3, 5, 10 s), Keep captures for (7,
  30, 90 days or forever) and Include window shadow. Without Screen
  Recording permission, Capture says so and can use macOS's tool once.
- Annotation editor: select, arrow, line, rectangle, ellipse, pen, text,
  highlighter, numbered steps, blur, pixelate, crop and stamps, eight
  colors and a custom one, three widths, unlimited undo, zoom and pan.
  Upload, Copy, Save As (PNG or JPEG), Pin. Blur and pixelate never leave
  the original pixels in the image. A backdrop panel adds a solid color,
  a gradient or the image's blurred edges around it, with padding, corner
  radius, shadow and an aspect ratio.
- Edit Again in the Library on an upload made from a capture: the editor
  opens with its layers, and Save and Replace writes the new image to the
  same key, so the link stays. The layers stay on this Mac
  (`document.json`, shared format with shared vectors in
  docs/capture-editor-vectors.json); History Sync carries the record's
  `captureId`.
- Pin: a capture in an always-on-top window; drag, scroll to scale,
  Option-scroll for opacity, double-click to edit, right-click for Copy,
  Upload, Edit, Save As and Close.
- Quick access card in the bottom-left corner after a capture (when
  After a capture says so): Upload, then Copy Link, Copy, Edit, Pin, Save,
  and the thumbnail drags out as the PNG. Recent Captures (the last 20) in
  the panel's More menu. Spec: docs/capture-editor.md.
- Check for sensitive info before uploading (Settings > Capture tool, on
  by default): screenshots and images (up to 50 MP, through the text
  recognition) and clipboard text and text files (up to 1 MB) are checked
  on this Mac for API keys and tokens (AWS, GitHub, Slack, Stripe, Google,
  OpenAI and Anthropic style keys, JWTs), private keys, email addresses,
  card numbers (Luhn), IBANs (mod-97) and phone numbers. When something
  is found, the upload waits: Blur and Upload (pixelates what was found,
  and the layers stay editable), Review in Editor, Upload As Is or
  Cancel; for text, Mask and Upload keeps the first 4 characters of each.
  Watched folders, the local API and Shortcuts don't wait: a notification
  says what was found. Shared vectors: docs/sensitive-info-vectors.json.
- Scrolling capture: S on an area (or Scroll in the toolbar, or More >
  Scrolling Capture...) captures the area while you scroll and stitches
  it into one tall (or wide) image, up to 30,000 pixels, with sticky
  headers kept once, a live preview, Auto-scroll and Done (Enter) / Esc.
  Shared vectors: docs/scrolling-capture-vectors.json.
- Steps: Start Steps (More menu, a shortcut, or Steps in the capture
  toolbar) turns every capture into a numbered step in a floating list
  (captions, reorder, delete, Edit). Finish asks for a title and uploads
  one gallery page with the steps numbered and their captions under each
  image (also in the lightbox); Copy as Markdown copies a Markdown
  version. Share page template: `files[].note`, `title` and `"steps":
  true` (docs/share-pages.md, part 8); older pages look as before.

- Copy Text from Screen can copy Markdown (tables stay tables) or JSON
  (every piece of text with its place in the picture): Settings > General,
  Copy text as. Plain text stays the default. Spec:
  docs/text-from-screen.md, shared vectors docs/text-from-screen-vectors.json.
- Page Look per destination (destination settings, Page Look): a theme
  (Light, Dark, Paper, Mono, Night, Ocean), an accent color, a name and
  logo at the top, a footer line, a tab icon, and Hide "Shared with Aktar".
  Every page written for the destination gets it: share pages, galleries,
  text and encrypted pages, request pages and closed links. It travels in
  QR transfers. Spec: docs/share-pages.md, part 7.
- Share Text Once (the panel's More menu): a text, encrypted on this Mac,
  behind a link that can be read once. The page shows it, then deletes the
  text and itself from the bucket. Expires after 1 hour, 1 day or 7 days.
  S3 destinations only; the bucket's CORS rule for file requests now also
  allows DELETE. Shows as "Share Once" in history.
- Edit Gallery... in the Library (an upload's menu, and Library >
  Galleries): reorder its files, remove some, add other uploads of the
  same destination and pick the cover. Save writes the page again at the
  same link.
- File requests check what they receive: when a request names file types,
  a file whose first bytes aren't that format is deleted unread; and with
  Check Received Files with VirusTotal (Settings > General > File
  Requests, API key in the Keychain), a file VirusTotal engines flag is
  deleted. Only the file's SHA-256 is looked up. The notification says how
  many files were refused.
- Sensitive info check, from device QA: labelled secrets
  (`AWS_SECRET_ACCESS_KEY=...`, `DB_PASSWORD=...`, `"client_secret": ...`)
  are found, only the value counts; text read from an image has a label's
  spaces joined first (`AWS SECRET ACCESS KEY`); Blur and Upload uses
  blocks as tall as the line, so nothing stays readable.

### Fixed

- History Sync no longer turns itself off when the destination's
  `sync.json` is missing but this device's sync files are still there: it
  says so and retries ("Check the destination's settings").
- Bucket Cleanup keeps a video's `.vtt` captions with it.

## [0.28.0] - 2026-12-07

### Added

- History Sync (Settings > Sync): upload history, stars, notes, tags,
  collections and short links stay the same on your devices through a
  destination you already have (S3, WebDAV, SFTP, FTP or a folder),
  end-to-end encrypted with a sync passphrase. Uploads from destinations
  that aren't on this Mac show greyed with their storage actions off, and
  the Library can show only destinations on this Mac. Share to Another
  Device can include the sync key. Spec: docs/history-sync.md.
- Library: star uploads, add a note, tag them and put them in collections
  (Library sidebar: Starred, Collections, Tags), each opening History
  filtered to them. Drag rows onto a collection to add them.
- Search syntax: `tag:`, `in:`, `is:starred`, `has:note`, `has:tag`,
  `has:text`, `type:`, `dest:`, `after:`, `before:`, quoted phrases and
  `-word`; plain words also match notes, tags and collections.
- Bulk actions on a multi-selection: star, tags and collections, Copy
  Temporary Links, Download as ZIP (streamed to disk, ZIP64), Share as
  Gallery from existing uploads (Library > Galleries), Move to Folder,
  Delete After (by the bucket's rule or by Aktar itself), with a result
  sheet for partial failures and Undo. The bucket browser gets the remote
  ones.
- Statistics: uploads, stored now, per destination with an estimated
  monthly cost from list prices (or your own), by month, type and source,
  and Count Everything in the Bucket.
- Search Text in Images: text in uploaded images is read on this Mac
  (Vision) into a local index, so search finds screenshots by what they
  show. It never leaves the Mac. Index Older Uploads, Rebuild and Clear in
  Settings > General.
- FTP and FTPS destinations (explicit or implicit TLS, passive mode, a
  part file renamed into place). FTPS checks the server's certificate and
  trusts one that fails the check only by its SHA-256 fingerprint, after
  Test Connection asks; a changed certificate that fails the check is
  refused. Plain FTP shows that it sends passwords unencrypted.
- SCP destinations for SSH servers without the SFTP subsystem, with the
  SFTP destination's sign-in and host key check. Where the server runs
  shell commands, uploads go through a part file and Delete and Undo work;
  where it doesn't, Aktar says the file stays on the server.
- Nextcloud destinations: files go over WebDAV and the link is a public
  share made by Nextcloud (share page or direct download, or your own
  Public Base URL). Deleting removes the share too.
- GitHub Repository destinations: each upload is a commit to a branch,
  made with a fine-grained token, and links go through jsDelivr,
  raw.githubusercontent.com or your own URL (GitHub Pages). Files over
  50 MB are refused.
- Immich destinations: photos and videos go to your Immich library and
  the link is an Immich shared link (share page or the original file).
  Deleting removes the link and moves the asset to Immich's trash, and
  never deletes a photo the library already had.
- Imgur destinations with your own Client ID, as a ready-made custom
  uploader (Edit as Custom Uploader opens the full form). Only images.
- Folder destinations: a folder on this Mac, such as one a web server
  serves, iCloud Drive or a mounted NAS share, picked once and kept with a
  security-scoped bookmark. With a Public Base URL links work as for any
  destination; without one the file URL is copied. A folder destination
  stays on this Mac (it isn't sent with Share to Another Device).
- Share to Another Device sends the new destinations as transfer format 4
  (older versions say they need a newer Aktar). The local API reports the
  kinds `ftp`, `scp`, `github`, `immich` and `local`, and `uploadProvider`
  for Imgur.
- Import from ShareX brings in FTP and FTPS accounts, ownCloud / Nextcloud
  with share links as Nextcloud, Imgur (enter your own Client ID) and
  local folders (choose the folder again on the Mac). Import from PicGo /
  PicList brings in `github`, `imgur` and `local` uploaders, and uPic its
  `github` and `imgur` hosts.
- Local API: uploads have `starred`, `note`, `tags` and `collections`;
  `query` takes the search syntax; `tag`, `collectionId` and `starred=1`
  filters; `PATCH /v1/uploads/{id}`, `GET /v1/tags`, `GET /v1/collections`.
  Destinations have `capabilities` (keys, list, copy, rename, temporary
  links, expiry rules, file requests, share pages, key links, exists,
  delete), so clients can hide what a destination can't do.

## [0.27.0] - 2026-12-05

### Added

- Custom Uploader, a new kind of destination for upload servers such as
  Zipline, XBackBone, chibisafe, Chevereto, Pomf, Uguu, catbox or a script
  of your own: Aktar sends the file in the HTTP request you describe
  (method, URL, query, headers, multipart form fields or the raw file) and
  takes the link, a thumbnail link and a deletion link from the answer,
  with ShareX's functions ({json:...}, {xml:...}, {regex:...}, {header:...}
  and the rest). Deleting and Undo go through the deletion link. Test
  Connection uploads a tiny PNG, checks the link and deletes it again.
  Redirects are never followed, and plain http is only allowed for this
  computer unless you allow it (docs/custom-uploaders.md).
- Import Uploader File: ShareX `.sxcu` and ishare `.iscu` files become a
  Custom Uploader (ishare's S3, WebDAV and SFTP uploaders become those
  destinations). A review shows where your files and token would go before
  anything is saved. Custom uploaders are shared with another device by QR
  code too (transfer format 3; older versions say they need a newer Aktar).
- Import from ShareX brings in ShareX's custom file uploaders, and then
  takes ShareX's history (History.db, History.json or a `.sxb` backup) for
  the destinations it added.
- Import from PicGo / PicList (`data.json`) and uPic (`uPic_hosts.json`):
  their S3, WebDAV, SFTP and custom HTTP uploaders become destinations.
- Local API: destinations say `kind: "http"` and `hasShortener`; uploads
  say whether they can be deleted.

### Fixed

- WebDAV Test Connection says the account can't write only when the server
  refuses the write (403 or 405); a redirect, a wrong password, a full disk
  or a server error is shown as it is.
- Retry, and the automatic retry when the connection comes back, use the
  destination as it is now, so fixing a destination and pressing Retry
  works. A link copied before the upload is kept when it still points at
  the file; otherwise the new link is copied and a notification says so.

## [0.26.0] - 2026-12-04

### Added

- Watermark per destination under Image Processing: a text or a logo, in a
  corner or the middle, at 30, 50, 80 or 100% opacity and 10, 20 or 30% of
  the photo's width. The logo stays on this Mac; it's never uploaded or
  sent with a destination transfer. Without the logo file the text is used,
  and without either the photo goes up unmarked (docs/watermark.md).
- Trash: deleting a file moves it to `.aktar-trash/<date>/` in the bucket
  for 30 days, and Library > Trash restores it with the same link. A
  lifecycle rule (`aktar-trash-30d`) deletes it for good; where the key
  can't set one, Aktar empties the trash itself. "Keep Deleted Files for 30
  Days" per destination, on by default (docs/trash.md).
- Share pages: Close Link makes the page say the file is no longer
  available (the file stays in the bucket and its own link works), and
  Reopen Link brings the page back.
- File requests: Extend (1 hour, 1 day or 7 days from now) and Clone (a new
  request with the same settings).
- File requests: allowed file types (checked by the page and by Aktar), a
  message from the sender (up to 500 characters, shown as Message in
  Library) and a Notify URL that gets a post when files arrive: ntfy, Slack
  and Discord get a message, any other address gets JSON.

### Changed

- Library > Trash rows say when each file goes for good.

## [0.25.0] - 2026-11-30

### Added

- Copy Text from Screen: select an area (the panel's More menu, or a
  shortcut) and its text is copied, read on this Mac with Vision. The
  notification says how many lines, never the text (docs/text-from-screen.md).
- Before Upload script per destination: runs on a copy of each file before
  it's uploaded, can change it, rename it (first line it prints) or stop the
  upload (any exit but 0, with its last error line as the reason)
  (docs/destination-automation.md, "Before upload").
- Other S3-Compatible has a Service list: Wasabi, Hetzner, Tigris, Storj,
  IDrive e2, Scaleway, OVHcloud, Akamai (Linode), Vultr, Yandex, Filebase,
  Synology C2 and Bunny Storage fill in their endpoint, region, addressing
  and public URL, with notes where public buckets or lifecycle rules aren't
  available (docs/s3-providers.md). Lists show the service's name.
- Image Processing can convert photos to JPEG (HEIC photos become JPEGs
  every app opens; transparency goes onto white) or PNG.
- Read QR Code: select an area of the screen (the panel's More menu, or a
  shortcut in Settings > Shortcuts) and Aktar shows what its QR codes say,
  read on this Mac with Vision. A web link offers Open Link and Copy;
  anything else, or several codes, Copy. Links are never opened on their
  own, and nothing is uploaded (docs/qr-from-screen.md).
- Link to copy, per destination: the short or page link as before, always
  the share page's link, or always the file's own link, without a short
  link. Holding Shift while dropping, pasting or choosing files copies
  another link once; Settings > General picks which (docs/copied-link.md).
- Delete after 3, 60, 90, 180 and 365 days, next to 1, 7, 14 and 30. A
  bucket set up by an earlier version keeps its four durations working, and
  Check Again under Auto-Delete adds the rest. A duration the bucket has no
  rule for is never used: the local API and Shortcuts say so instead.

## [0.24.0] - 2026-11-28

### Added

- SFTP destinations: upload to a folder on any SSH server with SFTP
  (OpenSSH on a VPS, Hetzner Storage Box, Synology, rclone) with a Server,
  Folder, user name and a password or a private key (ed25519, RSA or
  ECDSA, in OpenSSH or PEM format, encrypted keys with their passphrase).
  "Choose Key File..." reads the key into the Keychain; the file isn't kept.
  Links come from the Public Base URL. Files are written as a hidden part
  file and renamed into place once complete, so a link never serves half a
  file. One connection per server is reused and closed after a minute idle.
- The server's host key is trusted on first use and saved with the
  destination; Test Connection shows its SHA-256 fingerprint. A server that
  shows another key is refused before signing in, and Test Connection shows
  the old and new fingerprints so the new key can be trusted by saving.
- Share to Another Device sends SFTP destinations (with the host key) as
  transfer format 2; the local API reports `kind: "sftp"`.
- Import from ShareX brings SFTP accounts along as SFTP destinations and the
  ownCloud / Nextcloud uploader as a WebDAV destination. FTP and FTPS
  accounts are listed as not imported.
- The bucket browser and history show previews of WebDAV and SFTP files
  whose public link doesn't load, by downloading them through the
  destination (25 MB for images, PDFs and text, 200 MB for video and audio).

### Changed

- Moving or renaming a file on an SFTP destination renames it on the server
  instead of copying it through the Mac.
- The local API answers 409 "This destination can't delete uploads after a
  while" for `expires` on a WebDAV or SFTP destination, instead of asking to
  set up auto-delete, which those can't have.

## [0.23.0] - 2026-11-26

### Added

- WebDAV destinations: upload to any WebDAV folder (Nextcloud, ownCloud,
  Synology, Hetzner Storage Box, Apache, nginx, rclone) with a Server URL,
  user name and password; links come from the Public Base URL as for S3.
  Test Connection checks sign-in, upload and the public link. Files of any
  size go up in one streamed request. Temporary links, Delete after and
  Request Files stay S3-only and are hidden for WebDAV destinations.
- Share to Another Device sends WebDAV destinations as transfer format 2,
  which older versions turn down; S3 destinations keep format 1.
- The local API reports each destination's `kind`.

### Changed

- Storage goes through one backend layer (docs/storage-backends.md); S3
  behaves exactly as before.

## [0.22.1] - 2026-11-26

### Fixed

- A destination saved by a newer version (a kind of storage this one doesn't
  know, say) no longer makes every destination disappear: it's kept as it is
  and written back on save. A destination setting this version doesn't know
  reads as off.
- A destinations.json that can't be read at all is copied to
  destinations.unreadable.json before a new one is saved over it.

## [0.22.0] - 2026-11-25

### Added

- Capture with the screenshot tool you like (Settings > General > Capture
  tool), so what goes up is the annotated image: CleanShot X, Shottr and
  macshot open their editor and Aktar uploads what you copy there or save to
  their folder (it waits up to 10 minutes; Stop Waiting in the panel), and
  Flameshot uploads what you accept (it starts through a small helper you
  install once from Settings). macOS's own tool stays the default.
  Undo puts back the clipboard from before the capture, and a watched folder
  on the same folder doesn't upload the image a second time

## [0.21.1] - 2026-11-16

### Fixed

- Request Files no longer stops at the CORS error when the rule is already
  on the bucket: with a key that can't change bucket settings (an R2 "Object
  Read & Write" token, for one), Aktar now asks the way a browser would and
  carries on if uploads are allowed
- The CORS error says why Aktar couldn't add the rule itself and where to
  add it (for R2, the path in the Cloudflare dashboard)
- Encrypted links: big files (over 200 MB) are decrypted straight into the
  file you save in Chrome and Edge, instead of being held in memory; in other
  browsers the decrypted file is kept in smaller pieces
- Share pages no longer make browsers ask for a favicon that isn't there

## [0.21.0] - 2026-11-10

### Added

- Share pages: turn on Share Page for a destination and every upload also
  gets a small page next to it in your bucket, with a preview, a download
  button and the date it expires. Its link is the one copied, and Slack,
  Discord, iMessage and X show a card for it. Text and code files show up
  highlighted, with Copy Text and Wrap. Nothing is hosted anywhere but your
  own bucket, and the page goes when the file does
- Galleries: several files dropped, pasted or shared at once (or a folder
  uploaded with its structure) get one page and one link, with Download all
  as a ZIP
- Encrypted links: a destination can encrypt files on your Mac before they
  go up, with the key in the link or a password you're asked for each time.
  The link opens a page that decrypts the file in the browser; your storage
  provider only ever sees noise, and the key never reaches a link shortener.
  Replace File keeps the link working
- Request Files (in the panel's More menu and in the Library): a link where
  anyone can send you files, straight into your bucket, for an hour, a day
  or a week, with a title, a note and limits on how many and how big. What
  arrives goes through the destination's usual upload (naming, Delete
  after, thumbnails, short links) and shows up in history. The Library's
  Requests list has Check Now, Close Now, Copy Link and the QR code
- Import from ShareX in Settings > Destinations: pick ShareX's
  UploadersConfig.json or a .sxb backup, and its Amazon S3 and Backblaze B2
  uploaders become destinations (path template included), its URL
  shorteners can be added to them, and each new destination is tested right
  away. Keys ShareX encrypted for Windows are typed in once

### Changed

- "Copy as" Custom has a {file} variable: with a share page, {url} is the
  page and {file} the file itself. Markdown and HTML keep embedding images,
  videos and audio from the file
- Share to Another Device and Import from Another Device carry the Share
  Page and Encryption settings

## [0.20.0] - 2026-11-02

### Added

- Capture: a shortcut (or Capture in the panel) opens macOS's screenshot
  tool; select an area, or press Space to pick a window, and the screenshot
  is uploaded and its link copied. "Use for", image processing and the path
  template apply as for any image. Aktar asks for Screen Recording the first
  time
- The link is copied right away: as soon as Aktar knows where a file goes,
  before its bytes are sent, so even a large video doesn't keep you waiting.
  The link works once the upload is done; a notification says so when it
  takes a while. Turn it off in Settings > General > Uploads
- Uploads made offline wait for the connection instead of failing, and go on
  by themselves when it's back (Retry and Cancel in the panel). An upload
  whose link was copied is kept until it's done, so it goes on after Aktar
  quits or the Mac restarts, to the same link
- Upload and paste: "Upload clipboard and paste the link" and "Capture,
  upload and paste the link" paste the link where you're typing, in GitHub,
  Slack, Linear or anywhere else. Needs Accessibility (Device Control and
  Data Access on macOS 27), which Aktar asks for; without it the link is
  copied
- Undo: for 10 seconds after an upload (in the panel, with a shortcut, and
  from the upload's notification), Undo deletes the file and its short link
  and puts back what was on the clipboard. An upload still going is stopped
- Text and links on the clipboard upload too: text as a .txt, .md or .json
  file, and a copied link's file is downloaded and uploaded to your bucket
  (web pages are refused). The local API's `upload-clipboard`, the Upload
  Clipboard shortcut action and aktar://upload-clipboard take them as well

### Changed

- Text files that are UTF-8 are uploaded with `charset=utf-8`, so browsers
  show accented and Turkish letters correctly

### Fixed

- Keyboard shortcuts can be recorded again on macOS 26 and 27: clicking a
  shortcut field and pressing keys did nothing (KeyboardShortcuts 3.1.0)
- Capture and Upload and Paste explain a missing permission every time, so
  a shortcut never seems to do nothing when macOS doesn't ask itself

## [0.19.0] - 2026-10-26

### Security

- Updated the Swift packages Aktar is built on to their latest versions:
  Sparkle 2.10.1, Soto 7.17.0, SwiftNIO 2.104.0, swift-crypto 5.0.3 and
  their dependencies

### Added

- The Aktar plugin for Obsidian can pair with Aktar in one click, the way
  the Raycast extension does (`aktar://connect?callback=obsidian://aktar-connect`).
  Aktar asks first, and hands its local API token only to the app that
  opens obsidian:// links when that's Obsidian itself, signed by its
  developer.

## [0.18.1] - 2026-10-14

### Fixed

- On MinIO, a bucket folder with a few hundred files or more couldn't be
  listed (the error said "limit"), which also broke bucket-wide search and
  clearing thumbnail folders. Aktar now asks for listings uncompressed
- On MinIO, an interrupted upload of a large file couldn't be resumed, and
  every retry of the same file failed until the unfinished upload was a
  week old. Resuming works now, and an unfinished upload whose parts can't
  be read starts over instead of failing

## [0.18.0] - 2026-10-08

### Security

- When another app asks Aktar to upload files through the Services menu
  ("Upload with Aktar") or the Share menu, Aktar now asks first, naming the
  files and the destination they'd go to. Uploads you start from Finder
  aren't asked about
- Connecting Raycast only hands over the local API token when the app that
  opens Raycast links is Raycast itself, signed by Raycast. Otherwise
  nothing is shared and Aktar says why
- Importing a destination from another device now shows where its files and
  links go before anything is saved: the storage and link hosts, the
  short link service, each webhook and script, its "Use for" rules and its
  output template. Webhooks and scripts come in turned off, and "Use for"
  rules and the template are left out, unless you keep them there. When
  updating a destination you already have, its own webhooks, scripts and
  "Use for" rules stay as they were unless you keep the imported ones
- The local API answers `GET /v1/hello` without the token, with a proof
  that only Aktar (which knows the token) can make, so Raycast and the CLI
  can check they're talking to Aktar before sending the token
- The local API refuses request bodies larger than 5 TB or larger than the
  free disk space (keeping 2 GB free), and more than 32 connections at once
- Files handed over by a Shortcuts action can no longer be written outside
  Aktar's temporary folder, whatever their name
- A watched folder's file is only uploaded, moved to Trash or moved to
  "Uploaded" while it's still the same file Aktar checked: a file or link
  swapped in at its path is left alone (and an upload of it is tried again
  later). An "Uploaded" that is a link to another folder is never used
- XSLT stylesheets (.xsl, .xslt), .shtml pages and web archives (.mht,
  .mhtml) are uploaded with "Content-Disposition: attachment" like HTML, so
  opening their link downloads them instead of running them on your
  bucket's domain
- Thumbnails of bucket files are made from a download with a safe file
  name, whatever the file's key

## [0.17.0] - 2026-10-07

### Added

- Clean URLs: `{short}` in a path template becomes a random 7-character
  code (0-9, A-Z, a-z, from the system's secure random generator), for
  links like `files.example.com/A7kdP2x.png`. It never replaces a file:
  on Amazon S3 and Cloudflare R2 the upload is only written if the key is
  new (`If-None-Match: *`, also when completing a multipart upload), on
  other providers the key is checked first; a taken key gets a whole new
  code, and after 5 tries the upload fails with nothing overwritten.
  New destinations use `{year}/{month}/{short}.{ext}`; saved ones keep
  their path. Set Up Cloudflare R2 uses `{short}.{ext}` with a domain of
  your own and the new default with r2.dev (docs/short-links.md)
- A presets menu next to the destination's path: Clean URL (Recommended),
  Short with Date and Original File Name
- A destination whose links use a domain of your own and whose path has
  no `{short}` suggests Clean URLs in its form, with an example on that
  domain; the note can be dismissed for each destination
- Short links with your own shortener: a destination's new Short Links
  section picks Shlink, YOURLS, Kutt, Dub, Short.io or a custom HTTP
  request, with its address, domain and API key (kept in the Keychain),
  a Test button, "Only shorten links longer than" and "Also shorten
  temporary links" (for shorteners that can expire links; the short link
  expires with the temporary link). After an upload the short link is
  what's copied (URL, Markdown, HTML, and `{url}`, `{shortUrl}` and
  `{longUrl}` in a custom template) and what the QR code shows; an
  expiring upload's short link expires with it. If it can't be created
  the original link is copied and a notification offers Retry. http://
  addresses need "Allow insecure HTTP". Hosted shorteners are marked as
  seeing every link and click (docs/short-links.md)
- History shows an upload's short link with its clicks and last click,
  and offers Copy Short Link, Copy Original Link, Create Short Link and
  Delete Short Link; earlier short links are listed with their status
- Deleting a file deletes its short links too; one that can't be deleted
  is marked "may still exist" and you're told. Renaming or moving a file
  in the bucket view points its short link at the new path when the
  shortener can (and keeps the old file if that fails); otherwise it
  warns first. A reused duplicate reuses its short link, and Replace File
  keeps it
- Import ShareX Configuration (.sxcu) in the Short Links section reads a
  ShareX custom URL shortener into a custom HTTP request. It first shows
  where your token will be sent (host, method, endpoint, and which
  headers or parameters carry it); secrets found in the file are moved to
  the Keychain. Configurations that use regular expressions, `{response}`,
  file fields, `{select}`, `{prompt}` or other ShareX syntax are refused
  with the reason, and http:// needs "Allow insecure HTTP"
- Testing a custom HTTP shortener with a delete request deletes the test
  link again, and says whether that worked. A custom delete request can
  use DELETE, GET or POST
- Local API: uploads have `shortUrl` (null without one) and their formats
  use it; `short=1` or `short=0` on an upload overrides the destination
  for that upload; `GET` and `POST /v1/uploads/{id}/short-link` read
  (with clicks) or create an upload's short link; moving an object
  reports `shortLinkStatus`
- Webhooks and scripts after an upload get `upload.shortUrl` (null
  without one), also for watched folders
- Share to Another Device carries the destination's short link settings
  and token

### Fixed

- A Short.io delete that answers 200 with `"success": false` counts as a
  failed cleanup ("may still exist") instead of a deleted link
- Remove from History also removes that upload's short link records from
  Aktar (the short links themselves are left alone)
- Deleting an object through the local API cleans up its uploads' short
  links, like the bucket view does

## [0.16.0] - 2026-10-06

### Added

- Set Up Cloudflare R2: opens Cloudflare's token page with the permissions
  filled in, and with the pasted token creates the bucket (or uses an
  existing one), turns on public links (the r2.dev address or a domain on
  the Cloudflare account), saves the destination with keys made from the
  token, and tests it. The token itself isn't stored. It's the main button
  in Settings > Destinations when there's no destination yet
  (docs/cloudflare-setup.md)

## [0.15.0] - 2026-10-05

### Added

- Nine more languages: Traditional Chinese, Korean, Italian, Dutch, Polish,
  Russian, Ukrainian, Indonesian and Vietnamese

## [0.14.0] - 2026-10-05

### Added

- Use For on each destination: pick file types (Images, Videos, Audio,
  Documents, Archives) and extensions, and files of those types go there
  when an upload doesn't name a destination (the clipboard shortcut, the
  menu bar, Finder, the Share menu, Shortcuts, the local API). An extension
  wins over a type; a tie goes to the default destination. Files of one drop
  that go to different destinations are still copied together, in order.
  The drop area lists where files go
- A keyboard shortcut for each destination that uploads the clipboard
  there, whatever Use For says
- Replace File… in History and the bucket view (and the local API): a new
  file is written at the same key, so its link keeps working. Metadata
  removal and resizing apply, a format conversion doesn't. History keeps
  the entry with a Replaced date, an expiring file starts its days again,
  and the thumbnail is made again
- Replacing Files on each destination: a short cache time (one minute) for
  everything uploaded there, and an optional Cloudflare zone ID and API
  token that clear a replaced file from Cloudflare's cache right away, also
  when a watched folder keeps a link by writing over its upload
- After Upload on each destination: the same webhooks and scripts as a
  watched folder's Automation, run after each upload made by hand and each
  replace, with `"event": "upload.replaced"` for a replace
- Shortcuts actions: Upload File, Upload Clipboard, Replace File and Get
  Recent Uploads, which return links, with destinations and uploads to pick
  from. Uploads without a destination follow Use For
- Local API: `POST /v1/uploads/{id}/replace` and
  `PUT /v1/destinations/{id}/objects?key=`, and an upload without
  `destinationId` follows Use For. Destinations report `useFor`,
  `shortCache`, `hasCloudflarePurge` and their hook count
- Share to Another Device carries Use For, the short cache setting, the
  Cloudflare zone and token, and the hooks

## [0.13.0] - 2026-10-05

### Added

- Thumbnails for videos, PDFs, RAW photos, Office and iWork documents, fonts
  and more, made with Quick Look the way Finder makes them, in History, the
  menu bar and the bucket view. Files already in a bucket get one when
  they're shown (up to 25 MB), and a file's details show its thumbnail when
  there's no other preview
- A Thumbnails setting for each destination: Off (nothing is made or
  downloaded), On This Mac (the default) or In the Bucket, which also saves
  them to a folder of your choice in the bucket so your other devices can
  show them. A thumbnail in the bucket is deleted, renamed, moved and expires
  together with its file, and its folder is hidden in the bucket view.
  Leaving that mode asks whether to delete the thumbnails already there.
  Shared with Share to Another Device
- Videos and audio files play right in a file's details in History and the
  bucket view, streamed from the bucket (private buckets too) without
  downloading them first. Nothing loads until you click Play
- Local API: `GET /v1/uploads/{id}/thumbnail` and
  `GET /v1/destinations/{id}/thumbnail?key=` return a file's thumbnail as
  a PNG (`px` sets its size, `generate=0` only returns one that's at hand),
  for the Raycast extension's icons and previews
- Settings > General shows how much space thumbnails take on this Mac, with
  Clear to remove them all (they're made again when shown)

### Fixed

- A screenshot pasted from the clipboard gets a thumbnail in History again

### Changed

- Thumbnails are kept next to the history instead of in Caches, so macOS or
  a cleaner app emptying caches no longer leaves rows with only an icon
- Thumbnails are sharper (512 pixels instead of 320) yet take about a tenth
  of the space, as WebP instead of PNG

## [0.12.1] - 2026-10-04

### Fixed

- "Reuse links for duplicate files" no longer hands out a link that now
  serves a different file. With a path like `{filename}.{ext}`, a file
  uploaded under a name another file has since taken is uploaded again,
  and so is one whose file in the bucket changed size or was written
  after it was uploaded
- A file uploaded while the Library showed History (or was closed) now
  shows up when you go back to the bucket. Before, the bucket kept showing
  the listing from before the upload until you clicked Refresh
- Changing a destination's settings while its bucket was open in the
  Library no longer leaves the bucket looking empty, and an error from
  listing it again is shown instead of an empty list
- A large upload that's picked up where it stopped no longer keeps its old
  name in the bucket after you rename the file or change the destination's
  path. It starts over under the new name, and the unfinished upload is
  removed from the bucket
- An aktar://watch/pause link or local API call with a huge number of
  minutes no longer crashes Aktar. Pauses are capped at one year, and a
  link with minutes that aren't a positive whole number is ignored
- A destination whose Public Base URL isn't a valid web address no longer
  crashes Aktar. Settings now says what's wrong and won't save it, a
  transfer link carrying one is turned away, and uploads to a destination
  saved with one stop with a clear error
- A path without {uuid}, {random}, {md5} or {sha256} (such as a watched
  folder's default) no longer replaces a file that already has that name
  in the bucket: the new one is numbered ("name 2.png"). A watched folder
  set to replace its upload when a file changes still replaces it, so the
  link stays
- Deleting an older history entry whose name was uploaded again later no
  longer deletes the newer file. Only the history entry goes, and the
  confirmation says so
- Expiring uploads are only deleted by Aktar while the bucket really has
  the auto-delete rules. The rules are read on each check; if they're
  gone, auto-delete is turned off for that destination and nothing is
  deleted
- Images copied from the clipboard and items shared from the Share menu
  get their own temporary folders, so two copied within the same second
  no longer overwrite each other. Clipboard images are deleted once the
  upload is done or cancelled, and Aktar's temporary folders are emptied
  at launch
- Copying a web link no longer makes "Upload from Clipboard" try to upload
  the link as a file. An image copied along with it is uploaded instead
- Text, code, Markdown and PDF previews skip files over 25 MB instead of
  downloading them whole, and nothing they download is cached on disk

### Security

- Images over 100 megapixels are no longer converted, compressed, resized,
  previewed or given a thumbnail, so a small file claiming huge dimensions
  can't use up all memory. They go up as they are, still without the
  metadata the destination removes; if that can't be done without
  decoding the image, the upload stops with an error instead
- HTML, SVG, XML and JavaScript files are uploaded with
  "Content-Disposition: attachment", so opening their link downloads them
  instead of running them on your bucket's domain. An SVG in an <img> tag
  still shows
- "Remove location" and "Remove all" now also cover WebP, AVIF and GIF
  images, a PNG's text chunks (under "Remove all"), and .mov, .mp4 and
  .m4v videos, which are copied without re-encoding and without their
  location (or all metadata). This also applies inside folder ZIPs. A file
  that can't be cleaned isn't uploaded
- aktar://upload-clipboard and aktar://watch/pause links now ask before
  uploading the clipboard or pausing watched folders, since any web page
  can open them
- Transfer links expire an hour after they're made. Copy Transfer Link and
  the local API token are marked as concealed for clipboard managers, and
  closing the transfer window clears the copied link from the clipboard
- Watched folder webhooks must use https:// (plain http:// only for this
  Mac or the local network) and don't follow redirects to another host
- HTML and Markdown output escape the file name, so a crafted name can't
  add markup to what you paste
- Names typed in the bucket browser (new folders, rename or move), and
  folder names, prefixes and move targets sent to the local API, can't
  contain "." or ".." segments, empty folder names, control characters or
  a leading "/" (a lone "/" still means the bucket's top level). {filename}
  in a path drops slashes and control characters
- Every storage request that doesn't carry file data (listing, deleting,
  copying, lifecycle rules, starting and finishing large uploads) now
  gives up after 60 seconds instead of possibly waiting forever

## [0.12.0] - 2026-10-03

### Added

- Share to Another Device (a destination's menu in Settings >
  Destinations): shows the destination, keys included, as a QR code for
  Aktar on another device, with a transfer code to type there. The keys
  are encrypted with that code, which is never in the QR code or the
  link, so Copy Transfer Link can be sent on its own. The window closes
  itself after 10 minutes, and every opening makes a new code
- Import from Another Device (Settings > Destinations and the Welcome
  window): scan the QR code with the Mac's camera or paste the link and
  type the transfer code, which formats itself as XXXX-XXXX-XXXX. The
  destination is saved right away, then Test Connection runs by itself
  and its result is shown, with Edit to change anything. A destination
  that's already here can be updated or added as a copy. aktar://import
  links open it with the link filled in

## [0.11.1] - 2026-10-03

### Fixed

- Deleting the files of a large batch that was waiting for "Upload" or
  "Skip" in a watched folder now withdraws the question. Before, the
  question stayed until Aktar restarted, and the folder held every new
  file back behind it instead of uploading it. "Upload" and "Skip" also
  leave out files that were deleted in the meantime

## [0.11.0] - 2026-10-02

### Added

- Watched Folders (Settings > Watched Folders): files that land in a
  folder you pick are uploaded on their own, once they're completely
  written. Each folder has its own destination, path, link and "Delete
  after", which files count (all, images, videos, screenshots only, or
  your own patterns, with sizes and subfolders), what happens when a file
  changes (ignore it, upload it again, or replace the upload so the link
  stays), and what happens to the original afterwards (keep it, move it
  to the Trash or an "Uploaded" subfolder, or tag it "Aktar" in Finder).
  Partial downloads, temporary and hidden files are never uploaded, a
  renamed file isn't uploaded twice, and files that arrived while Aktar
  wasn't running are picked up when it starts
- When a file is deleted from a watched folder, its upload can be
  deleted from the bucket too (off by default, for folders that keep
  their files). It waits a few seconds in case the file comes back and
  never deletes an upload something else still uses. "Ask before
  deleting" (on by default) asks first every time, in the menu bar and in
  a notification whose Delete from Bucket and Keep Uploaded Files buttons
  work without opening Aktar; with it off, Aktar still asks when many
  files disappear at once
- Upload Screenshots Automatically: watches the folder macOS saves
  screenshots to and copies each screenshot's link as soon as it's up
- More than 50 new files at once wait for Upload or Skip, in the menu bar
  and in Settings, so a folder dropped in by mistake isn't shared
- Pause watching for an hour, until tomorrow or until you resume it, from
  the menu bar or Settings, and on battery power or Low Data Mode and
  metered networks if you like. Files that arrive meanwhile wait in their
  folder
- Automation for each watched folder: call a webhook or run a script from
  Aktar's scripts folder after every upload, with the link, the key and
  the file
- "Watch Folder with Aktar" in Finder's right-click menu for folders
- {folder} and {subpath} in Object Path: the watched folder's name and the
  subfolders a file is in
- Uploads from watched folders say where they came from in the menu bar
  and the Library, which can show only those
- The local API can list, pause and resume watched folders
  (/v1/watched-folders), and aktar://watch, aktar://watch/pause and
  aktar://watch/resume do the same from a link

### Fixed

- "Show notification after upload" in Settings > General is respected

## [0.10.0] - 2026-10-01

### Added

- Show QR Code for an upload, in the Library (right-click, the detail
  view's link and its menu) and in the menu bar's recent uploads. It shows
  the link copying would give (a fresh temporary link when the
  destination uses them), crisp at any size, with Copy Image and Save
  Image. Copy Temporary Link can show one as a QR code too
- Reuse links for duplicate files (Settings > General, on by default): a
  file that's already in the same destination, expiring the same way, is
  not uploaded again; its existing link is copied instead. Uploads to an
  exact place (the bucket browser, the local API's prefix=), folders and
  ZIPs are always uploaded. The local API's upload reply says whether the
  link was reused
- {md5} and {sha256} in a destination's Object Path, the hash of the
  uploaded file's contents
- Rename before upload: hold Option while dropping, pasting or choosing
  files in the menu bar to name each one first, or give "Rename and
  upload clipboard" its own shortcut in Settings > General. The name
  replaces {filename} and is what history shows
- Image Processing in each destination: convert photos to WebP or AVIF,
  recompress them (Light, Medium or Strong) and shrink them to a longest
  side of 3840 to 1024 px. Orientation is applied, the color profile is
  kept and Image metadata still decides what else stays. Applies to
  JPEG, PNG, HEIC, WebP, TIFF and BMP; GIFs, SVGs and files inside ZIPs
  are left alone. Off by default

### Changed

- Big files go up as multipart uploads, up to four parts at a time, so
  there's no 5 GB limit anymore and files are never read into memory
  whole. Every upload shows real progress, and a dropped connection or a
  busy provider is retried on its own
- A failed big upload continues where it stopped on Retry, and uploading
  the same file again (even after quitting Aktar) resumes it, saying
  "Resuming upload". Unfinished uploads older than 7 days are cleaned up
- Uploads in progress can be cancelled from the menu bar and the Library,
  which also frees what was already sent to the bucket

## [0.9.1] - 2026-09-30

### Added

- 5 minute and 15 minute temporary links, in the menu bar's Link choice,
  a destination's Upload Defaults and Copy Temporary Link. For credentials
  and other confidential files, the link stops working minutes after it's
  sent, and Delete Remote File removes the file once it has arrived

## [0.9.0] - 2026-09-30

### Added

- Folder uploads: drop a folder on the menu bar, send it from Finder's
  Services or Share menu, or copy it and use the shortcut. A new Folders
  choice in each destination's Upload Defaults uploads it as one ZIP (the
  default, one link to share) or file by file with its subfolders, under a
  new folder in the bucket, copying all the links at once when it's done.
  Hidden files such as .env, .git and .DS_Store are left out either way,
  and photos lose their metadata as Image metadata says, inside a ZIP too
- Dropping a folder into the bucket browser uploads it with its structure
  into the current folder

## [0.8.0] - 2026-09-30

### Added

- Image metadata in each destination's Upload Defaults: photos lose their
  GPS location before they're uploaded (the default), lose all metadata
  (camera, lens, date, location), or are uploaded as they are. Orientation
  and color profile are kept, the image isn't recompressed where the
  format allows it, and files without anything to remove are uploaded
  untouched. If the metadata can't be removed, the upload stops instead of
  sharing the location. Covers JPEG, HEIC, PNG and TIFF, from every way of
  uploading, including the Finder service, the Share menu and the local API

### Fixed

- Editing a destination could open an empty form, as if adding a new one.
  The form now always opens with the destination you clicked, and the key
  fields say "Unchanged" when the saved keys are kept

## [0.7.0] - 2026-09-30

### Added

- "Upload with Aktar" in Finder: right-click files and choose it under
  Services to upload them to the selected destination, with its copy
  format, Link and Delete after. Folders are skipped
- The same service can get a keyboard shortcut in System Settings >
  Keyboard > Keyboard Shortcuts > Services, which then uploads whatever is
  selected in Finder
- Aktar in the Share menu of Finder, Photos, Safari and other apps. macOS
  keeps new Share menu extensions off until you turn them on

## [0.6.0] - 2026-09-30

### Added

- A "Link" choice next to "Delete after" in the menu bar and in each
  destination's Upload Defaults: copy the public URL, or a temporary link
  valid for 1 hour, 24 hours or 7 days. Temporary links work for private
  buckets, so a profile like "Temporary: 24 hours, delete after 1 day" or
  "Private team bucket: 7 days" needs no trip to the provider's dashboard
- Copy Temporary Link for uploads in the menu bar's recent list and in the
  Library, to share a file again with a fresh link

## [0.5.3] - 2026-09-30

### Added

- Upload profiles: each destination keeps its own "Copy as" (URL, Markdown,
  HTML or custom) and "Delete after", set in the destination's Upload
  Defaults. Pick "Builds", "Logs" or "Screenshots" in the menu bar and
  uploads go to that bucket and path with its settings
- Duplicate in a destination's menu in Settings, to start another profile
  on the same bucket with the same keys

### Changed

- The menu bar's "Delete after" choice is saved for the selected
  destination instead of for all of them

### Fixed

- The Settings > Output choice is kept between launches

## [0.5.2] - 2026-09-30

### Changed

- Test Connection shows each step on its own line: whether the upload
  worked and whether the test file's public link opens, with the HTTP status
  when it doesn't (for example 403)
- When the public link fails, the result says what to do: allow public
  reads on the bucket (on R2, turn on the r2.dev URL or connect a custom
  domain), check the Public Base URL, or keep the bucket private and share
  with Copy Temporary Link in the Library

### Fixed

- A bucket that accepts uploads but doesn't serve them no longer gets a test
  result that starts with "Connection successful"
- The public link check retries with GET when a server doesn't answer HEAD

## [0.5.1] - 2026-09-30

### Fixed

- The hourly expiry cleanup only deletes a file itself while the bucket has
  Aktar's rules, the file is still there and it wasn't uploaded again since;
  otherwise it just clears the history entry. Removing the rules keeps
  already uploaded files for good, in history too
- Aktar no longer rewrites a bucket's lifecycle rules when it can't fully
  read the existing ones, so the bucket's other rules can't be lost, and it
  reads the rules back after setting them up
- Files moved or uploaded into a `tmp/{N}d/` folder only count as expiring
  while the bucket has Aktar's rules
- A rules check in the destination form no longer carries over to another
  bucket, endpoint or region entered after it
- Setting up the rules asks first when `tmp/{N}d/` folders already hold
  files, since the bucket would start deleting those too
- The manual setup help names the rule IDs Aktar recognizes

## [0.5.0] - 2026-09-30

### Added

- Expiring uploads: a "Delete after" choice (1, 7, 14 or 30 days) next to the
  destination picker in the menu bar. Expiring files go under `tmp/{N}d/` and
  the bucket deletes them itself through lifecycle rules, so they're removed
  on schedule even when Aktar isn't running. The choice becomes available
  once the destination's bucket has Aktar's rules, which Aktar sets up from
  the same menu or the destination's settings (keeping the bucket's other
  rules). If the key can't manage lifecycle rules, Aktar says which rules to
  add in the provider's dashboard
- Auto-delete can be turned off per destination, keeping or removing the
  bucket's rules
- History, the Library and upload notifications show when an expiring file
  will be deleted
- The local API takes `expires=` (days) on uploads and returns `expiresAt`

## [0.4.1] - 2026-09-28

### Changed

- What's New in Settings > About opens the release notes on getaktar.com in
  the app's language, and the update window links to them too

### Fixed

- "Set as Default" in Settings > Destinations now shows the new default right
  away. The default did change, but Settings kept showing the old one; saved
  settings with this mismatch are corrected on launch

## [0.4.0] - 2026-09-28

### Added

- Bucket browser in the Library window: browse each destination's bucket
  folder by folder (including files not uploaded with Aktar), search the whole
  bucket, preview files, copy links or temporary links that also work for private buckets, upload
  into a folder, create folders, rename or move files, and delete them
- Raycast integration: an opt-in local API (Settings > Integrations, off by
  default, 127.0.0.1 only, token-protected) that the Aktar Raycast extension
  uses to upload files and the clipboard, search history, and browse buckets.
  Pair it from Raycast with "Connect to Aktar", which Aktar asks you to approve
- `aktar://` links: `aktar://upload-clipboard` (only while Aktar is already
  running, so opening a link can't upload the clipboard by launching it),
  `aktar://library`, and `aktar://settings`

### Fixed

- Retrying a failed upload, or uploads queued for different destinations at
  the same time, now go to the destination they were started for instead of
  the current default
- A new upload's row in the Library no longer shows up clipped to half its
  height
- Thumbnails keep the image's aspect ratio (and orientation) instead of being
  squashed into a square, and are sharper on Retina displays

## [0.3.0] - 2026-09-27

### Added

- Localization in Turkish, German, French, Spanish, Brazilian Portuguese,
  Japanese, and Simplified Chinese, matching the languages of getaktar.com.
  The app follows the macOS system language by default; pick a different one
  in Settings > General > Language
- About tab in Settings with version info and links to the website, source
  code, changelog, issue tracker, and developer; the About Aktar panel now
  shows the same links
- Automatic updates via Sparkle: Aktar checks GitHub for new versions and can
  download and install them for you (Settings > General > Updates). This is
  the first version with an updater, so it has to be installed manually once

### Fixed

- App icon now follows the macOS icon shape instead of appearing as a black
  square inside a grey plate

## [0.2.0] - 2026-09-27

### Added

- User-customizable global keyboard shortcut (default ⌃⇧⌘U) to paste & upload
  the clipboard from anywhere, without opening the menu bar panel

## [0.1.0] - 2026-09-26

### Added

- Menu bar upload: drag & drop, clipboard paste, or file picker
- Bring-your-own S3-compatible storage (Amazon S3, Cloudflare R2, Backblaze B2,
  DigitalOcean Spaces, MinIO, or any other S3-compatible endpoint)
- Multiple destinations, switchable per upload
- Upload history with search, thumbnails, and previews (images, PDFs, text,
  Markdown)
- Copy link as URL, Markdown, HTML, or a custom template
- Delete remote files from the history view
- Launch at login
