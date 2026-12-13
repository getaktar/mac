# Checks before and after sharing, image tools, Finder, widgets, screenshot album

Planned 2026-12-10 (Ofis group 3 of the December release plan, release 1:
Mac 0.30.0, desktop 0.24.0, mobile 1.19.0). Mert decided on 2026-12-10 to
leave out the AI items for now, so AKT-128 (background removal, needs a
segmentation model) is not in this file. AKT-112 (the editor on phones) is
already in mobile 1.18.0 (capture-editor.md "Mobile"). AKT-15 is a text
Mert posts himself.

| Part | Mac | Windows | Linux | iOS | Android |
|---|---|---|---|---|---|
| 1. Sensitive info in PDFs, text and ZIPs (AKT-145) | yes | yes | yes | yes | yes |
| 2. Link health (AKT-146) | yes | yes | yes | yes | yes |
| 3. Bucket check (AKT-147) | yes | yes | yes | yes | yes |
| 4. Combine, split, border, shadow (AKT-129) | yes | yes | yes | yes | yes |
| 5. Finder badges and copy menu (AKT-119) | yes | no | no | n/a | n/a |
| 6. Widgets (AKT-107) | yes | yes (Store build, desktop 0.24.0) | no | yes | yes |
| 7. Screenshot album upload (AKT-111) | n/a | n/a | n/a | yes | yes |

### Shared vectors (format)

Three JSON files, each with a `notes` string that states its rules and a
`rule` string in every section; every platform runs all of them.

- `docs/sensitive-files-vectors.json` (part 1): `limits`;
  `secretEntryNames.match` / `noMatch` (ZIP entry paths, matched on the
  last path component, lowercased); `textRule.cases` (`hex` bytes and
  whether they count as text); `pdfMetadata.cases` (document info
  `fields` and the expected `findings`); `fixtures` (a file under
  `docs/fixtures/`, its `type`, page or entry count, the expected
  `findings` in order, `leaveOut` for **Leave Out These Files**, and the
  Mac's English sentence). Findings are `{entry, byName}`, `{entry,
  kinds}`, `{page, kinds}` or `{metadata, kinds, value}`. The fixtures are
  made by `scripts/make-sensitive-fixtures.py` (deterministic, tiny); a
  new kind `author-name` joins the kinds of `sensitive-info-vectors.json`.
- `docs/bucket-check-vectors.json` (part 3): `responses` (status and S3
  error code to read / none / unknown with a reason), then one section per
  check (`publicListing`, `publicWrite` with policy JSON, `cors` with XML,
  `lifecycleMultipart` and `lifecycleExpiry` with lifecycle XML,
  `versioning`, `r2dev`, `egress`, `encryption`, `objectLock`), each with
  `cases` giving the input and the expected `level` (`ok`, `info`,
  `warning`, `problem`, `unknown`, or `absent` when the check isn't listed)
  and `action`; `apiShape` is the local API / MCP answer.
- `docs/link-health-vectors.json` (part 2): `request.fallbackCases` (HEAD
  status to the ranged GET), `status.cases` (status code or error kind,
  `consecutive` runs, expected `state` and certificate `reason`),
  `expiring.cases`, `shortLinks.cases` (redirect status and Location
  against the target), `selection.cases` (which uploads are checked, with
  a fixed `now`) and `notification.cases` (previous and current states to
  the number of newly broken links).

## 1. Sensitive info in PDFs, text and ZIPs (AKT-145)

Extends "Sensitive info" in capture-editor.md (same patterns, same
`sensitive-info-vectors.json`, same setting, same sheet) to more files:

- **PDF** (up to 50 MB, first 200 pages): the text layer (Mac/iOS PDFKit
  `PDFDocument.string`; Windows/Linux the shared Rust `pdf-extract`;
  Android `PdfRenderer.Page.getTextContents()` on API 35+, older Android
  skips PDFs) and the document info (Author, Creator, Producer, Title,
  Subject, Keywords, XMP `dc:creator`) reported as "author name" when it
  isn't empty. Scanned pages without text aren't OCR'd.
- **Text**: every UTF-8 file up to 1 MB whatever its extension (today:
  `text/*`, JSON, YAML, `.env`), when its first 8 KB have no NUL byte and
  decode as UTF-8; also `.log`, `.csv`, `.ini`, `.toml`, `.conf`, `.pem`,
  `.key`, source code.
- **ZIP** (the ZIPs Aktar makes from a folder and ZIP files uploaded as
  they are, up to 500 MB, at most 2,000 entries read): entry names that are
  secrets by themselves (`.env*`, `id_rsa`, `id_ed25519`, `*.pem`, `*.p12`,
  `*.pfx`, `*.key`, `.npmrc`, `.netrc`, `.git-credentials`,
  `credentials.json`, `*.kdbx`) and the text of entries that are text
  files (rule above, 1 MB each, 10 MB in all). Nested ZIPs aren't opened.
- The sheet says where: "report.pdf has 1 API key on page 3", "build.zip
  has .env and 2 API keys in config/app.yml". PDFs and ZIPs have no Blur:
  **Upload As Is**, **Cancel**, and for a ZIP Aktar made from a folder
  **Leave Out These Files** (rebuilds it without the flagged entries).
  Text keeps **Mask and Upload**.
- Unattended uploads (watched folders, local API) don't wait, as today: a
  notification says what was found.
- Shared test vectors: `docs/sensitive-files-vectors.json` (entry names
  that match and don't, and small PDF/ZIP fixtures in `docs/fixtures/`).

## 2. Link health (AKT-146)

Shared links that stopped working are found before the person you sent
them to finds them.

- **What**: uploads of the last 90 days that are still in history and not
  deleted, newest first, at most 300 per run. Each link (the copied one:
  public URL, short link, share page) gets one `HEAD` (falling back to a
  ranged `GET` of 1 byte when HEAD isn't allowed), 10 s timeout, 4 at a
  time, no cookies, redirects followed up to 5.
- **When**: once a day while the app runs (Mac/desktop), and when the
  phone app comes to the front if the last run is over a day old. Off
  with **Settings > General > Check shared links daily** (on by default).
  **Check Links Now** in the Library.
- **Result per link**: OK; Not found (404/410); Forbidden (403: bucket
  made private, or a presigned link that expired: expired temporary links
  aren't checked, they're expected to stop); Server error (5xx, 3 runs in
  a row before it counts); Certificate (TLS error, with the reason: expired,
  wrong name, untrusted); Short link broken (the shortener answers but
  doesn't redirect to the file); Expiring (the domain's certificate ends
  within 14 days).
- **Where it shows**: a **Broken Links** filter in the Library (with the
  reason and Re-upload / Copy New Link / Remove from History), a red mark
  on the row, and one notification per run when something new broke
  ("2 shared links stopped working"). Nothing is sent anywhere but the
  links themselves.
- Uploads whose destination is a local folder or an SFTP/FTP server
  without a public URL are skipped.

## 3. Bucket check (AKT-147)

**Check Bucket** in a destination's settings (S3-compatible destinations),
also offered once after Test Connection succeeds on a new destination.
Every check uses the destination's own keys plus one anonymous request;
results are a list with OK / Warning / Problem and a one-line fix:

- **Public listing**: an anonymous `GET /<bucket>?list-type=2` that
  returns a listing means anyone can list every file. Problem (fix: the
  provider's setting, with the R2 / B2 / S3 path).
- **Public write**: never tested by writing; flagged when a bucket policy
  readable with `GetBucketPolicy` allows `s3:PutObject` to `*`. Problem.
- **CORS**: `AllowedOrigins: *` together with `PUT` or `DELETE` is a
  Warning (file requests need PUT only for their own prefix; Aktar's own
  rule is the narrow one from share-pages.md).
- **Lifecycle**: no rule to abort incomplete multipart uploads (they cost
  storage forever) is a Warning with **Add Rule** (`AbortIncompleteMultipartUpload`
  after 7 days, Aktar-named, other rules kept); missing Aktar expiry rules
  when "Delete after" is used is a Problem with **Set Up Rules** (the
  existing flow).
- **Versioning**: on without a rule that expires noncurrent versions is a
  Warning (deleted and replaced files keep costing).
- **r2.dev**: a public URL on `*.r2.dev` is a Warning: it's rate limited
  and meant for testing (fix: a custom domain, with the Set Up Cloudflare
  R2 flow).
- **Egress**: Amazon S3 without a CDN in front is a note with the price
  per GB from s3-providers.json.
- **Default encryption / object lock**: informational only.
- A check the keys aren't allowed to make (403) shows as "Couldn't check:
  the key can't read <thing>", never as a problem.
- Local API `GET /v1/destinations/{id}/check` and MCP `check_bucket` (read).

## 4. Combine, split, border, shadow (AKT-129)

In the editor (capture-editor.md), for any image:

- **Border**: width 1 to 40 px, color, inside or outside, corner radius
  shared with the backdrop's. **Shadow** without a backdrop: offset,
  blur, opacity (today's shadow only exists inside a backdrop).
- **Split**: **Image > Split** into a grid (rows x columns, up to 10 x 10)
  or along guides you drag; the parts are uploaded as one gallery (or
  saved as files), named `<name> 1-1.png`...
- **Combine**: select 2 to 20 images (Recent Captures, the Library, or
  files dropped on the editor) and **Combine**: side by side, stacked or
  a grid, with a gap and a background color, aligned top / center /
  bottom; the result opens in the editor as a new capture whose layers
  are the images (each can be moved).
- Mobile: Border and Shadow in the editor; Combine from a multiple
  selection in the upload screen and the Library; Split in the editor's
  menu.

## 5. Finder badges and copy menu (AKT-119, Mac)

A Finder Sync extension (`AktarFinderSync`, sandboxed, App Group shared
with the app):

- **Badges**: files in watched folders and files uploaded from anywhere
  in the user's home that are still in history get a small badge
  (uploaded) or a clock (uploading / waiting in the outbox). The app
  writes a compact index (path, state) to the App Group container; the
  extension observes the watched folders and the folders of recent
  uploads (Finder Sync needs `directoryURLs`; at most 500 folders, the
  most recent ones).
- **Right click** on such a file: **Copy Link**, **Copy Temporary Link**
  (1 hour / 24 hours / 7 days; the Mac also has 5 and 15 minutes, as in
  its Library), **Copy Short Link**, **Show in Aktar**.
  On any other file: **Upload with Aktar** (the existing service).
- Off by default until the user enables the extension in System
  Settings; Settings > General shows its state with a button to open it.

## 6. Widgets (AKT-107)

Three widgets, the same on every platform that has them:

- **Recent uploads** (small: the last one with its thumbnail; medium:
  the last 4; large: the last 8): tap a row to copy its link (iOS 17 /
  macOS 14 interactive widgets with an App Intent; Android a broadcast),
  tap the thumbnail to open it in Aktar.
- **Quick upload** (small): buttons for Paste and Upload, Capture (Mac),
  Record Screen, Choose File (phones).
- **Storage** (small/medium): files and bytes this month per destination
  with the estimated cost from Statistics.
- Data comes from a small JSON snapshot the app writes to the shared
  container on every change (thumbnails as 128 px PNGs), never from the
  network in the widget.
- Mac and iOS: WidgetKit (one extension each, App Group). Android: a
  Glance-free RemoteViews `AppWidgetProvider` in a config plugin of the
  Expo app. Windows: a Widgets Board provider (Adaptive Cards) in the
  MSIX (Store) build only, as the provider needs package identity; the
  exe build has none. Linux: none.

## 7. Screenshot album upload (AKT-111, phones)

**Settings > General > Upload New Screenshots** (off by default), with a
destination and "Ask first / Upload right away":

- Only the system's screenshots (iOS `PHAssetCollectionSubtype
  .smartAlbumScreenshots`; Android `MediaStore` images whose relative
  path is the Screenshots folder), only those taken after it was turned
  on.
- iOS: checked when the app comes to the front and in a background app
  refresh task (`BGAppRefreshTask`, as often as iOS allows: it can't be
  instant). Android: a `ContentObserver` while the app runs and a
  WorkManager job (15 min minimum) otherwise.
- Ask first: a notification "New screenshot: Upload?" with Upload; Upload
  right away: the usual upload notification with the link (the link is
  copied only when the app is in front).
- Photo permission: iOS limited access isn't enough (screenshots album
  needs full access); the setting says so.

## Order of work

1. Mac and desktop: part 1, 3, 2, 4, then 5 (Mac) and 6.
2. Mobile: part 1, 3, 2, 7, 4, 6.
3. CLI/MCP: `check_bucket`, `aktar check <destination>`.
4. Site: feature notes in the 0.30.0 post.

## Tests

- Shared vectors for part 1 (entry names, PDF metadata, ZIP fixtures) run
  on every platform; link health result mapping (status codes, TLS
  errors, short link redirects) and bucket check rules (policy JSON, CORS,
  lifecycle XML) as pure functions with vectors in
  `docs/bucket-check-vectors.json`.
- Device QA as for groups 1 and 2: the M2, aktar-win, the Linux VM, the
  iOS simulator and the Android emulator, against moto (which supports
  policies, CORS, lifecycle and versioning).

## Desktop implementation (Group 3) (2026-12-10, Windows and Linux, parts 1 to 4 and 6)

Where the code is (`windows/`), and where it differs from the parts above.
The shared vectors are copied into `windows/docs/` (with `docs/fixtures/`)
and each test file has a `the_copy_matches_the_mac_repo` test.

### Part 1: sensitive info in PDFs, text and ZIPs

- `src-tauri/src/sensitive/files.rs`: the limits of
  `sensitive-files-vectors.json`, secret file names, the text rule, ZIP
  entries (`zip` crate), folders, PDF text and document info. PDFs are
  read with `pdf-extract` 0.12 (MIT) on `lopdf` 0.42 (MIT): no new
  license kinds. An encrypted PDF is tried with the empty password; a
  PDF the library panics on is caught (`catch_unwind`) and counts as
  unreadable (no findings, the upload goes on, as with any file Aktar
  can't read). Document info findings are listed before page findings.
- Any file up to 1 MB that passes the text rule is checked as text,
  whatever its extension (the old extension list is gone).
- Folders: the check runs on the folder before it's zipped, over the
  same files the ZIP will hold (`folder_upload::files`: hidden files and
  the folder's skip rules apply), at most 2,000 files, entry names
  `<folder>/<relative path>`. **Leave Out These Files** makes the ZIP
  without them (`folder_upload::zip_without`); a ZIP picked as a file
  has no Leave Out (it's uploaded as it is or not at all).
- The prompt (`SensitivePrompt.tsx`) has no Mask for files, only
  Upload Anyway / Leave Out These Files / Cancel, with the line "Check
  the file before you share it: Aktar can't hide what's inside a PDF or
  a ZIP."

### Part 2: link health

- `src-tauri/src/link_health.rs`: the rules of `link-health-vectors.json`
  as pure functions, the runs, and the states in `link-health.json` next
  to the history (the local app data folder), with the last run's time.
  The first run is 2 minutes after launch, then the check is every hour
  whether a day has passed. 4 at a time (a semaphore over a `JoinSet`),
  reqwest with rustls: 10 s, up to 5 redirects, no cookie store,
  User-Agent "Aktar link check".
- The link checked: the share page's URL when the upload has an open
  page, else the public URL; with an active short link, the short link is
  asked first (GET, no redirects) and must redirect to its target URL.
  Skipped besides the vectors' rules: destinations that copy temporary
  links, uploads whose Delete after time has passed, closed pages, local
  folder destinations, and uploads whose destination isn't on this
  device (History Sync).
- TLS: the kind comes from rustls' `CertificateError` (expired or not
  yet valid, not valid for the name, unknown issuer / bad signature /
  revoked / bad encoding / wrong purpose = untrusted, anything else
  other). The certificate's end date is read from the leaf certificate
  reqwest hands over (`tls_info`), with a small DER reader.
- Offline: the Mac skips a run when the system says there's no network.
  The desktop has no such signal per request, so a run in which every
  link failed with a timeout, DNS or connection error changes nothing.
- UI: **Broken Links** in the Library's sidebar (with a count), a red
  mark on a broken row (orange for a certificate that ends soon), the
  reason first in the row's menu, then **Re-upload...** (Replace File at
  the same key), **Copy New Link** (the temporary link submenu, where
  the destination can make them) and **Remove from History**. **Check
  Links Now** with "Checking 3 of 40..." in the Broken Links list.
  **Settings > General > Shared links > Check shared links daily**.
- Not in the local API (the Mac has no route for it either).

### Part 3: bucket check

- `src-tauri/src/bucket_check.rs`: the rules of `bucket-check-vectors.json`
  and the same strings as the Mac's `BucketCheck.swift`; the requests in
  `storage.rs` (`bucket_get`, `anonymous_listing`, `add_abort_rule`,
  signed by the same raw SigV4 path as the lifecycle rules). The
  endpoint host given to the egress rule keeps a non-default port.
- **Check Bucket** runs with the form's config and keys, so it works
  before a new destination is saved; offered once per form after the
  first Test Connection that reached the bucket. **Set Up Rules** is the
  form's own Set Up (with its question about folders that already hold
  files).
- Local API `GET /v1/destinations/{id}/check`: the vectors' `apiShape`;
  404 for an unknown destination, 400 `{"error": "not-s3"}` for another
  kind, 409 when the keys can't be read. Read-only tokens may call it.

### Part 4: combine, split, border, shadow

- The document format (the same as the Mac's `CaptureDocument.swift`):
  optional top-level `border` `{ width, color, position, cornerRadius }`
  (width 1 to 40, anything but "outside" is inside, `cornerRadius` 0 to
  40 and only used without a backdrop) and `shadow` `{ offsetX, offsetY,
  blur, opacity }` (only drawn without a backdrop); an outside border
  grows the canvas by twice its width, a shadow by its blur minus/plus
  its offset on each side. Item type `image` (id letter `i`) is a box
  with `src` = `layers/<name>` (letters, digits, `-`, `_`, `.`, at most 64
  characters), the layer files kept next to the capture. Missing fields
  read as the Mac reads them. Rust: `captures/document.rs`; TypeScript:
  `src/lib/captureDocument.ts` and `captureRender.ts`.
- Combine (`captures/combine.rs`, `CombineDialog.tsx`): the same layout
  as `CombineLayout.swift` (gap between and around the images, at most
  400; grid columns ceil(sqrt(n)); the longest side at most 16,384 px,
  everything scaled by one factor past it). From Recent Captures
  (**Combine...** in the panel's header), the Library (**Combine...** on
  2 to 20 selected image uploads, not SVG or encrypted; an upload whose
  capture isn't on this PC is downloaded through its destination, up to
  100 MB each) and images dropped on the editor (the editor's own capture
  comes first, saved first when it has changes). The result is a new
  capture whose base image is the background and whose image items are
  the combined images.
- Split (**Split** in the editor's toolbar): the guides start as an even
  grid from the Rows and Columns menus (up to 10 x 10) and can be
  dragged; Escape or Done leaves it. **Upload Parts** queues the parts as
  one upload batch, which becomes a gallery where the destination makes
  share pages (separate uploads elsewhere); **Save Parts...** asks for a
  folder and never overwrites ("name 1-2 (2).png").

### Part 6: widgets

- Windows widgets (2026-12-11, AKT-152, desktop 0.24.0, MSIX/Store build
  only). The Widgets Board provider is an out-of-process COM server in
  the same `aktar.exe`, started by Windows with `--widget-provider`
  (like the Explorer menu's `--explorer-command`), and it exits 15 s
  after the board lets go of it. No .NET and no second exe.
- `src-tauri/src/widgets/bindings.rs` is generated with windows-bindgen
  0.65.0 from `Microsoft.Windows.Widgets.winmd` in the
  Microsoft.WindowsAppSDK.Widgets 2.7.2 NuGet package (the `windows`
  crate doesn't include these APIs). The MSIX declares a framework
  dependency on `Microsoft.WindowsAppRuntime.2` (MinVersion 2.5.1.0),
  which provides `Microsoft.Windows.Widgets.dll`; the Store installs it
  with the app. The exe and Linux builds have no widgets.
- Same three widgets as the Mac: **Recent Uploads** (small 1, medium 4,
  large 8 rows; a row copies the link in the provider and shows
  "Copied" for 2 s, the thumbnail opens `aktar://widget/show?id=` which
  selects the upload in the Library, even when Aktar wasn't running),
  **Quick Upload** (small; Paste and Upload, Capture, Record Screen open
  `aktar://widget/<paste|capture|record>?token=`), **Storage** (small 2,
  medium 4 rows; files and bytes this month per destination with the
  estimated cost from Statistics' prices on the right, each medium row on
  its own tile). Adaptive Cards 1.5 templates
  with user content only in the data.
- The app writes `snapshot.json` (version 1, the Mac's fields plus the
  widget strings in the app's language and the token) and 96 px PNG
  thumbnails to the package's `LocalState\widgets` on every history,
  library, destination, settings or thumbnail change (2 s debounce,
  skipped when nothing changed), then asks the board to redraw. The
  provider only reads that folder, no network. Token: 32 hex chars,
  kept across launches, compared in constant time.
- Picker names and descriptions come from `Strings\<lang>\Resources.resw`
  generated by `scripts/pack_msix.ps1` for all 17 languages (the Mac
  catalog's widget strings); the picker screenshots in
  `packaging/msix/Widgets` are 300x304 crops of the real widgets on an
  English board at 100% scale, with transparent rounded corners and QA
  sample data: `<name>.png` dark (also the default), `<name>Light.png`
  light, wired through the manifest's DarkMode and LightMode.
- Device QA on aktar-win (Windows 11, signed test MSIX under a separate
  QA identity, moto test bucket): all three widgets added from the
  picker and rendered with real data in every size; row copy, "Copied",
  thumbnail to Library (running and cold start), Paste and Upload (image
  uploaded, both widgets updated), Capture (snipping bar, snip
  uploaded), Record Screen (Aktar's area picker opened, recording not
  finished), wrong token ignored. Linux: none, as planned.

## Mac implementation (Group 3) (2026-12-10, parts 1 to 6)

Where the code is (`mac/`), and where it differs from the parts above.
The shared vectors (`docs/sensitive-files-vectors.json`,
`docs/bucket-check-vectors.json`, `docs/link-health-vectors.json`) and
the fixtures in `docs/fixtures/` (made by
`scripts/make-sensitive-fixtures.py`, deterministic) are bundled into the
unit tests as they are.

### Part 1: sensitive info in PDFs, text and ZIPs

- `Capture/Sensitive/SensitiveFiles.swift`: the limits, which check a
  file gets (`Target`: image, text, pdf, zip, folder), secret file names,
  the text rule, PDF text per page (PDFKit) and metadata (the document
  attributes and the XMP `dc:creator` read through CGPDFDocument), a
  small ZIP reader (central directory, Zip64, deflate through the
  Compression framework; `ZipArchiveReader`, as `ZipReader` is ShareX
  import's), folders, and the one-sentence summary. `SensitiveCheck`
  uses it for files; its sheet for a PDF, ZIP or folder has the file's
  icon and **Leave Out These Files** (folders only), **Upload As Is**,
  **Cancel**.
- Deviations: `.env.example`, `.env.sample`, `.env.template` and
  `.env.dist` aren't secret names (they're meant to be shared; in the
  vectors). A new finding kind, `author-name`. Entries flagged by name
  aren't text-scanned too, and nested archives aren't opened. The check's
  time limit is 10 s instead of 3 s when the batch has a PDF, ZIP or
  folder. Folder checks run for both ZIP and keep-structure uploads
  (`.env` is already skipped there as a hidden file); Leave Out passes
  `leftOutPaths` to `FolderUpload.zip` / `files(in:)`.

### Part 2: link health

- `Library/LinkHealth.swift` (pure rules of `link-health-vectors.json`)
  and `Library/LinkHealthMonitor.swift` (runs, states in Application
  Support/Aktar/LinkHealth.json, hourly timer and a run 2 minutes after
  launch when a day has passed, 4 at a time, ephemeral URLSession without
  cookies, 10 s, up to 5 redirects, the leaf certificate's end date).
- An `unreachable` state for DNS, connection and timeout failures was
  added to the vectors (not broken until three runs in a row, like
  5xx). Destinations that copy temporary links and uploads past their
  Delete after time are skipped.
- UI: Library > **Broken Links** with a count, a red mark (orange for a
  certificate that ends within 14 days), **Re-upload...** (Replace File),
  **Copy New Link** (the temporary link menu), **Remove from History**,
  **Check Links Now**; Settings > General > **Shared links**. A
  notification for links that broke in a run.

### Part 3: bucket check

- `Storage/BucketCheck.swift`: the rules, the localized results and
  `BucketCheckRunner` (parallel signed GETs through
  `S3Provider.bucketGET`, an unsigned listing through
  `anonymousListing()`, Add Rule through `addAbortMultipartRule()`, which
  merges with the existing lifecycle rules). `UI/Settings/BucketCheckView.swift`.
- Check Bucket is next to Test Connection in the form of an S3
  destination and offered once after the first good Test Connection of a
  new one. **Set Up Rules** runs the form's own Set Up; its question
  about folders that already hold files appears after the sheet closes.
- Local API `GET /v1/destinations/{id}/check`: the vectors' `apiShape`.
  Another kind answers 400 `{"error": "<sentence>", "code": "not-s3"}`
  (the desktop answers `{"error": "not-s3"}`; the CLI accepts both).

### Part 4: combine, split, border, shadow

- `Capture/Editor/CaptureDocument.swift`: `border` (`CaptureBorder`) and
  `shadow` (`CaptureShadow`) at the top level, item kind `image` (id
  letter `i`, a box with `src`, `isLayerSource`), and the canvas: an
  outside border grows the content by twice its width, a shadow without
  a backdrop adds its margins (blur minus/plus offset, at least 0). The
  values of the desktop's tests are in `BorderCombineTests`.
- `CaptureRenderer`: `renderFrame` (border and/or shadow without a
  backdrop, on a transparent canvas) and the border inside a backdrop;
  `image` items drawn from the capture's `layers/` folder
  (`CapturesFolder.layers`), passed to the editor, the export and the
  sensitive check.
- Editor: the backdrop panel (toolbar button "Backdrop, border and
  shadow") has **Border** (width 1 to 40, color, Inside/Outside, corner
  radius when there's no backdrop) and **Shadow** (offset X/Y, blur,
  opacity; with a backdrop it says the backdrop has its own). An
  **Image** menu in the toolbar: **Split...** and **Combine with
  Images...**; image files dropped on the canvas open Combine with the
  editor's image first.
- `Capture/Editor/CombineLayout.swift` (the same layout and parts as the
  desktop's `combine.rs`) and `CombineSplit.swift` (the windows).
  Combine from Recent Captures (**Combine Captures...** in its menu, none
  ticked), the Library (**Combine N Images...** on 2 to 20 selected
  image uploads, not SVG or encrypted; an upload without its capture on
  this Mac is downloaded through its link, up to 100 MB) and the editor.
  The result is a new capture whose original is the background and whose
  images are `image` items in `layers/i<n>.png`, opened in the editor.
  Split: rows and columns up to 10 x 10 as an even grid, then the lines
  can be dragged; **Upload as Gallery** (one group through
  `UploadManager.uploadGallery`, a gallery where the destination makes
  share pages) or **Save to Folder...** (never overwrites:
  "name 1-2 (2).png").

### Part 5: Finder badges and menu

- New target `AktarFinderSync` (`Sources/AktarFinderSync`, bundle id
  `com.getaktar.mac.findersync`, sandboxed, hardened runtime) and the
  App Group `Y86FU5TSPQ.com.getaktar.mac` in the app and both
  extensions. The app had no App Group before; a team-prefixed group
  needs no provisioning profile for a Developer ID build.
- `Sources/Shared/FinderIndex.swift` (compiled into the app, the
  extensions and the tests): the index (path, state uploaded/pending,
  record id, link, short link, whether temporary links can be made) and
  the folders to watch (watched folders first, then the folders of the
  newest entries, at most 500). The app writes it
  (`Integration/FinderIndexWriter.swift`) a second after a change (new
  record, history saved, a job's state, watched folders) and posts a
  distributed notification; the extension reloads.
- Records don't keep the file they came from, so the writer keeps record
  id to path in Application Support/Aktar/FinderPaths.json, only for
  files in the user's home outside containers (not Aktar's temporary
  copies, so a capture or a clipboard upload has no badge).
- The menu: **Copy Link** and **Copy Short Link** are copied by the
  extension from the index; **Copy Temporary Link** (5 and 15 minutes,
  1 hour, 1 day, 7 days, the Library's durations) and **Show in Aktar** are asked of the app with a distributed
  notification whose object is `action|id|seconds` (a sandboxed sender
  can't attach userInfo); the app acts only while Finder is in front.
  **Upload with Aktar** on other files calls the existing service with
  `NSPerformService`, as the Share extension does.
- Settings > General > **Finder** shows whether the extension is on, with
  Turn On... / Manage... (`FIFinderSyncController.showExtensionManagementInterface`).

### Part 6: widgets

- New target `AktarWidgets` (`Sources/AktarWidgets`, bundle id
  `com.getaktar.mac.widgets`), WidgetKit, macOS 14. Three widgets:
  **Recent Uploads** (small: the last one; medium: 4 thumbnails in a
  row, clicking one copies its link; large: 8; clicking a row runs
  `CopyUploadLinkIntent` in the widget, which copies the link from the
  snapshot; in small and large the thumbnail opens it in the Library
  through `aktar://widget/show?id=`), **Quick Upload** (Paste and Upload,
  Capture, Record Screen) and **Storage** (small/medium: files and bytes
  uploaded this month per destination with the estimated monthly cost).
- `Sources/Shared/WidgetSnapshot.swift` and
  `Integration/WidgetSnapshotWriter.swift`: the snapshot JSON and 128 px
  PNG thumbnails (`WidgetThumbnails/<id>.png`, made from the Library's
  thumbnails) in the App Group, written 2 s after history is saved, then
  `WidgetCenter.reloadAllTimelines()`.
- Quick Upload's buttons open `aktar://widget/<paste|capture|record>?token=`;
  the token is random, kept in the snapshot (only the app and its
  extensions can read the container), so a web page can't start an
  upload or a recording through the link.
- The cost is per destination (each its own account), not grouped by
  account as Statistics does, so the widget doesn't read the Keychain.

### Device QA on the M2 (2026-12-10, Developer ID QA build from dist/qa3)

Installed as `~/AktarQA/Aktar.app` (the Group 2 build kept as
`Aktar.app.g2`); Screen Recording, camera and Input Monitoring grants
carried over. Against moto on port 9000 (bucket `aktar-test`).

- App Group: both extensions and the app reach
  `~/Library/Group Containers/Y86FU5TSPQ.com.getaktar.mac` with the
  Developer ID signature and no provisioning profile; no prompt appeared.
  `FinderIndex.json` and `WidgetSnapshot.json` (8 recent uploads with
  thumbnails) were written at launch.
- Part 1: a clipboard upload of `pdf-key-page3.pdf` asked "has 1 API key
  on page 3"; `zip-env.zip` asked "has .env." (Upload As Is / Cancel); a
  folder with `sub/id_ed25519` asked with Leave Out These Files, and the
  uploaded ZIP held only `proj/index.js` (the key and its `.pub` left out,
  `.env` already skipped as a hidden file). The `.pub` counts as "1 email
  address" because of its `user@host` comment.
- Part 2: the daily check ran at launch and marked 43 links (moto on 9000
  answers 403 to anonymous reads, so they really don't work); Library >
  Broken Links lists them with Check Links Now, the row menu starts with
  "Forbidden", Re-upload, Copy New Link, Remove from History.
- Part 3: `aktar check` (the CLI built from this round's tree) printed 7 checks and
  exited 1 for the public listing problem; `--json` the same; a WebDAV
  destination got the not-s3 sentence. In the form, Check Bucket showed
  the sheet and Add Rule turned "Unfinished uploads" OK. `aktar gif` made
  a GIF of a recording in 7 s and refused a GIF upload.
- Part 4: Combine 2 Images from the Library's multi-select menu opened
  the window (side by side, centered, background) and then the editor;
  Border (8 px outside) and Shadow rendered into the copied PNG (60 px of
  transparent margin with a soft shadow, border pixels opaque); Split...
  showed the 2 x 2 guides and part names.
- Part 5: turning the extension on (Settings > General > Finder > Turn
  On... opens the File Providers sheet on this macOS; switched on with
  `pluginkit -e use`) changed the row to On / Manage...; an uploaded file
  in `~/AktarQA/g3` got the green Uploaded badge; Finder's menu had Copy
  Link (copied the share page link), Copy Temporary Link > Valid for 1
  Hour / 1 Day / 7 Days (a presigned link with X-Amz-Expires=3600) and
  Show in Aktar (opened the Library on that upload).
- Part 6: `aktar://widget/capture?token=<token>` started a capture;
  a wrong token did nothing. Adding a widget to the desktop wasn't tried
  (needs the user).
- Group 2 leftovers: Edit Again on a recording opened the trim editor;
  cutting a range (0:11 to 0:09), undo, redo, Mute and 2x gave 0:04;
  Save and Replace kept the link (`lam6cq7.mp4`, now 4.6 s, no audio
  track) and reopening showed the cut, 2x and mute again. Settings >
  Recording Tools cards render.

Bugs found and fixed:

- Split's Upload as Gallery uploaded 3 of 4 parts: all parts were written
  into one temporary folder, and the first finished upload removed that
  folder (`TempFiles.removeIfOwned` removes the file's folder). Each part
  now has its own folder.
- A file whose content was already uploaded reused the earlier link but
  got no Finder badge: the reused path now records the file too
  (`UploadRepository.onRecorded` from `finishReused`).
- Check Bucket was disabled when editing a saved S3 destination until
  both keys were typed again; it now uses the saved keys (it already
  could, through `formCredentials()`).

A second QA build (dist/qa4) with these fixes: Split uploaded all 4
parts as one gallery, and re-uploading `badge.txt` (same content, link
reused) put it in the Finder index. The Check Bucket button change was
built but not clicked on the device again.

## Mobile implementation (Group 3) (2026-12-10, iOS and Android, parts 1 to 4, 6 and 7)

Where the code is (`mobile/`), and where it differs from the parts above.
The shared vectors are copied as they are
(`src/lib/capture/sensitive-files-vectors.json`,
`src/lib/bucket/bucket-check-vectors.json`,
`src/lib/library/link-health-vectors.json`) and run by
`pnpm verify-logic`, with the Mac's values for the canvas, Combine's
layout and the bucket check's wording. New words are in
`src/i18n/checks-strings.ts` (17 languages).

### Part 1: sensitive info in PDFs, text and ZIPs

- `src/lib/capture/sensitiveFiles.ts` (pure: limits, secret names, the
  text rule, a ZIP central directory reader with Zip64, PDF metadata from
  the raw bytes, the summary) and `fileCheck.ts` (reads the files through
  FileHandle windows; ZIP entries inflated with fflate).
- PDF text: a new local module `modules/aktar-pdf-text` (PDFKit on iOS,
  `android.graphics.pdf.PdfRenderer` text on Android 15 (API 35) and
  later; older Android checks only the metadata and the file name).
- Same deviations as the Mac: the `.env.example` family isn't secret,
  `author-name` is a finding, entries flagged by name aren't scanned too,
  nested archives aren't opened, 10 s instead of 3 s when the batch has
  a PDF, ZIP or folder.
- PDF metadata (Author, XMP `dc:creator`) is read from the first and last
  1 MB of the file on both platforms (Android has no metadata API); on
  iOS PDFKit's document attributes are merged over it.
- Folders: **Leave Out These Files** passes `leaveOut` (paths inside the
  folder) to the ZIP and keep-structure uploads. A folder's hidden files
  (`.env` too) are never copied on phones, so they're neither checked
  nor uploaded. Upload Right Away (the share sheet's) skips the check, as
  it did for images.

### Part 2: link health

- `src/lib/library/linkHealth.ts` (pure rules, the Mac's `unreachable`
  state included), `linkHealthService.ts` (runs, states kept in the
  settings store under `linkHealth`), and a new local module
  `modules/aktar-link-check`: HEAD (GET with a range when HEAD isn't
  allowed), no cookies, 10 s, redirects followed by hand up to 5, the
  failure kind (timeout, dns, offline, connection, tls) and the leaf
  certificate's end date (iOS: parsed from the DER; Android:
  `X509Certificate.notAfter`). Short links are checked with a GET that
  follows no redirect, then their target.
- Phones have no hourly timer: a run starts 30 s after launch and 5 s
  after the app comes back to the front, when the last run is a day old.
  A run where every request failed as offline doesn't count as a run.
  Links copied as temporary links and uploads past Delete after are
  skipped.
- UI: Library > **Broken Links** (count in red), a red line under the
  row ("Link broken: Not found", orange when the certificate ends within
  14 days), **Check Links Now** in that list, Settings > General >
  **Check shared links daily**. Re-upload, Copy New Link and Remove from
  History are the row's existing actions (Replace File, the temporary
  link menu, Remove). One toast with **Show** when the app is in front,
  else one notification.

### Part 3: bucket check

- `src/lib/bucket/check.ts` (the rules, as `BucketCheck.swift`), `run.ts`
  (the seven requests in parallel, the Mac's sentences),
  `src/components/BucketCheckSection.tsx`; `src/lib/s3/client.ts` gained
  `bucketSubresource`, `anonymousListing` (unsigned, no redirects) and
  `addAbortMultipartRule` (merged with the rules already there).
- **Check Bucket** sits under Test Connection in the S3 destination form
  (no sheet), offered after the first good Test Connection of a new
  destination. On a saved destination it uses the saved keys while the
  connection fields are unchanged (Test Connection there needs the keys
  typed again). **Set Up Rules** runs the form's own Delete after set up.
  There's no local API on phones.

### Part 4: combine, split, border, shadow

- `border` and `shadow` in the capture document (`document.ts`), with the
  Mac's fields, defaults (8 px black outside; offset 0/12, blur 30,
  opacity 0.4), clamps, unknown position read as inside, and the canvas:
  an outside border adds twice its width, a shadow without a backdrop
  adds its margins (blur less the offset on each side). The shadow's blur
  is Core Graphics' blur, drawn with a Skia sigma of half of it. The
  renderer and the editor's Border tool (inside/outside, width, color,
  corner radius, Shadow) are in `renderer.ts` and `capture-editor.tsx`.
- Split (editor > More > Split) is an even grid only (rows and columns,
  up to 10 x 10), no draggable lines; the parts are uploaded as a group
  (`src/lib/capture/split.ts`, `arrange.ts`).
- Combine Images (`src/app/combine-images.tsx`; Upload > More, or 2 to 20
  images selected in the Library) uses the Mac's layout (side by side,
  stacked, grid; gap; alignment), scaled down to fit 8,192 px on the
  longest side (phone memory); a file Skia can't read (HEIC) is decoded
  by the system first, as the editor does; an upload without a local copy is
  downloaded through its link, up to 50 MB. The result is flattened into
  one image and opened in the editor; there's no `image` item kind on
  phones yet, so the images can't be moved afterwards.

### Part 6: widgets

- iOS: `plugins/widgets/AktarHomeWidgets.swift`, added to the existing
  widget extension by `plugins/withWidgets.js`, which also gives the app
  and the extension the App Group `group.com.getaktar.mobile` (it must be
  added to both App IDs and their profiles before the next store build).
  **Recent Uploads** (small 1, medium 4, large 8; the row copies the link
  through `CopyUploadLinkIntent` on iOS 17, the thumbnail opens it),
  **Quick Upload** (Paste, Choose File, Record Screen) and **Storage**
  (this month per destination with the estimated cost).
- Android: `RemoteViews` providers in the new local module
  `modules/aktar-widget-data` (its manifest is merged into the app, so no
  config plugin is needed for them), the same three widgets; a row's tap
  copies the link through a broadcast inside the app.
- The app writes `snapshot.json` and 128 px thumbnails
  (`src/lib/widgets/snapshot.ts` pure, `service.ts`) into the App Group
  (iOS) or `files/widgets` (Android) 1.5 s after a change, then reloads
  the widgets. The widgets' words come from the snapshot, in the app's
  language.
- The buttons open `aktar://widget/<open|statistics|paste|choose-file|record>`
  without a token: Paste goes through `aktar://upload-clipboard`, which
  always asks first, Choose File only opens the picker, and Record Screen
  needs the system's own consent (Android) or only opens the Upload tab
  (iOS, where a broadcast can't be started from a link).

### Part 7: screenshot album upload

- `modules/aktar-screenshots` (PhotoKit's screenshot subtype and change
  observer; MediaStore on Android, screenshots by relative path, with a
  ContentObserver), `src/lib/screenshots/model.ts` (pure: which are new,
  names) and `service.ts`. Settings > General > **Upload New
  Screenshots** (off by default; Ask first or Upload right away) and its
  destination.
- "Edit images before upload" applies to these uploads too, like any
  other image upload.
- The background check is `expo-background-task`: a BGProcessingTask on
  iOS (not BGAppRefresh), a WorkManager job of at least 15 minutes on
  Android; the system decides when it runs.
- Android needs `READ_MEDIA_IMAGES` (it was blocked before), which means
  the Play Console's photo and video permissions declaration.
