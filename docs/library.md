# Library: tags, collections, bulk actions, statistics and text search

The Library grows from a list of uploads into a place to keep them in
order: a star, a note, tags and collections per upload; actions on many
uploads at once; a Statistics view with what the storage costs; and search
that finds the text inside uploaded images. Everything is kept on the
device, in the history it already has. Nothing is hosted by Aktar.

Shared by the Mac, desktop (Windows and Linux) and mobile (iOS and Android)
apps; the Mac app is the reference. Release: Mac 0.28.0, desktop 0.22.0,
iOS/Android 1.17.0.

| Part | Mac | Desktop | iOS | Android |
|---|---|---|---|---|
| 1. Star, note, tags, collections (G2) | yes | yes | yes | yes |
| 2. Search syntax | yes | yes | yes | yes |
| 3. Bulk actions (G5) | yes | yes | yes (no ZIP to a folder, see 3) | yes |
| 4. Statistics (G3) | yes | yes | yes | yes |
| 5. Text in images (D3) | Vision | Windows.Media.Ocr / Tesseract | Vision | ML Kit |

## Phases

1. **Mac 0.28.0**, in this order (each step lands on `main` on its own):
   data model and migration, star/note/tags/collections UI, search syntax,
   bulk actions, Statistics with the price data, text index.
2. **Desktop 0.22.0**: the same, ported. `docs/s3-providers.json` is copied
   again (the Rust test compares it with the Mac's).
3. **Mobile 1.17.0**: the same, plus the new native module
   `modules/aktar-text-recognition` (iOS Vision, Android ML Kit).

Each phase can ship on its own; the site post lists the others as `"soon"`
until they do. Raycast and the CLI don't change in this release (the local
API additions are there for them later).

## Shared rules for the new data

Written so that a later history sync can carry it without a migration:

- Every new entity has a random UUID `id`, `createdAt` and `updatedAt`.
- Nothing that sync needs is deleted outright: a deleted tag, collection
  or gallery keeps its row with `deletedAt`; a removed membership keeps its
  row with `removedAt`. Tombstones older than 180 days are purged at
  launch, except while history sync is on: then they stay, because
  history-sync.md keeps tombstones for good so a device that comes back
  after months can't bring a deleted tag or membership back.
- Per-field timestamps where two devices could change the same upload
  independently: `starUpdatedAt`, `noteUpdatedAt`. A merge is last writer
  wins per field.
- Memberships are identified by `(kind, groupID, uploadID)`, never by their
  own id, so the same tag added on two devices is one membership.
- Tags and collections compare by `foldedName` (see "Folding"). Two devices
  creating "Bug" separately get two ids; sync merges them by folded name
  (keeping the older id). Nothing in v1 depends on that.
- Times are stored in the platform's existing unit for `createdAt` (Mac
  `Date`, desktop and mobile milliseconds since 1970, UTC).
- The text index (part 5) is **not** sync data; see "Privacy".

### Folding

Used for tag and collection names, search and the text index, the same on
every platform: Unicode NFKD, drop combining marks (general category Mn),
map `ı` to `i`, lowercase without a locale, then NFC, then collapse runs of
whitespace to one space and trim. "İstanbul", "istanbul" and "ISTANBUL"
fold the same; so do "Çalışma" and "calisma". A test vector file,
`docs/library-fold-vectors.json` (input, folded), is shared by all three
apps.

## 1. Star, note, tags and collections

### Star

One star per upload. Star / Unstar in the row's menu, the detail view, and
the keyboard (Mac and desktop: `S` while the list has focus and no text
field is being edited; mobile: a star button in the upload screen and the
selection bar). A starred row shows a small filled star after its name.

### Note

Free text per upload, plain text, at most 2,000 characters. Edited in the
detail view (Mac: the inspector under the link; desktop: the details pane;
mobile: the upload screen), saved when the field loses focus or after 1
second without typing. A row with a note shows a small note glyph; hovering
it (Mac/desktop) shows the first 200 characters. Notes are searched by plain
search words.

### Tags

- Any number of uploads can share a tag; an upload has at most 20 tags.
- Name: 1 to 40 characters after trimming, no control characters, no
  double quote (it ends a quoted search term). Unique by folded name. The
  name is kept as typed ("Bug Report"); search and sorting use the folded
  name.
- Optional color, one of 8 fixed colors (`red`, `orange`, `yellow`, `green`,
  `teal`, `blue`, `purple`, `gray`); none by default.
- Added in the detail view with a token field: typing filters existing tags
  (folded prefix match), Return adds the highlighted one or creates a new
  one. Shown as chips in the detail view and, up to 3 then `+N`, in the row.
- Rename (Library sidebar, the tag's menu): renaming to a name that exists
  asks "Merge "<old>" into "<existing>"?" and moves every membership.
- Delete Tag (confirm: "Delete the tag "<name>"? It's removed from <n>
  uploads. The uploads themselves stay.").
- At most 500 tags.

### Collections

- A named group of uploads, like a playlist: an upload can be in several.
- Name: 1 to 60 characters, same character rules and uniqueness as tags.
- Items are listed newest added first; no manual order in v1.
- At most 200 collections and 10,000 uploads per collection.
- Created from the sidebar (New Collection), from the bulk action "Add to
  Collection > New Collection..." (the selection goes in), or by dropping
  rows on a collection in the sidebar (Mac/desktop).
- Rename, Delete Collection (confirm: "Delete the collection "<name>"? The
  <n> uploads in it stay in your history and storage."), Share as Gallery
  (part 3, with every item selected).

### Where it shows

**Library sidebar** (Mac: the source list; desktop: the Library window's
source list; mobile: rows on the Library tab):

```
Library
  History
  Starred            (count)
  Requests
  Trash              (when a destination uses it)
  Galleries          (when there is one, part 3)
  Statistics
Collections          (+ button)
  <name>             (count)
Tags                 (collapsible, sorted by name)
  <name>             (count)
Buckets
  ...
```

Starred, a collection and a tag each open the History list filtered to
those uploads, with the same columns, menus, search and bulk actions. The
search field doesn't show the filter as text; a filter chip above the list
names it ("Tag: Bug Report", with an x that goes back to History). Searching
inside a filtered list searches within it.

Counts leave out trashed, deleted and removed uploads.

### With the rest of the app

- **Remove from History**: the upload's memberships are removed
  (tombstoned), its note and star go with the record.
- **Delete Remote File / trash**: a trashed record keeps its star, note and
  memberships (hidden, like the record) so a restore brings them back;
  Delete for Good and Empty Trash remove them. A delete without trash
  removes the record as today, and its memberships with it.
- **Expiry sweep**: same as Remove from History.
- **Replace File**: everything is kept (same record).
- **Duplicate reuse**: the reused record keeps its own tags; the new upload
  doesn't get a record, so nothing changes.
- **ShareX history import**: imported records start with nothing.
- **Destination transfer, ShareX import, settings export**: not affected;
  none of this is destination data.
- **Retry with another destination**: the record is new; nothing carried.

## 2. Search

One search field, as today. Plain words now also match notes, tag names,
collection names and the text in images (part 5). Words are ANDed, each
folded and matched as a substring. A quoted phrase (`"build failed"`)
matches as one piece.

Filters, combinable with words and each other (all ANDed):

| Term | Matches |
|---|---|
| `tag:bug`, `tag:"bug report"` | has that tag (folded, exact name) |
| `-tag:bug` | doesn't have it |
| `in:design`, `in:"Q4 launch"` | in that collection |
| `is:starred` | starred |
| `has:note` | has a note |
| `has:tag` / `-has:tag` | has any tag / has none |
| `has:text` | text was found in it (part 5) |
| `type:image` | by kind: `image`, `video`, `audio`, `pdf`, `text`, `archive`, `other` (from `mimeType`, as in Statistics) |
| `dest:r2`, `dest:"Work S3"` | destination name, folded prefix |
| `after:2026-11-01`, `before:2026-12-01` | upload date, local day, `after` inclusive, `before` exclusive |
| `-word` | doesn't contain `word` |

- An unknown `name:value` is a plain word, so `https://...` still works.
- `tag:` with an unknown tag matches nothing; the list's empty state says
  "No tag named "<x>"."
- The field suggests `tag:` / `in:` names while one is being typed
  (Mac/desktop: a completion menu; mobile: chips above the keyboard).
- Searching runs as today (in memory over the records) for everything
  except image text, which comes from the text index (part 5) and is merged
  in. A row that matched only by its image text shows the matching line
  under its name, the match in bold, cut to 80 characters around it.

The search help (a `?` button in the field on Mac/desktop, a row under the
field on mobile) lists the table above.

## 3. Bulk actions

Selecting many works as today (Mac: Command/Shift click; desktop:
`useSelection`; mobile: long press, then tap). The selection's actions
(context menu on Mac/desktop, the selection bar's "More" sheet on mobile):

| Action | Kinds | Undo |
|---|---|---|
| Copy URLs, Copy Markdown | all (as today) | - |
| Star / Unstar | all | yes |
| Add Tag..., Remove Tag | all | yes |
| Add to Collection, Remove from Collection | all | yes |
| Copy Temporary Links | S3 (`temporaryLinks`) | - |
| Download as ZIP... | all with a file to fetch | - |
| Share as Gallery... | hosted on a kind with `sharePages` | Delete Page |
| Move to Folder... | `keys` + `copy` (S3, WebDAV, SFTP) | yes |
| Delete After... | see 3.6 | yes |
| Delete Remote Files... | as today (`canDeleteRemotely`) | Trash |

### 3.0 Rules for every action

- **Eligibility first.** Before anything runs, the selection is split into
  what the action can do and what it can't, by reason. When something
  can't be done, the confirmation (or, for actions without one, a short
  sheet) says so up front: "3 of 14 can't be moved: 2 have a share page, 1
  is on a custom uploader. Move the other 11?" With nothing eligible, the
  menu item is disabled and its help text gives the main reason.
- **Up to 1,000** uploads per remote action (move, expiry, delete, ZIP,
  gallery, temporary links); more asks to select fewer.
- **Remote actions** run 4 at a time per destination, show a progress
  sheet (n of m, Cancel), and never stop on the first failure.
- **Result**: everything done: a short notice ("Moved 11 files."). Some
  failed: a result sheet listing each failed file with its reason (the
  backend's error message, shortened), plus Retry Failed and Copy Report
  (plain text, file name and reason per line). Cancel leaves the done ones
  done and lists the rest as "Not started".
- **Undo** (marked yes above): Mac uses the window's UndoManager (Command-Z)
  and also shows "Undo" in the notice for 10 seconds; desktop and mobile
  show the notice with Undo for 10 seconds. Undo of a remote action is
  itself a remote action with the same reporting. Undo only reverts what
  succeeded.
- Records in the trash, deleted remotely (`remoteDeletedAt`), or whose
  destination is gone, are never eligible for remote actions (they can
  still be tagged and starred).

### 3.1 Star, tags, collections

Local only, instant, no confirmation. Add Tag... opens the same token field
as the detail view; the tags chosen are added to every selected upload
(above the 20-tag limit for an upload: skipped for that upload, reported).
Remove Tag lists the tags present in the selection, with counts. Add to
Collection lists collections and New Collection...; Remove from Collection
shows only while a collection is the list's filter.

### 3.2 Copy Temporary Links

A submenu with the same durations as Copy Temporary Link (5 minutes to 7
days). Signs a GET for each eligible file (not its share page, which can't
be re-signed, share-pages.md "Temporary links") and copies them, one per
line, in list order. Not eligible: non-S3 kinds, encrypted uploads (the
file is noise; their link is the page). No short links.

### 3.3 Download as ZIP

Saves the selected files as one ZIP on the device:

- Mac/desktop: a save panel, default name `Aktar <yyyy-MM-dd>.zip`.
  Android: the system's Create Document picker. iOS: written to the app's
  temporary folder, then the share sheet (Save to Files, AirDrop, ...);
  deleted when the sheet closes.
- **Streamed**: each file is downloaded straight into the archive being
  written (`<name>.zip.part`, renamed when done); nothing is staged twice.
  Method STORE (no compression; most uploads are already compressed),
  UTF-8 names (general purpose bit 11), data descriptors, ZIP64 when the
  archive or a file passes 4 GB. Mac: a small writer of its own
  (`Library/ZipStreamWriter.swift`, tested against `unzip -t` and Archive
  Utility); desktop: the `zip` crate already in `Cargo.toml` (streaming to
  a `File`, `large_file(true)`); mobile: a `zipStream` function added to
  `modules/aktar-folder` (native writer on both sides).
- **Fetching**: keyed kinds through the destination's backend (works for
  private buckets); a custom uploader's file by GET of its public URL.
  Encrypted uploads are left out in v1 (reported as "Encrypted, download it
  from its page").
- **Names** in the archive: the upload's `localFilename`; repeats become
  `name (2).ext`. From the bucket browser: the key relative to the current
  folder (folders kept).
- **Limits**: 20 GB in total on Mac/desktop, 4 GB on mobile; the sum of
  `byteSize` (or listed sizes) is checked first, and so is free space
  (total plus 500 MB). Over: "That's <size>, more than the <limit> a ZIP
  can be here. Select fewer files."
- **Progress**: bytes of total, file n of m, Cancel (deletes the `.part`).
  Files are fetched one after another (one archive stream). A file that
  fails is left out, the rest continue, and the result sheet lists it; the
  ZIP is still kept when at least one file made it.

### 3.4 Share as Gallery

Makes one gallery page (share-pages.md part 2, the same frozen template,
writer and data version 1) from uploads that already exist.

- **Host**: the page is written to one destination whose kind has
  `sharePages`. All selected uploads on one such destination: that one.
  Mixed: the sheet has a "Save the page to" picker of the selection's
  destinations that can hold it, defaulting to the one with the most files.
  None can (all on custom uploaders): the action is disabled ("A gallery
  page needs a destination that can store it.").
- **Key**: `galleries/<22-char code>.gallery.html` at the host's root
  (`SharePages.encryptedKey`'s code generator), or under `tmp/{N}d/` when
  the sheet's Delete after is set (only durations whose rule is in place,
  `ExpiryRuleStore`). It isn't next to a file, because the files may be on
  several destinations.
- **Files**, in list order, as `files[]` exactly as `finishGallery` builds
  them: on a keyed destination, `link(toKey:)` (public, or presigned when
  that destination copies temporary links) and its bucket thumbnail; on a
  custom uploader, its public URL and its `thumbnailURL`. `expires` is the
  earliest of the files' expiry dates and signatures and the page's own.
- **Not eligible**: encrypted uploads (a gallery can't decrypt them),
  trashed or deleted ones, ones whose destination is gone. At most 200
  files.
- The page's link is copied (as URL; Markdown `[<first> +N](url)`), and
  the shortener shortens it when the host destination shortens links.
- **Records are not changed**: their `sharePageKey` stays their own (or
  nil). The gallery is kept as a `LibraryGallery` (data below) and listed
  under Library > Galleries: first file's thumbnail, `<first> +N`, host,
  date, expiry. Its menu: Copy Link, Open in Browser, Show QR Code, Close
  Link / Reopen Link (share-pages.md "Closing a page's link", same files
  and copy), Select Uploads (opens History with them selected), Delete
  Page... (confirm: "Delete this gallery page? Its link stops working. The
  files stay."). Deleting an upload takes its tile off the page; with no file
  left the gallery is closed, not deleted (share-pages.md, "When a file of a
  gallery is deleted"). Deleting the gallery's destination forgets it.
- From a collection: Share as Gallery selects all its items and opens the
  same sheet.

### 3.5 Move to Folder

- Sheet: a folder path field (normalized like the bucket browser's New
  Folder; empty means the root) with Browse... (the destination's folders,
  when one destination). Mixed destinations: the same path on each.
- New key: `<tmp/{N}d/ if the key had it><folder>/<file name>`, so expiry
  is kept. A taken key gets the first free `<base>-<n>.<ext>` (as trash
  restore). The move is the backend's `move`, with thumbnails moved as in
  thumbnails.md and the record updated by `objectMoved`.
- **The link changes.** The confirmation says: "Their links change. Old
  links stop working."
- **Not eligible** in v1: uploads with a share page or in a gallery made
  at upload (`sharePageKey`; the page points at the old URL), encrypted
  ones (always have a page), ones with an active short link (it would lead
  to a 404), custom uploaders, and anything in the trash.
- Undo moves each one back to its old key if that key is still free.

### 3.6 Delete After

Sets when uploads expire: Never, or one of `UploadExpiry.options`. How,
per upload:

1. **Rule mode** (the destination's bucket has the rule for that duration,
   `ExpiryRuleStore.durations`, and the upload is eligible to move by
   3.5's rules): moved into `tmp/{N}d/` (or out of it for Never) with 3.5's
   move; `objectMoved` sets `expiresAt` to now plus N days, as the bucket
   counts from the copy. The link changes; the confirmation says so.
2. **App mode** (otherwise, for keyed kinds, and for custom uploaders with
   a deletion link): the key and link stay; the record gets `expiresAt`
   = now plus N days and `expiryByApp = true`. Aktar deletes the file
   itself when it's due, while it's running on this device. The
   confirmation says: "<n> of these will be deleted by Aktar on this
   <Mac/PC/phone> when it's running, so they may stay a little longer."
3. Not possible: custom uploaders without a deletion link, trashed and
   deleted records.

Never on an app-mode upload clears `expiresAt` and `expiryByApp`.

Changes to today's sweep (`UploadManager.deleteExpired` and its desktop and
mobile twins):

- A record with `expiryByApp` is swept whatever the destination's rules
  are, with the same "uploaded again" check (`lastModified`), its page
  deleted when unused, and its thumbnails; not through the trash (like
  Delete after today). A custom uploader's record is deleted through its
  deletion link.
- `clearExpiry(destinationID:)` (rules gone) leaves `expiryByApp` records
  alone.
- The row shows "Deletes <date>" as today, with "(by Aktar)" in the help
  text for app mode.

Undo puts the old key or the old `expiresAt` back.

### 3.7 Delete Remote Files

Unchanged (trash.md), but reported with 3.0's result sheet instead of the
current one-line error.

### 3.8 In the bucket browser

The bucket browser's multi-selection (files only) gets: Copy Temporary
Links (S3), Download as ZIP..., Share as Gallery... (host is this
destination), Move to Folder... (exists as Rename or Move for one file;
for many it's 3.5's sheet; objects that are a history record's key are
updated through `objectMoved`; the share page and short link checks apply
to those), and Delete Remote Files (as today). Star, tags and collections
aren't offered (objects have no record); Delete After isn't either in v1.

## 4. Statistics

Library > Statistics. Computed on demand from the history on this device
(no cache), with a range picker: All Time (default), Last 12 Months, Last
30 Days.

### Numbers

- **Uploads**: records created in the range (not trashed), including ones
  since deleted or expired. **Uploaded**: the sum of their `byteSize`.
- **Stored now**: records not trashed, not deleted (`remoteDeletedAt` nil),
  not expired (`expiresAt` nil or in the future), not superseded by a later
  upload to the same key; the sum of their `byteSize`. Range doesn't apply.
- **Per destination**: uploads, stored now, estimated monthly cost (below).
  A destination that no longer exists is shown under its recorded name,
  greyed, without a cost.
- **By month**: bars of uploads and uploaded size per calendar month
  (Mac: Swift Charts; desktop: plain SVG bars; mobile: plain views). Last
  12 months, or months in the range.
- **By type**: image, video, audio, pdf, text, archive, other, from the
  `mimeType` prefix (`image/`, `video/`, `audio/`), `application/pdf`,
  share-pages.md's text types, `application/zip`, `x-7z-compressed`,
  `x-tar`, `gzip`, `x-rar-compressed`; count and size.
- **By source**: by hand, watched folders, file requests, imported
  (ShareX).
- **Largest stored files**: top 10 by `byteSize` among stored now, each
  opening its row in History.

Footer, always shown: "From your history on this device. Files uploaded
from other devices or without Aktar, thumbnails, share pages, the trash
and old versions aren't counted unless you count the bucket."

### Count the bucket

Per destination with `list`: **Count Everything in the Bucket** lists every
object (paged, Cancel, at most 1,000,000 objects) and shows the object
count and total size, and how much of it is Aktar's own (thumbnail
folders, `.aktar-trash/`, `.aktar/`, share pages). The result is kept
with its date (`statsBucketCounts` in the app's settings, per destination
id) and used for the cost instead of "stored now" while it's less than 30
days old; "Counted <date>" is shown next to it. Listing costs a few class
A requests per 1,000 objects on S3; the button's help says "Lists every
file. On Amazon S3 this costs a little (list requests)."

### Estimated monthly cost

Per destination: price data for its provider (below) applied to its
stored size:

```
billableGB = max(storedGB, minimumBilledGB ?? 0)
cost = (baseMonthly ?? 0)
     + max(0, billableGB - (includedGB ?? 0) - (freeGB ?? 0)) * perGBMonth
cost = max(cost, minimumMonthly ?? 0)
cost = 0 when freePlanGB is set and storedGB <= freePlanGB
```

- GB is 10^9 bytes, or 2^30 when the entry's `unit` is `GiB`.
- **Free tiers and base fees are per account**, not per destination. Aktar
  groups destinations into one account when they have the same preset and,
  for R2, the same account id (the endpoint's host,
  `<account>.r2.cloudflarestorage.com`); for the others, the same endpoint
  and access key id. Such a group gets its free tier and base fee once,
  split by stored size. This is a guess: different keys of one account
  look like two accounts. Say so in the help.
- Shown in the provider's currency (USD or EUR); a total per currency, no
  conversion.
- Storage only. Egress, requests, minimum storage durations (Wasabi's 90
  days, Storj's 30) and early-deletion fees aren't counted; the row's help
  names them when the entry has `egress` or `minimumDays`.
- **Your Price**: each destination's menu has "Set Price..." (per GB-month,
  currency USD or EUR, and an optional monthly base), stored on this
  device only (`statsPriceOverrides`, by destination id; not in transfers).
  It's the only price for WebDAV, SFTP, custom uploaders and a plain
  `customS3` without a known service, which otherwise show "Unknown, set a
  price".
- Under the table: "Prices as of 2026-12-06, approximate list prices
  without tax. Check your provider's bill." with a link to each source in
  the row's help.

### Price data

Kept in `docs/s3-providers.json` (copied to Windows and mobile as now;
schemaVersion stays 1: Swift's `Decodable`, serde without
`deny_unknown_fields` and the TS reader all ignore keys they don't know):

- a top-level `pricesAsOf: "2026-12-06"`;
- a `price` object on each entry of `providers`;
- a top-level `presetPrices` object for the built-in presets, keyed by the
  `ProviderPreset` raw value.

`price` fields: `currency` (`USD`/`EUR`), `unit` (`GB`/`GiB`), `perGBMonth`,
and optional `freeGB`, `freePlanGB`, `includedGB`, `baseMonthly`,
`minimumMonthly`, `minimumBilledGB`, `minimumDays`, `egress` (short English
note, shown as is), `note`, `source` (URL). `price: null` means unknown.

Values (list prices read on 2026-12-06; cheapest standard/hot tier):

| Preset / service | currency | perGBMonth | free / included / minimum | Source |
|---|---|---|---|---|
| `cloudflareR2` | USD | 0.0185 (read 2026-12-27; from 2027-01-01, existing subscriptions 0.015 until 2027-03-15) | freeGB 10; egress free; note says so | developers.cloudflare.com/r2/pricing/ |
| `amazonS3` | USD | 0.023 | none (S3 Standard, us-east-1, first 50 TB; other regions differ); egress about 0.09/GB after 100 GB free | aws.amazon.com/s3/pricing/ and AWS's price JSON (b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/s3/USD/current/s3.json) |
| `backblazeB2` | USD | 0.00695 | freeGB 10; egress free up to 3x stored | backblaze.com/cloud-storage/pricing |
| `digitalOceanSpaces` | USD, GiB | 0.02 | baseMonthly 5, includedGB 250; 1 TiB egress included | digitalocean.com/pricing/spaces-object-storage |
| `minIO` | USD | 0 | note "Self-hosted: the cost is your own disks." | - |
| `webdav`, `sftp`, `customHTTP`, `customS3` | - | null | unknown, Set Price | - |
| `wasabi` | USD | 0.00799 | minimumBilledGB 1000, minimumDays 90; egress free up to stored | wasabi.com/pricing, wasabi.com/pricing/faq |
| `hetzner` | EUR | 0.00635 (0.0087/TB-hour) | baseMonthly 6.49, includedGB 1000; billed while any bucket exists | hetzner.com/storage/object-storage/ |
| `tigris` | USD | 0.02 | freeGB 5; egress free | tigrisdata.com/pricing.md |
| `storj` | USD | 0.007 | minimumMonthly 5, minimumDays 30 | storj.io/pricing |
| `idrive-e2` | USD | 0.006 | minimumBilledGB 1000 (billed per TB); egress free up to 3x stored | idrive.com/s3-storage-e2/pricing |
| `scaleway` | EUR | 0.016 (0.000022/GB-hour, Multi-AZ fr-par) | egress 75 GB/month free (unverified) | api.scaleway.com public product catalog (pricing page refuses robots; its snippets say 0.0146) |
| `ovhcloud` | EUR, GiB | 0.0071 (1-AZ) | note "3-AZ regions (Paris, Milan) about 0.014."; egress free | ovhcloud.com/en-ie/public-cloud/prices/ |
| `akamai` | USD | 0.02 | baseMonthly 5, includedGB 250 | akamai.com/cloud/pricing/object-storage |
| `vultr` | USD | 0.018 | baseMonthly 18, includedGB 1000 (Standard tier) | docs.vultr.com/support/platform/billing/how-is-object-storage-billed |
| `yandex` | USD | 0.0195 | freeGB 1; note "Customers of the Russian entity pay in RUB." | docs.yandex.cloud/int/en/storage/pricing.md |
| `filebase` | USD | 0.015 | freePlanGB 5, baseMonthly 7.5, includedGB 500 (Pro) | filebase.com/pricing/ |
| `synology-c2` | - | null | not verified (C2 OneStorage since 2026-06; pages show no figures) | - |
| `bunny` | USD | 0.01 | minimumMonthly 1 (one region; each extra region more) | bunny.net/pricing/storage/ |

`docs/s3-providers.md` gets a "Prices" section: what the fields mean, that
they're checked when the file is touched and at least every six months
(a reminder in aktar-deadlines), and the formula.

## 5. Text in images

Uploaded images are read on the device and their text is kept in a local
index, so searching "invoice 4471" finds the screenshot that shows it.

### Setting

Settings > General (mobile: Settings > Library): **Search Text in Images**,
on by default. Copy (en): "Reads the text in images you upload, on this
device, so search finds them. The text never leaves this device." Below
it: "<n> images indexed" and the buttons Index Older Uploads... (see
"Older uploads"), Rebuild Index, Clear Index. Off: the queue stops, nothing
new is read, the existing index stays searchable until Clear Index.

### What is indexed

- Images only in v1: PNG, JPEG, HEIC/HEIF, WebP, TIFF, BMP, GIF (first
  frame), AVIF where the platform decodes it (Mac/iOS). By the uploaded
  `mimeType`, and by the extension when it's `application/octet-stream`.
- At most 40 MB and 100 megapixels (the existing pixel limit). Mobile
  scales to 4,096 px on the longest side before reading (memory).
- Not: encrypted uploads (their owner asked for nothing readable to be
  kept), uploads in the trash, folder ZIPs, imported ShareX records unless
  indexed through "Older uploads".
- The text kept is at most 32,000 characters (cut at a line).

### When

- **New uploads**: when the upload is done, the bytes that were uploaded
  (after conversion, watermark and metadata removal) are queued. Mac: an
  APFS clone (`clonefile`) of the uploaded file into
  `Application Support/Aktar/TextIndex/staging/<record id>`, so the
  upload's temporary file can go as now and a watched folder may move the
  original. Desktop: a hard link where the file system allows, else a copy.
  Mobile: a copy into the cache's `text-staging/`. The staging folder is
  capped at 2 GB; past that, new items are queued as "needs download".
- **Replace File**: re-queued from the new bytes.
- **Older uploads**: Index Older Uploads... shows "<n> images, about <size>
  to download" and downloads each through its destination (custom
  uploaders: its public URL), reads it, and drops it. Paused while the app
  is in the background on mobile, and on mobile only on Wi-Fi.
- **Rebuild Index** clears the index and queues every image upload that
  still exists, as Older Uploads.
- When the OCR languages change (Windows languages, installed Tesseract
  languages, mobile scripts), uploads indexed with no text found under the
  old set are queued once more. Others aren't.

### The queue

- One image at a time, at background priority (Mac: `.utility` QoS task;
  desktop: a worker thread at below-normal priority, Tesseract run with
  `nice -n 10` on Linux; mobile: off the JS thread in the native module).
- Paused when: the setting is off; Low Power Mode / Battery Saver / power
  save is on; the thermal state is serious or critical (Mac/iOS
  `ProcessInfo.thermalState`, Android `PowerManager.getCurrentThermalStatus`
  >= `THERMAL_STATUS_SEVERE`); on battery below 20 percent (all
  platforms). Mobile also only while the app is in the foreground (no
  background task in v1).
- A failure (unreadable file, engine error) is retried once on the next
  launch, then marked `failed` and left.
- The queue is the index table's `pending` rows, so it survives a quit.

### Engines

- **Mac**: `TextRecognition.text(in:)` as is (Vision, accurate, automatic
  language, the Mac's preferred languages first). Engine label `vision`.
- **Windows**: `text_reader.rs`'s `windows_ocr` on a file, the user's
  installed OCR languages. Label `winocr:<languages>`. None installed: the
  setting shows the same hint as Copy Text from Screen and nothing is
  read.
- **Linux**: `tesseract <file> stdout -l <installed>` when it's installed;
  otherwise the setting says "Install tesseract-ocr to search text in
  images." Label `tesseract:<langs>`.
- **iOS**: new `modules/aktar-text-recognition`, Vision's
  `VNRecognizeTextRequest` with the same options as the Mac. Label
  `vision`.
- **Android**: the same module, ML Kit text recognition v2, the
  **unbundled** libraries (Google Play services; about 260 KB per script
  instead of about 4 MB bundled): Latin, Chinese, Japanese, Korean. Run
  Latin always, and the CJK recognizer for each script whose language is
  among the device's languages. Label `mlkit:<scripts>`. ML Kit has no
  Cyrillic: Russian and Ukrainian text isn't found on Android (Latin
  letters in it are). Without Play services the setting says text search
  isn't available on this device.

Line joining as `TextRecognition.lines` (pieces on a line joined by a tab,
lines by a newline) on every platform, so snippets look the same.

### Storage

Per upload: `status` (`pending`, `done`, `none` (no text), `failed`,
`skipped`), `text`, `folded` (the text folded, see "Folding"), `engine`,
`indexedAt`, `attempts`.

Full-text search with SQLite FTS5 on every platform, `trigram` tokenizer
over the folded text (substring matches, works for languages without
spaces), as an external-content table kept in step by triggers. Queries
shorter than 3 characters fall back to `instr(folded, ?)` on the table.
FTS5 is available everywhere: macOS's own `libsqlite3` (checked: 3.54.0
lists `ENABLE_FTS5`), rusqlite's `bundled` build (compiled with
`-DSQLITE_ENABLE_FTS5`), expo-sqlite (`enableFTS` defaults to true).
Folding is done in app code, not by the tokenizer, because macOS 14's
SQLite is older than trigram's `remove_diacritics`.

- **Mac**: SwiftData has no full-text search, so the index is its own
  SQLite file, `Application Support/Aktar/TextIndex.sqlite`, through the
  C API (`import SQLite3`), keyed by the record's UUID. It's a cache: a
  missing or unreadable file is recreated empty and the user can run
  Rebuild Index.
- **Desktop** and **mobile**: tables in the existing history database
  (data model below).

Search: the folded query words are matched with FTS5 `MATCH` (each word as
a quoted string, ANDed); the upload ids found join the in-memory search of
part 2. The snippet is the first line of `text` containing a match.

Bucket browser: its search (this folder and whole bucket) also lists, in a
"Found in Images" group under the name matches, history records of that
destination whose text matches and whose key is in the search's scope.
Bucket objects that aren't in the history aren't read in v1.

### Privacy

- Read on the device; never uploaded, never sent to a share page, never in
  a destination transfer, logs or crash reports.
- The local API never returns the text; it can match it (below).
- **History sync, when it comes, won't carry it**: each device reads the
  images it has, through Older Uploads for records that arrive by sync.
  The text of a screenshot can hold secrets, and the sync target is the
  user's bucket.
- Removing a record from history, Delete for Good and the expiry sweep
  delete its text. Clear Index deletes all of it and the staging folder.

## Data model per platform

### Mac (SwiftData, `History/`)

New optional fields on `UploadRecord` (lightweight migration, nil for
existing records):

```swift
var starredAt: Date?          // nil = not starred
var starUpdatedAt: Date?
var note: String?
var noteUpdatedAt: Date?
var expiryByApp: Bool?        // 3.6 app mode; nil reads as false
```

New models (no relationships, like `ShortLink`, so adding them is a
lightweight migration of the existing store):

```swift
@Model final class LibraryTag {
    @Attribute(.unique) var id: UUID
    var name: String
    var foldedName: String
    var color: String?
    var createdAt: Date
    var updatedAt: Date
    var deletedAt: Date?
}

@Model final class LibraryCollection {   // same fields, no color
    ...
}

@Model final class LibraryMembership {
    @Attribute(.unique) var id: UUID
    var kind: String          // "tag" or "collection"
    var groupID: UUID
    var uploadID: UUID
    var addedAt: Date
    var updatedAt: Date
    var removedAt: Date?
}

@Model final class LibraryGallery {
    @Attribute(.unique) var id: UUID
    var destinationID: UUID
    var pageKey: String
    var memberIDs: String      // JSON array of upload UUIDs, in page order
    var title: String          // "<first> +N" at the time
    var createdAt: Date
    var updatedAt: Date
    var expiresAt: Date?
    var closed: Bool?
    var deletedAt: Date?
}
```

`UploadRepository`'s `Schema` becomes `[UploadRecord, ShortLink,
LibraryTag, LibraryCollection, LibraryMembership, LibraryGallery]`. The
`(kind, groupID, uploadID)` uniqueness is kept by the repository (one
fetch before insert): `#Unique` needs macOS 15 and the app supports 14.
A migration test opens a store written by 0.27.0 (checked into
`Tests/Fixtures/`) and reads every record back.

Text index: `TextIndex.sqlite` as in part 5:

```sql
CREATE TABLE texts (upload_id TEXT PRIMARY KEY, status TEXT NOT NULL,
  text TEXT, folded TEXT, engine TEXT, indexed_at INTEGER, attempts INTEGER NOT NULL DEFAULT 0);
CREATE VIRTUAL TABLE texts_fts USING fts5(folded, content='texts', content_rowid='rowid', tokenize='trigram');
-- insert/update/delete triggers keep texts_fts in step
```

### Desktop (`history.sqlite`, `history.rs`)

In `prepare`, in the existing style (`has_column` + `ALTER TABLE ... ADD
COLUMN`, `CREATE ... IF NOT EXISTS`):

```sql
ALTER TABLE uploads ADD COLUMN starred_at INTEGER;
ALTER TABLE uploads ADD COLUMN star_updated_at INTEGER;
ALTER TABLE uploads ADD COLUMN note TEXT;
ALTER TABLE uploads ADD COLUMN note_updated_at INTEGER;
ALTER TABLE uploads ADD COLUMN expiry_by_app INTEGER;

CREATE TABLE IF NOT EXISTS tags (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL,
  folded_name TEXT NOT NULL, color TEXT, created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL, deleted_at INTEGER);
CREATE UNIQUE INDEX IF NOT EXISTS tags_name ON tags (folded_name) WHERE deleted_at IS NULL;
CREATE TABLE IF NOT EXISTS collections (... same, no color ...);
CREATE UNIQUE INDEX IF NOT EXISTS collections_name ON collections (folded_name) WHERE deleted_at IS NULL;
CREATE TABLE IF NOT EXISTS memberships (kind TEXT NOT NULL, group_id TEXT NOT NULL,
  upload_id TEXT NOT NULL, added_at INTEGER NOT NULL, updated_at INTEGER NOT NULL,
  removed_at INTEGER, PRIMARY KEY (kind, group_id, upload_id));
CREATE INDEX IF NOT EXISTS memberships_upload ON memberships (upload_id);
CREATE TABLE IF NOT EXISTS galleries (id TEXT PRIMARY KEY NOT NULL, destination_id TEXT NOT NULL,
  page_key TEXT NOT NULL, member_ids TEXT NOT NULL, title TEXT NOT NULL,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, expires_at INTEGER,
  closed INTEGER, deleted_at INTEGER);
CREATE TABLE IF NOT EXISTS upload_text (upload_id TEXT PRIMARY KEY NOT NULL, status TEXT NOT NULL,
  text TEXT, folded TEXT, engine TEXT, indexed_at INTEGER, attempts INTEGER NOT NULL DEFAULT 0);
CREATE VIRTUAL TABLE IF NOT EXISTS upload_text_fts USING fts5(folded,
  content='upload_text', content_rowid='rowid', tokenize='trigram');
-- triggers as on the Mac
```

The ids are UUID strings like `uploads.id`. New commands in `commands.rs`
for tags, collections, memberships, star, note, galleries, stats, the
bulk actions and the index; the React Library gets the sidebar sections,
the filter chip and the result sheet. `UploadRecord` (Rust and TS) gains
`starredAt`, `note`, `tagIds`, `collectionIds`, `expiryByApp`. Tests: the
existing migration test (an old `uploads` table brought up to date) also
asserts the new columns and tables.

### Mobile (`aktar.db`, `src/lib/history/repository.ts`)

The same tables and columns in the file's camelCase style (`starredAt`,
`starUpdatedAt`, `note`, `noteUpdatedAt`, `expiryByApp` on `uploads`;
`tags`, `collections`, `memberships`, `galleries`, `uploadText`,
`uploadTextFts`), added with the existing `PRAGMA table_info` checks and
`CREATE ... IF NOT EXISTS`. A Zustand store `useLibrary` holds tags,
collections and memberships next to `useHistory`. Screens: Starred,
Collections, Tags and Statistics rows on `library/index.tsx`, a
`library/collection/[id].tsx` and `library/tag/[id].tsx` that reuse
`history.tsx`'s list with a filter, `library/statistics.tsx`,
`library/galleries.tsx`; the upload screen gets star, note and tags.

## Local API

Mac and desktop (same routes; mobile has none). No version bump of
`/v1/hello`; clients check for the fields.

- `GET /v1/uploads`: each upload gains `starred` (bool), `note` (string or
  null), `tags` (names), `collections` (`[{id, name}]`). `query` now takes
  the search syntax of part 2 and matches image text too (it only ever
  matched more than before, so Raycast's search keeps working). New
  optional parameters, ANDed: `tag` (repeatable, name), `collectionId`,
  `starred=1`. Results never contain image text; an upload matched by it
  has `textMatch: true`.
- `PATCH /v1/uploads/{id}`: JSON body with any of `starred` (bool),
  `note` (string, empty clears), `addTags` / `removeTags` (names; adding
  an unknown name creates the tag), `addCollections` / `removeCollections`
  (ids). 400 on a limit (`"Too many tags on this upload (20 at most)."`),
  404 for an unknown upload or collection. Returns the upload.
- `GET /v1/tags`: `[{id, name, color, count}]`. `GET /v1/collections`:
  `[{id, name, count}]`.
- Not in v1: bulk actions, galleries, statistics and the index over the
  API.

## Testing

- **Unit (all three)**: folding against `docs/library-fold-vectors.json`;
  the search parser (each term, quotes, negation, unknown `name:value`,
  empty, only filters); name rules and limits; membership uniqueness and
  tombstones; trash keeps and restores memberships; remove from history
  removes them; the cost formula against a table of cases (free tier,
  included, minimum billed, minimum monthly, free plan, account grouping
  incl. R2 account id); eligibility splitting per action and kind; Delete
  After choosing rule or app mode; the sweep with `expiryByApp` (rules
  gone, uploaded again, custom uploader deletion link); `clearExpiry`
  leaving app-mode records; the ZIP writer (STORE, UTF-8 names, ZIP64
  over 4 GB with a sparse test file, names repeated) checked with
  `unzip -t` / `zipinfo` where available; gallery data from existing
  records (mixed destinations, temporary-link destination, custom
  uploader thumbnail, encrypted left out); the text index (insert,
  trigger sync, MATCH, short-query fallback, delete with the record).
- **Migration**: Mac opens a 0.27.0 store fixture; desktop and mobile run
  `prepare` on old schemas, twice (idempotent).
- **Integration** (Mac `scripts/test-integration.sh` on MinIO, desktop live
  tests): bulk move with thumbnails, move into `tmp/7d/` with rules on,
  conflicting names, Undo; Download as ZIP of 3 files incl. one missing
  (reported, rest zipped); Share as Gallery writes a page under
  `galleries/` whose `files[]` URLs return 200; Count Everything on a
  bucket with thumbnails and trash. WebDAV/SFTP runs (rclone) for move and
  app-mode expiry.
- **OCR**: a fixture screenshot per platform with known text in English,
  Turkish and Japanese; the search finds "Çalışma" by "calisma".
- **Device QA**: Mac on the M2 with a dist/qa build (Library sidebar,
  drag to a collection, bulk actions on 300 uploads, a 5 GB ZIP and its
  cancel, Statistics with an R2 and a B2 destination, indexing 500 older
  screenshots and the Mac's temperature meanwhile); desktop on aktar-win
  and the Linux VM (Tesseract installed and not); iOS and Android on
  devices (Low Power Mode pauses the queue, a ZIP through the share sheet
  and Create Document, ML Kit's first model download).

## Strings

All new UI strings in the 17 languages (en, tr, de, fr, es, pt-BR, ja,
zh-Hans, zh-Hant, ko, it, nl, pl, ru, uk, id, vi). Search terms (`tag:`,
`in:`, `is:starred`, `has:`, `type:`, `dest:`, `after:`, `before:`) are
not translated; the search help explains them in each language. Tag
colors are named in each language. Provider names, currency codes and
the price table's notes (English, from the JSON) stay as they are. The
store listings mention tags, collections and image text search in all 17
languages when the phase ships.

## Not in v1

- History sync itself (the data is shaped for it).
- Indexing bucket objects that aren't in the history, and PDFs (text layer
  or OCR).
- Text search of video frames.
- Moving or re-expiring uploads that have a share page, are in a gallery
  made at upload, are encrypted, or have an active short link (it needs
  rewriting the page and updating the short link).
- Decrypting encrypted uploads into a ZIP.
- Manual order inside a collection, nested collections, smart (saved
  search) collections, tag hierarchy.
- Rewriting a gallery when its files are moved or renamed (deleting and
  restoring them does), and gallery titles (the template's data v1 has none).
- Bulk actions, galleries, statistics and the index over the local API,
  the CLI and Raycast.
- Egress and request costs, currency conversion, provider billing APIs.
- A background task for indexing on mobile.
- Delete After from the bucket browser.

## Open questions

- Should tags and notes go into a share page or the local API's formats
  (for example a tag as alt text)? Not in v1.
- Is the account grouping for free tiers worth asking the user about
  ("These destinations are on the same account") instead of guessing?
- Synology C2's price couldn't be read (the pages show no figures); fill it
  in when it can be checked.
