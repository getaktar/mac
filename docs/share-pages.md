# Share pages, galleries, text pages, file requests and encrypted links

A sharing layer that lives entirely in the user's own bucket: Aktar writes a
small static HTML page next to the upload, and that page is what's shared. No
server, nothing hosted by Aktar. Shared by the Mac, Windows, iOS and Android
apps; the Mac app is the reference.

| Part | Mac | Windows | iOS | Android |
|---|---|---|---|---|
| 1. Share page (one file) | yes | yes | yes | yes |
| 2. Gallery (one link for many files) | yes | yes | yes | yes |
| 3. Text page | yes | yes | yes | yes |
| 4. File request (others upload to you) | yes | yes | yes | yes |
| 5. Encrypted links (end to end) | yes | yes | yes | yes |

Background and evidence: the 2026-11-09 feature research (resources folder,
`ozellik-arastirmasi-2026-11-09.md`). Dropshare has landing pages and upload
encryption; nobody free and cross-platform does.

## The page itself

Every page is `docs/share-page/template.html`, filled in. **Each app ships a
byte-for-byte copy of that file** (Mac: a bundle resource; Windows:
`include_str!`; mobile: a generated TS string). Changing the page means
changing it here and copying it everywhere; `node docs/share-page/test.mjs`
must pass. `docs/share-page/reference.mjs` is the reference implementation of
everything in this section and in "Encrypted links": port it, don't
reinterpret it.

Filling it: replace, each exactly once and in this order,

1. `{{LANG}}`: the app's UI language code (`en`, `tr`, `pt-BR`, `zh-Hans`, ...), HTML-escaped.
2. `{{TITLE}}`: the page title (below), HTML-escaped.
3. `{{META}}`: the head tags (below), one per line.
4. `{{DATA}}`: the page data as JSON, escaped for a script element.

HTML escaping: `& < > " ' { }` become `&amp; &lt; &gt; &quot; &#39; &#123; &#125;`.
JSON escaping: normal JSON, then `<` `>` `&` U+2028 U+2029 become `<`
`>` `&` ` ` ` `. Because braces are escaped in 1-3 and
the data goes in last, nothing put in can be mistaken for a placeholder, and
nothing in the data can end the script element.

The page renders everything itself from the data (text with `textContent`,
links only if http/https/blob), shows its UI in the visitor's browser
language (17 languages, built in), and has a strict CSP in a meta tag. It is
uploaded with `Content-Type: text/html; charset=utf-8` and **no**
`Content-Disposition` (it must open in the browser). This is the one place
Aktar writes HTML that opens inline: files users upload keep their
`attachment` rule (HTML, SVG, XML, JS), and the page never embeds those,
except an HTML file, which it shows in a sandboxed frame ("HTML files as
pages" in part 6). The page must not be cached for long: send
`Cache-Control: public, max-age=60` (it's rewritten on Replace File).

### Data (`{{DATA}}`, version 1)

```json
{
  "v": 1,
  "kind": "file | gallery | text | encrypted | request | closed",
  "lang": "tr",
  "created": "2026-11-09T12:00:00Z",
  "expires": "2026-11-16T12:00:00Z or null",
  "files": [{ "name": "a.png", "url": "https://...", "size": 123, "type": "image/png", "thumb": "https://... or null" }],
  "text": "for kind text",
  "syntax": "swift (for kind text, or null)",
  "encrypted": { "url": "https://...", "size": 4567, "password": false },
  "request": { "title": "", "note": "", "maxBytes": 2000000000, "conditional": true, "slots": [{ "file": "https://presigned PUT", "meta": "https://presigned PUT" }], "accept": ["png", "pdf"] },
  "brand": false
}
```

- `created`: ISO 8601 UTC, when the page was written.
- `expires`: the earliest of the upload's Delete after date and, for a
  temporary link, when its signature runs out; for a request, when it closes.
  Null when nothing expires. The page shows "Available until ..." and, once
  past, "This link has expired."
- `files[].url`: what the browser loads. Public destinations: the public URL.
  Temporary-link destinations: a presigned GET for the same duration as the
  page's own link (they're signed together, see "Temporary links").
- `files[].thumb`: the bucket thumbnail's URL when the destination keeps
  thumbnails in the bucket and one was made (thumbnails.md), else null.
- `files[].type`: the Content-Type the file was uploaded with.
- `brand`: omitted (true) shows a small "Shared with Aktar" footer link.
  There's no setting for it in v1; leave it out.

### Head (`{{TITLE}}`, `{{META}}`)

Exactly as `headFor` in `reference.mjs` (order matters only for tests):

- `<meta name="description">`, `og:title`, `og:description`, `og:type`
  (`video.other` for an mp4/webm video, else `website`), `og:image` +
  `og:image:alt` when there's an image, `og:video` + `og:video:secure_url` +
  `og:video:type` for mp4/webm, `twitter:card` (`summary_large_image` with an
  image, else `summary`), `twitter:title`.
- Title: the file name; a gallery: `<first name> +<n-1>`, or the name alone
  when it has one file left; encrypted: `Encrypted file`; a request: its
  title or `Send files`.
- Description: `2.4 MB · PNG` (decimal units, one decimal below 100: see
  `formatSize`); a text page: the first 200 characters of the text,
  whitespace collapsed; a gallery: `3 files · 4.1 MB` (`1 file · 1.2 MB`);
  encrypted:
  `Open the link to decrypt it in the browser.`; a request: its note's first
  200 characters or `Upload files straight to the requester's storage.`
  These head strings are English on purpose (crawlers have no language).
- og:image: the file itself for images up to 8 MB except SVG and HEIC (crawlers
  don't render those); otherwise the bucket thumbnail when there is one;
  otherwise none. Gallery: the first file that has one. Never for encrypted
  files (that would leak them).

## 1. Share page (one file)

Per destination: **Share Page**, off by default. The JSON key is `sharePage`
(`true`, absent is off) in destinations.json / the Mac settings model, and in
the destination transfer payload (destination-transfer.md: optional key,
older apps ignore it; check that each decoder really ignores unknown keys).

Setting copy (en): "Share Page" / "Copies a link to a page with a preview and
a download button, written next to the file in your bucket. Slack, Discord,
iMessage and X show a card for it." Localize with the app's other strings.

With it on, every upload to the destination (except the ones listed below)
also writes a page:

- **Key:** the upload's key plus `.html` (`2026/11/x7Kp2.png` ->
  `2026/11/x7Kp2.png.html`). It's under the same `tmp/{N}d/` prefix as the
  file, so Delete after removes both. It's written with a plain PUT after the
  file is up (not conditional: the file key was free, so this one is too).
- **The link that's copied** is the page's URL instead of the file's. The
  output formats ("Copy as") use it like this:
  - URL: the page link.
  - Markdown / HTML: images, videos and audio keep the **file** link (they're
    embedded); everything else gets the page link.
  - Custom: `{url}` is the page link; a new `{file}` variable is the file
    link (also add `{file}` to the variables help).
  - The shortener shortens the page link (short-links.md rules unchanged).
- **History:** the record gets `sharePageKey` (the page's key). The Library
  shows the page link as the main link, plus "Copy File Link" (and the
  existing Copy Temporary Link copies a temporary link to the **file**).
  An upload without a page has no `sharePageKey` and behaves as today.
- **Delete / Undo / Delete after / watched-folder delete:** the page goes with
  the file, if no other history record has the same `sharePageKey`
  (galleries). Missing pages are not an error.
- **Replace File:** the file is replaced as today, then the page is written
  again at the same key (new size, date), and the page URL is added to the
  Cloudflare purge.
- **Duplicate reuse** (same bytes uploaded again): the earlier record's link
  is reused as today; if that record has a page, its page link is copied.

Not given a page: watched-folder uploads (they have their own copy rules),
files of a folder uploaded with its structure (they get a gallery when the
folder is dropped, see 2), uploads made through the local API / Shortcuts /
App Intents / CLI unless they pass `page=1` (keep the API unchanged in v1:
no page there), and Replace File of an upload that had no page.

Instant link (capture-and-instant-links.md, part 2): with a share page, the
copied link is the page's, and the page is written right after the file.
Until then the page URL returns 404, exactly like the file's would; the
existing "still uploading" notice covers it. Nothing else changes.

### Warnings in the destination form

Show these under the toggle when it's on (and under Encryption, part 5):

- The public base URL is on `*.r2.dev`: "r2.dev links are rate limited and
  some filters block HTML pages on them. A custom domain works better."
- The bucket is reached path-style (the public base URL's path starts with
  `/<bucket>`, as with MinIO or B2's friendly URLs): "Pages here share one
  web address with everything else on this server." For encryption (part 5)
  this one is stronger: "Encrypted links need their own domain (or
  virtual-hosted URLs) to be safe here." Still allowed.

### Temporary links

A destination with "Copy a temporary link" signs the page URL for that
duration; the page's `files[].url` (and `thumb`, and for encrypted the blob
URL) are presigned GETs with the same duration, made at the same moment.
`expires` is when they run out. Copy Temporary Link from the Library copies a
temporary link to the file (pages can't be re-signed without rewriting them).

### Closing a page's link

In the Library, an upload with a share page (or a gallery) has **Close
Link...** (confirm: "Close this link? The page will say it's no longer
available. The file itself stays in your bucket and its own link still
works."). It:

1. Copies the page to `<pageKey>.closed` (same folder, so a `tmp/{N}d/` page
   still expires with its file).
2. Writes a closed page at the page key: kind `closed`, no other fields
   than `v`, `kind`, `lang`, `created` and `expires` (null). The template shows "This file is no
   longer available." and nothing else; head title "Link closed",
   description "This link was closed by its owner."
3. Marks every history record with that `sharePageKey` as
   `sharePageClosed = true`, and purges the page URL when the destination
   purges Cloudflare's cache.

**Reopen Link** (no confirmation) copies `<pageKey>.closed` back over the
page key, deletes the `.closed` copy and clears the flag. If the copy is
gone, it says "The original page is gone, so this link can't be reopened."
and leaves the closed page.

While closed: Replace File writes the rebuilt page to `<pageKey>.closed`
instead of the page key (the link stays closed); deleting the file deletes
`<pageKey>.closed` too (a missing one is fine); Copy Link still copies the
page link; Reuse Duplicate Links never hands a closed link out again (a new
upload of the same bytes gets a new link). Encrypted links close the same way (the key in the link is
useless once the page is gone). The share page itself can't be extended:
its lifetime is the file's (Delete after) or its signature's.

## 2. Gallery (one link for many files)

When share pages are on and several files are uploaded together (one drop,
one paste of several files, one Share sheet, or a folder uploaded with its
structure), they get **one** gallery page and **one** link instead of a link
per file:

- Each file is uploaded as today, without its own page.
- When the group is done (the existing "copy links together once the last is
  done" point), the gallery page is written with every file that made it, in
  group order, and its link is copied (formatted as URL; Markdown/HTML/custom
  formats copy the gallery link as a plain link: `[<first> +N](url)` for
  Markdown, `<a href>` for HTML). A file deleted while the others were still
  going is left out, as if it hadn't made it.
- **Key:** the first successful file's key plus `.gallery.html`.
- Every record of the group stores the gallery key as `sharePageKey`.
  Deleting a record removes its file and its tile (see "When a file of a
  gallery is deleted"); the gallery page is deleted with the last record that
  points to it.
- A file that fails and is retried later copies only its own link (as today)
  and isn't added to the gallery.
- A single file is never a gallery. A folder uploaded as a ZIP is one file.
- The page zips the files in the browser for "Download all" up to 1 GB in
  total; above that, files are downloaded one by one.
- Undo of the group removes the files and the gallery page.

### When a file of a gallery is deleted

The page is written again without it, at the same key. A file that's deleted
or moved to the trash leaves every gallery that lists it, and one restored
from the trash goes back to its place. An expired file the bucket's own rule
deleted first leaves them once the expiry sweep finds it gone. This comes
after the delete or restore and never fails it: a page that can't be read or
written stays as it was, and that's only logged.

- **Which galleries:** the one its link opens (`sharePageKey`); those made
  with Share as Gallery (library.md) that have it as a member; and those its
  history entry notes in `galleryPlaces` (below), for an upload that a
  gallery lists while its link opens a page of its own (reused by the group,
  or added in Edit Gallery). An object without a history entry is looked for
  in the destination's Share as Gallery pages that have a member without one.
- **Which tile:** the one whose `url` has the file's address: the host (with
  a port of its own), the decoded path and the query, whole, without the
  scheme and without a query that's a temporary link's signature
  (`X-Amz-Signature`). A file has several: its entry's URL, its key's public
  URL, and its key's address at the S3 endpoint (temporary links), with the
  bucket in the path and in the host. Never the name: `b.png` isn't
  `sub/b.png`.
- **Writing it:** the page is read back from the bucket and only its `files`
  change. Everything else stays as it was written, fields this version
  doesn't know too; the head is made again. Then the Cloudflare purge, as
  for Replace File. While the link is closed, `<pageKey>.closed` is the one
  written, and nothing is purged. A page that's missing, expired, of a later
  `v` or not a gallery is left alone. In the Library, a Share as Gallery
  page's members and its title (`<first> +<n-1>`) follow; a title given
  through the local API stays.
- **Once per page:** files deleted together (a selection, Undo, the expiry
  sweep) are taken off in one write, after the last of them; one restored
  meanwhile stays. Whatever else writes a gallery's page (Edit Gallery,
  Close Link, captions) waits its turn, and then goes by how the page is by
  then: closed a second time, the closed page would replace the one kept
  aside.
- **While a page is made:** a file deleted while the others of its group were
  still uploading isn't on it. One whose delete began before the page was
  there and ends after that comes off it once it's written. The same goes for
  a page made with Share as Gallery and for an upload added in Edit Gallery.
  When that's all of a group's files (Undo), the page goes too, and Undo
  leaves its link uncopied.
- **The last file:** an upload group's page isn't emptied; it goes with the
  last upload whose link opens it, as it is then: deleted, or moved to that
  upload's trash folder (not when only the object was deleted, in the bucket
  browser). A Share as Gallery page has no such upload, so its link is closed
  instead: a `closed` page at its key, its gallery marked closed (closed by
  hand before, `<pageKey>.closed` is deleted).
- **Deleted for good from the trash:** the page there goes with the last
  upload in the trash whose link opens it, not with the file it's named
  after. Until then it stays, moved next to the one of those that was
  deleted last when its own day's folder has none of them left, so a restore
  finds it, and is written again without the files that leave. The Trash view doesn't list it as a file. When no history entry
  tells whose it is (deleted on another device), it stays and is listed.
- **While it's in the trash**, a file's history entry keeps, for each gallery
  it left, `galleryPlaces`: `{ gallery, index, entry, closed }`. `index` is
  its place among the files, the ones in the trash counted, so restores in
  any order end in the old order; `entry` is its `files[]` entry; `closed`
  says that its delete closed the gallery. When one is deleted for good from
  the trash, the `index` of the ones after it goes down. This stays on the
  device (not in History Sync). Move and Keep Links (aktar-edge.md) points
  it, and the Share as Gallery pages, at the new destination.
- **Restoring:** the entry goes back to its place without its `thumb` (the
  bucket thumbnail was deleted), and with new links when the file came back
  under another name. Without a place (deleted on another device) it goes
  last, in the gallery its link opens. When the page is in the trash, it's
  brought back first, with an upload whose link opens it: from that file's
  trash folder, or from the ones of the gallery's other files there; files
  still in the trash are taken off it. A file that can't go back yet (its
  page is still in the trash, or couldn't be reached) keeps its place until
  the page is written the next time. A Share as Gallery page that was closed
  for being empty is made again and its link opens again; one closed by hand
  stays closed.

Not covered: galleries that listed a reused or added upload before this (nothing
notes them), Share as Gallery pages made on another device, an object without
a history entry (a restore doesn't put it back), a file that's moved or
renamed, and two devices writing the same page at the same moment (the last
one wins).

## 3. Text page

When share pages are on and the upload is text, the page is kind `text`: the
text is embedded in the page (escaped, highlighted in the browser) with Copy
Text, Download and Wrap buttons.

- Text means: clipboard text uploads (capture-and-instant-links.md part 5),
  and files whose Content-Type is `text/*`, `application/json`,
  `application/xml`, `application/javascript`, `application/x-sh`,
  `application/x-yaml` or `application/toml`, **and** whose size is at most
  256 KB, **and** whose bytes are valid UTF-8. Anything else is kind `file`.
- `syntax`: from the extension, lowercase, one of: swift, kotlin, java, js,
  ts, jsx, tsx, json, python, ruby, go, rust, c, cpp, csharp, php, shell,
  bash, zsh, powershell, sql, html, css, scss, xml, yaml, toml, ini, markdown,
  dockerfile, makefile, r, perl, lua, dart, scala, elixir, text (`.txt`,
  `.log`, `.csv` and anything unknown are `text`). Map file names
  `Dockerfile` and `Makefile` too.
- Clipboard text has no extension: `.txt` (or `.md` as today), `syntax` text
  or markdown.

## 4. File request (others upload to you)

"Request Files" makes a link where anyone who has it can send files straight
into the bucket, until it expires. The app collects what arrives and runs it
through the normal upload of that destination (so naming, Delete after,
thumbnails, image processing and short links all apply), then deletes the
temporary copy.

### Creating one

Entry points: Mac menu bar panel (More menu) and Library ("Requests" list);
Windows panel and Library; mobile: a "Request files" action on the home
screen's menu and a Requests list. One sheet/dialog:

- Destination (default: the default destination).
- Title (optional, shown big on the page, 100 chars), Note (optional,
  1000 chars).
- Valid for: 1 hour, 1 day (default), 7 days. 7 days is the maximum (SigV4
  presigned URLs can't live longer).
- Up to: 1, 5, 10 (default), 20 files.
- Size limit per file: 100 MB, 1 GB, 2 GB (default), 5 GB. The page enforces
  it; the bucket can't (see "Limits").
- File types (optional, free text): extensions such as `png, jpg, pdf`. See
  "File types" below.
- Notify URL (optional): see "Notify URL" below. The field starts with the
  last URL used (kept in the app's settings, not transferred).

Then the app:

1. Makes an ID: 10 random characters from `[0-9A-Za-z]`.
2. Sets up CORS when the browser will upload to another origin (below).
3. Presigns, for slots `i = 1..N`, two PUT URLs with the request's duration:
   `.aktar/requests/<id>/<i>` with signed header `content-type:
   application/octet-stream`, and `.aktar/requests/<id>/<i>.json` with
   `content-type: application/json`. When the provider does conditional
   writes (`ShortKeys.usesConditionalWrites`: Amazon S3 and Cloudflare R2),
   also sign `if-none-match: *`, and set `conditional: true` in the data.
   (Sign `host` as always. The page sends exactly these headers.)
4. Writes the page (kind `request`) at `.aktar/requests/<id>/index.html`,
   `expires` = now + duration.
5. Copies its link (public URL of the page; a temporary-link destination
   signs it for the duration), shows it with Copy and QR.

The request is saved locally (not in the bucket, not transferred):
`requests.json` next to destinations (Mac: Application Support/Aktar), a list
of `{ id, destinationId, title, note, createdAt, expiresAt, slotCount,
maxBytes, link, received, closedAt, accept, webhook }` (`accept` and
`webhook` are left out when there are none; older files without them load
as none). Requests made on another device
aren't known here.

### CORS

The page is served from the public base URL (or, on a temporary-link
destination, from the S3 endpoint itself). The PUTs go to the S3 endpoint.
If those origins differ, the bucket needs a CORS rule:

- AllowedOrigins: the page's origin (`https://cdn.example.com`).
- AllowedMethods: `PUT`. AllowedHeaders: `content-type`, `if-none-match`.
  ExposeHeaders: `etag`. MaxAgeSeconds: 3600.

`GetBucketCors`, keep every other rule, add or replace this one (matched by
ID `aktar-file-requests`, or by the same origin + PUT when the provider drops
IDs), `PutBucketCors`. Once per destination and origin; remember it in the
destination (`requestCorsOrigin`, not transferred) and redo it if it fails
later. If the provider refuses (MinIO has no bucket CORS; a key without the
permission, such as an R2 "Object Read & Write" token), first ask the way a
browser would: an unsigned `OPTIONS` to slot 1's file URL with `Origin`,
`Access-Control-Request-Method: PUT` and `Access-Control-Request-Headers`
(`content-type`, plus `if-none-match` when writes are conditional). A 2xx
whose Allow-Origin is the origin (or `*`), whose Allow-Methods has PUT (or
`*`) and whose Allow-Headers has every header (or `*`) means the rule is
already there (added in a dashboard): carry on and remember the origin.
Otherwise show: "This bucket doesn't let browsers upload to it. Allow PUT
from <origin> in its CORS settings, then try again." with the rule as JSON
to copy, plus, when the refusal was a 403/AccessDenied, "This key can't
change the bucket's settings, so Aktar couldn't add the rule itself." and
where to add it (R2: `R2 > <bucket> > Settings > CORS Policy` in the
Cloudflare dashboard), and don't create the request. "I Added the Rule"
creates it without asking the bucket.

### Collecting

While a request is open (until `expiresAt` + 1 hour) the app checks it: at
launch, every 2 minutes while running (mobile: when the app comes to the
foreground and every 2 minutes while it's in front), and on "Check Now".

1. List `.aktar/requests/<id>/` (recursive).
2. For each slot `<i>` with an object: wait until `<i>.json` exists too, or
   until the object is 10 minutes old (then the name is `upload-<i>`).
3. Read `<i>.json` (max 4 KB): `{ v, name, type, size, sent, note }`
   (`note` optional, see "Sender's message"). Sanitize the name: last path component only, no control characters or `/ \ :`, at most
   200 characters, never empty (`upload-<i>`). Ignore `type` (the
   destination decides the Content-Type from the extension, as for any
   upload, including the attachment rule for HTML/SVG/...).
   With file types set, a name whose extension isn't one of them (or that
   has none, as `upload-<i>`) is deleted unread with its `.json`, like an
   oversized file.
4. Download the object to a temporary file (respect `maxBytes` + 1 MB; a
   bigger one is deleted unread), then upload it to the request's
   destination like a dropped file with that name, except: no link is
   copied, no paste, no per-file notification, no share page. The history
   record's source label is "Request: <title>" (or "Request").
5. When it's in history, delete `<i>` and `<i>.json`, bump `received`.
6. One notification per check that found files: "Received 3 files" with the
   request's title; clicking opens the Library filtered to them (or just the
   Library). When exactly one file came in and it has a message, the
   message follows the title on a new line, in curly quotes.
7. With a notify URL, one POST after the notification (below).

### File types

Typed as free text and parsed: split on commas, semicolons and spaces, a
leading dot dropped, lowercased, duplicates removed. Each must be 1-16 of
`a-z0-9`, at most 30; otherwise the sheet says "Write file types as
extensions, such as png, jpg or pdf." and nothing is created. Empty is any
type. They go into the page data as `request.accept` (left out when empty).
The page sets the file input's `accept` to `.png,.pdf`, refuses any other
file with "This file type isn't accepted here." and adds `· .png .pdf` to
the hint. A name matches when its last extension, lowercased, is in the
list. The app checks again when collecting (above), since the page can be
bypassed.

### Sender's message

The page has a text box above the drop area, "Message for the requester
(optional)", at most 500 characters. Whatever is in it when a file is sent
goes into that file's metadata as `note` (left out when empty), trimmed and
cut to 500. The app keeps it after removing control characters other than
line breaks and tabs, trimming and cutting to 500 (nil when empty), and
stores it on the history record (`requestNote`). The Library shows it as
"Message" under Source.

### Notify URL

Sent from the app, after a check that collected files, while the app runs
(no server). `https://` only, with a host, at most 2000 characters; else
"The notify URL must start with https://." and nothing is created. The
shape depends on the address alone:

| Address | Body |
|---|---|
| host `hooks.slack.com` | `{"text": <text>}` |
| host `discord.com`, `discordapp.com` or `*.discord.com`, path starting `/api/webhooks/` | `{"content": <text, first 2000 characters>}` |
| host `ntfy.sh` or starting `ntfy.` | `<text>` as `text/plain; charset=utf-8`, headers `Title: <headline>` (RFC 2047 `=?UTF-8?B?...?=` when not ASCII) and `Tags: inbox_tray` |
| anything else | JSON, below |

`<headline>` is the notification's title ("Received 3 files"). `<text>` is
`<headline> - <source label>` ("Request: Logs"), then for each file a line
`<name>: <link>` (just `<name>` without a link) and, when it has one, its
message on the next line in curly quotes. Strings are in the app's
language.

The generic JSON (keys sorted):

```json
{
  "at": "2026-12-04T10:00:00Z",
  "event": "request.files",
  "files": [{ "name": "a.log", "size": 12, "url": "https://cdn.example.com/2026/12/a.log", "note": "From the crash" }],
  "request": { "id": "Ab3dE6gH9k", "title": "Logs", "link": "https://cdn.example.com/.aktar/requests/Ab3dE6gH9k/index.html" },
  "text": "Received 1 file - Request: Logs\n..."
}
```

`files[].url` is the history record's public URL, left out on a destination
that copies temporary links (it wouldn't open); `note` is left out when
there's none. Timeout 10 seconds, no cookies, no retry; a failure or a
non-2xx answer is only logged. The Requests list shows the URL's host as
"Notify URL" and the types as "File types".

After `expiresAt` + 1 hour and a last check, delete what's left under the
prefix (including `index.html`), set `closedAt`. "Close Now" does the same
immediately (the link stops working at once). Deleting the destination
closes its requests.

### Extend and Clone

On an open request (Requests list / its details):

- **Extend...**: pick 1 hour, 1 day or 7 days **from now** (the same options
  as creating; never longer than 7 days, SigV4's limit). The app presigns
  every slot again with the new duration (same keys, same conditional rule),
  writes the page again at the same key with the new slots and `expires`,
  and sets `expiresAt`. Slots already used stay used (their objects are
  there; a conditional PUT to them gets 412 and the page moves on). On a
  destination that copies temporary links the page's own link is signed
  too, so it changes: the new link is copied and shown with "The link
  changed because this destination signs its links. Send the new one."
  Otherwise the link stays the same.
- **Clone**: opens the Request Files sheet filled in with the request's
  destination, title, note, duration (its original length, rounded to the
  nearest option), number of files, size limit, file types and notify URL.
  Nothing is shared with the original; it gets its own ID and link.
  Also offered on closed requests.

### Limits (say these in the sheet's footer)

- "Anyone with the link can send files until it expires."
- The size limit is enforced by the page, not the bucket: a determined sender
  could put up to 5 GB per slot. Slots and the short lifetime bound it.
- Without conditional writes (MinIO, B2, DigitalOcean, other S3), two people
  sending at the same time can overwrite each other: show "On this provider a
  request link is meant for one sender." under the destination picker.
- Files sent after the app last ran stay in `.aktar/requests/` until it runs.

## 5. Encrypted links (end to end)

Per destination: **Encryption**: Off (default), "Key in the Link", "Ask for a
Password". JSON key `encryption`: `"link"` or `"password"` (absent is off),
also in the transfer payload.

Setting copy (en): "Files are encrypted on this device before they're
uploaded. The link opens a page that decrypts them in the browser; your
storage provider only ever sees noise." / Key in the Link: "Anyone with the
link can open the file." / Ask for a Password: "Aktar asks for a password
for each upload. Share it separately; the link alone doesn't open the file."

An encrypted upload:

1. The file goes through the usual processing first (image processing,
   metadata removal), on its plaintext.
2. **Key** (ignores the path template: names and extensions would leak):
   `<expiry prefix>e/<22 random [0-9A-Za-z]>` for the encrypted file, plus
   `.html` for its page. The page is always written, whatever Share Page
   says.
3. Key material:
   - Key in the Link: 32 random bytes. Link: `<page URL>#k=<base64url, no
     padding>`.
   - Password: ask before the upload (a small prompt like Rename; empty or
     cancelled = the file isn't uploaded). 16 random salt bytes, key =
     PBKDF2-HMAC-SHA256(NFC UTF-8 password, salt, 600 000 iterations, 32
     bytes). Link: `<page URL>` (no fragment). Non-interactive uploads to a
     password destination (watched folders, local API, Shortcuts, request
     collection) use Key in the Link instead, and say so in the setting's
     description.
4. Encrypt to a temporary file in the format below; upload it with
   `Content-Type: application/octet-stream` (no Content-Disposition), then
   the page (kind `encrypted`, `encrypted.url` = the blob's URL,
   `encrypted.size` = its length, `encrypted.password`).
5. The link is never formatted (always a plain URL, whatever "Copy as"
   says). Shortening: shorten the URL **without** the fragment, then append
   the fragment to the short link (browsers keep a fragment across
   redirects); the key is never sent to the shortener.
6. History: `encryptionKey` (base64url of the raw or derived 32-byte key)
   and `encryptionSalt` (hex, password mode) are stored in the record, so
   Replace File can keep the link: it re-encrypts with the same key (and
   salt, iterations) and a new random nonce prefix, overwrites the blob and
   rewrites the page.
7. Never for encrypted uploads: bucket thumbnails (local ones are fine),
   og:image, duplicate reuse, instant link (the link is copied when the
   upload is done), galleries (several files dropped together are each
   encrypted on their own; their links are copied one per line), the text
   page's plaintext (text is encrypted like any file; the page shows it
   after decryption, with `syntax` from the metadata).

### Format (version 1)

All integers big-endian. `docs/share-page/vectors.json` has test vectors
(made by `test.mjs`); every app's unit tests must reproduce them byte for
byte (sha256 of the output) and decrypt them.

```
header (42 bytes)
  0   4  "AKE1"            41 4B 45 31
  4   1  version           1
  5   1  kdf               0 = key in the link, 1 = PBKDF2-HMAC-SHA256 password
  6   4  iterations        0 for kdf 0; 600000 when written (readers accept 100000...10000000)
  10  16 salt              zeros for kdf 0
  26  8  nonce prefix      random per file (and per Replace File)
  34  4  record size       65536 (plaintext bytes per content record)
  38  4  metadata length   ciphertext length of record 0 (plaintext + 16)
record 0: metadata, record 1...n: content
  nonce = nonce prefix (8) || index (u32)
  AAD   = header (42 bytes) || final (1 byte: 1 for the last content record, else 0)
  sealed = AES-256-GCM(key, nonce, AAD, plaintext) || tag (16)
metadata plaintext: UTF-8 JSON {"name":"...","type":"...","size":N} (+ "syntax" for text)
content: the file in 65536-byte records, the last one shorter; an empty file is one
  empty final record; record 0 is never final
```

Total length = 42 + (metadata JSON + 16) + size + 16 x max(1, ceil(size / 65536)).
Encrypt and decrypt streaming (record by record), never the whole file in
memory. The page refuses truncated files (no final record), reordered or
altered records (the AAD and nonce bind them), and a size that doesn't match
the metadata.

Where the decrypted file goes in the page:

- Above 200 MB, in a browser that can write to a file the visitor picks
  (`showSaveFilePicker`: desktop Chrome and Edge), the page reads only the
  header and metadata, shows the name and size with Download and the hint
  "Large file: it's decrypted straight into the file you save", then on
  Download fetches the file again and decrypts it record by record into the
  chosen file (`aktarDecrypt`'s `sink`). A file that fails to decrypt is
  discarded (`abort`), never left half written. No preview.
- Otherwise the records are gathered in Blobs of 16 MB and joined at the end
  (browsers may keep large Blobs on disk), with the preview as before. Safari
  and Firefox have no file picker, so a very large file there still needs
  the memory of its own size; that's the known limit.

Platform crypto: Mac CryptoKit `AES.GCM` + CommonCrypto PBKDF2 (as
DestinationTransfer); Windows the `aes-gcm` and `pbkdf2` crates already in
Cargo.toml; mobile `expo-crypto`'s AES-GCM (as the transfer codec) and
`@noble/hashes` `pbkdf2Async` (600 000 iterations take a few seconds on a
phone: show progress in the password prompt).

## 6. Page features (December 2026)

All of these are in `template.html`, so every app has them as soon as it
ships the new template. Some need data an app writes; an app that doesn't
write it yet gets the page without that part. Checked in a browser by the
script in "Testing".

### Embed (Ofis AKT-88)

- `?embed` (any value) shows only the preview: no title, buttons, brand bar
  or footer, a transparent background, and a small "Open ↗" link to the page
  in the corner. Encrypted and request pages don't have it.
- **Copy embed code** on file, text and gallery pages copies
  `<iframe src="<page>?embed=1" title="<name>" width="640" height="<h>"
  style="border:0;max-width:100%" loading="lazy" allowfullscreen></iframe>`,
  h = 180 audio, 600 PDF and text files, 400 text pages, 480 galleries, 360
  otherwise. The page URL never includes `?` or `#`.
- **Copy link** copies the page URL without `?embed` (and without `#k=`
  only on pages that have no key: encrypted pages keep copying `location.href`).
- No oEmbed endpoint: it would be one more file per page for every app to
  write, delete and purge. Notion, WordPress (Custom HTML), Ghost and blogs
  take the iframe; Slack, Discord, X and iMessage read the Open Graph tags
  the page already has.

### Video (AKT-68)

- `poster` is the file's `thumb` when there is one.
- Speed: 0.5×, 0.75×, 1×, 1.25×, 1.5×, 2× next to the buttons.
- `files[].captions`: `[{ "url", "lang", "label" }]`, WebVTT files; each is a
  `<track kind="subtitles">`. When a caption is on another origin than the
  page, the video gets `crossorigin="anonymous"` (then it needs CORS).
- `files[].chapters`: the URL of a WebVTT file whose cues are chapters; the
  page lists them under the video and seeks on click.
- The Mac writes captions from Local transcripts (AKT-69, docs/local-transcripts.md);
  no app writes chapters yet.

### Text and media previews (AKT-86)

- Audio: a waveform drawn from the file (Web Audio, files up to 20 MB and
  5 minutes: decoded sound takes about 23 MB of memory a minute), played part highlighted, click to seek; the normal player stays.
- Text pages with `syntax` `markdown`, `csv`, `tsv` or `json`, and file
  pages for text files up to 2 MB (by type or extension: .md, .csv, .tsv,
  .json, text/*), show a formatted view with **Source** to switch:
  Markdown (headings, lists, task lists, quotes, code blocks, tables, links
  and images only http/https, everything made with `textContent`), CSV/TSV
  as a table (first 1000 rows), JSON pretty-printed.
- Not done: 3D models and Office documents (they'd need a renderer or a
  first-page image made by the app).

### Gallery lightbox (AKT-85)

Clicking an image or video tile opens it full screen: ←/→, swipe, Esc,
Open ↗. Other files still open in a new tab. Editing a gallery after it's
made is app work (Library), not in the page.

### Layout (2026-12 redesign)

- A centered top bar: a lock with the page's host name (or the theme's
  logo and name), then the page's actions as pill buttons; the main action
  (Download, Download all, Copy text) is filled with the accent.
- File: a large rounded preview, the name and a meta line under it. Gallery
  and steps: a title, a meta line, a grid (steps: one column, numbered
  circles in the accent colour). Text: a mono meta line and the text in a
  rounded block. Encrypted and request pages: centered, with a round icon.
- Footer: the Aktar mark and "Shared with Aktar · no tracking"
  (`sharedWith`, `noTracking`).

### Themes (AKT-84)

`theme` (optional): `{ "preset", "accent", "name", "logo", "footer",
"favicon" }`.

- `preset`: `light`, `dark` (fixed, whatever the visitor's setting),
  `paper`, `mono`, `night`, `ocean`; absent or unknown is the default (light
  or dark by the visitor's setting).
- `accent`: `#rrggbb` only.
- `name` (80 characters) and `logo` (http/https image) at the top, in place
  of the lock and host name; a logo that fails to load is removed.
- `footer`: a line of text (200 characters) above "Shared with Aktar".
- `favicon`: an http/https image for the tab.

### Burn after reading (AKT-92)

`burn`: `{ "delete": [presigned DELETE URLs] }` on a text page or an
encrypted page (at most 4 URLs: the file and the page). The page first says
the message can be read once; **Read the message** shows it (decrypting it
for an encrypted page) and then sends the DELETEs. 404 counts as deleted; a
failure says so. A password-protected encrypted page asks for the password
instead and doesn't burn.

- Link previews (Slack, iMessage) don't run scripts, so they can't burn it.
- Presigned URLs last at most 7 days, so a burn page expires within 7 days.
- The browser sends the DELETE to the storage endpoint, so the bucket's CORS
  rule must allow `DELETE` from the page's origin (as Request Files does for
  `PUT`).

### HTML files as pages (December 2026)

An HTML file's link downloads it (its `attachment` rule), which is no use for
a report an AI agent wrote. Its share page shows it as the page it is, with
**Source** for the code. A text page with `syntax` `html` has the text in the
data (up to 256 KB); a `file` page fetches it (up to 10 MB). The head's
description is the size and type, as for a file: the first 200 characters of
HTML say nothing.

The frame is `<iframe sandbox="allow-scripts allow-popups
allow-popups-to-escape-sandbox">` with a `blob:` address:

- No `allow-same-origin`: the document has an origin of its own, so it can't
  read the page around it, the page's address (an encrypted link's `#k=`
  included), cookies or storage of the bucket's domain, or other files there.
- No forms, no dialogs, no leaving the frame (`allow-top-navigation`).
- A `blob:` document inherits the page's CSP: inline scripts and styles run
  and `data:` fonts load, but scripts, styles and fonts from other sites
  don't (images and media do). So a report has to be self-contained; the
  MCP server's `upload_file` says so to agents. Opening the CSP to CDNs
  would open it for the page's own script too, which is why it stays.
- `blob:` rather than `srcdoc`, whose links to its own headings (`#end`)
  resolve against the page around it. A short script added at the end opens
  the document's other links in a new tab, since most sites refuse frames.

`aktar upload report.html --page` and the MCP server's `upload_file` with
`sharePage: true` upload the file, make its page and return the page's link.

## 7. App side of part 6 (December 2026)

What the apps write so the page features above show up. Same rules on Mac,
Windows/Linux, iOS and Android; the Mac app is the reference. Strings in the
apps' 17 languages like every other string.

### Page look per destination (AKT-84)

- Destination key `pageTheme` (absent is off): `{ "preset", "accent",
  "name", "logo", "footer", "favicon", "hideBrand" }`, every field optional.
  It travels in the destination transfer payload (optional key; older apps
  ignore it).
- Form, in the Share Page part (shown when Share Page, Encryption or file
  requests can be used): **Page Look**: Theme (Default, Light, Dark, Paper,
  Mono, Night, Ocean), Accent Colour (optional, `#rrggbb`), Name, Logo URL,
  Footer Text, Icon URL, **Hide "Shared with Aktar"**. URLs must be http or
  https; a bad one or a bad colour stops the save with a message under the
  field. Name 80, footer 200 characters.
- Every page written for the destination (file, gallery, text, encrypted,
  request, closed, share-once) gets `theme` in its data (empty fields and
  `hideBrand` left out), and `brand: false` when `hideBrand` is true.
- Pages already written keep their old look until they're written again.

### Share Once (AKT-92)

A new action, **Share Text Once…** (Mac: the panel's More menu; Windows and
Linux: the panel's text button menu and the tray; mobile: the Upload
Clipboard screen's options): a sheet with the text (the clipboard's text
filled in), **Expires** (1 hour, 1 day (default), 7 days) and the
destination (only S3-kind destinations, which can presign; the others are
left out of the list). **Create Link**:

The text is at most 1,000,000 bytes of UTF-8: the page shows decrypted text
inline only up to that size (the Mac refuses more; the desktop app has a
256 KB cap and the mobile app none yet, to be aligned).

1. The text is encrypted like an encrypted link (part 5, random key,
   `meta` = `{ name: "message.txt", type: "text/plain; charset=utf-8",
   size }`) and uploaded under the destination's key rules with the
   destination's Delete after replaced by the chosen time (rounded up to 1
   day for the lifecycle prefix, the page's `expires` stays exact). The page
   goes next to it at `<file key>.html`.
2. Page data: kind `encrypted`, `encrypted.url` the file's URL (public or
   presigned like other encrypted pages), `expires`, and `burn.delete` =
   presigned DELETE URLs of the file and of the page, valid until `expires`.
3. The bucket's CORS rule must allow `DELETE` (and `GET`) from the page's
   origin: the request CORS rule (part 4, "CORS") gets `DELETE` added to its
   methods; the same fallbacks apply.
4. The link copied is the page URL with `#k=<key>`; never shortened (a
   shortener would see the key only if it were in the URL it's given, but
   keep it simple: no short link).
5. History: a record with source "Share Once", the page key as
   `sharePageKey`; delete and Undo remove both objects. A record whose
   objects are gone (read) shows the link as unavailable when checked, as
   any deleted file.

### Edit a gallery (AKT-85)

The Library's gallery (records that share one `.gallery.html` page key) gets
**Edit Gallery…**: its files in order (read from the page, so with the
uploads its group reused, whose link opens a page of their own), with Move Up/Down (and drag where the
platform has it), Remove (takes the file off the page; the upload stays, its
record loses the `sharePageKey`), **Add Uploads…** (other uploads of the
same destination from the Library), and **Set as Cover** (moves that file
first: the first image is the page's og:image and first tile). **Save**
writes the page again at the same key (same link), with the same `created`
and `expires`, and purges it like Replace File does. A gallery left with no
files is closed (kind `closed`) instead.

The entries are made from the uploads, but what only the page knows stays:
a guide's `title` and `steps`, each file's `note`, `captions` and
`chapters` where its upload has none of its own, and fields this version
doesn't know. A file is found on the old page by its address, as in part 2
("Which tile"). `lang` and the look (`brand`, `theme`) are today's.

So Save reads the page first, and goes by what's there:

- **A gallery:** it's written again as above.
- **Nothing:** it's made anew. So is a Share as Gallery page whose files
  were all gone, without reading: it only says that the link is closed.
- **A closed page, while the link is open as far as this device knows:**
  another one closed it. It's closed here too from then on: the page kept
  aside is the one that's written, and the link stays closed. iOS and
  Android, where a closed gallery isn't edited, say to reopen the link
  first. The other way round, a gallery at the link and none aside, the link
  is open.
- **Anything else** (a later `v`, not a gallery, an error): Save fails and
  nothing changes. Written over, a guide would lose its captions.

A key that may only upload can't read the page, so its public link is
opened, past the device's caches: 404 and 410 are nothing, and a page Aktar
didn't write (a sign-in page) is an error. This also covers S3, which
answers 403 for a missing file when the key may not list the bucket, and
FTP, which answers 550 for a file it may not read: one that `RETR` doesn't
find is looked up by name (`MLST`, `SIZE`) before it's called missing.

In the Library, a title given through the local API stays, unless the
gallery was emptied in between: what it had then may as well be
`<first> +<n-1>`.

### Checking received files (AKT-91)

When collecting a file request (part 4, "Collecting"), after the download
and before the upload:

1. **Type check:** when the request has file types, the first bytes must
   agree with the extension for the formats that have a signature: png, jpg
   / jpeg, gif, webp, pdf, zip (also docx, xlsx, pptx), heic, mp4 / mov,
   mp3, wav. Another format, or no signature to check, passes. A mismatch is
   deleted unread with its `.json`, counted as refused.
2. **VirusTotal (optional, off):** Settings, Requests part: **Check Received
   Files with VirusTotal** and an API key (kept with the other secrets).
   The file's SHA-256 is looked up (`GET
   https://www.virustotal.com/api/v3/files/<sha256>`, header `x-apikey`);
   the file itself is never sent. `last_analysis_stats.malicious` of 1 or
   more refuses it (deleted, counted). 404 (unknown), a rate limit (429) or
   a network error lets it through and is logged.
3. The check's notification adds "1 file was refused" / "{n} files were
   refused" (with the reason when it's one file: "not a PNG file" /
   "VirusTotal: flagged by {n} engines").
4. The size limit (`maxBytes`) stays as it is.

## 8. Notes and steps in galleries (December 2026)

For step capture (docs/capture-editor.md, "Step capture", Ofis AKT-61).
Three optional fields in the page data, all left out when not used, so
pages written before (and galleries without them) look as they did:

```json
{
  "kind": "gallery",
  "files": [{ "name": "Screenshot 1.png", "url": "https://...", "size": 123, "type": "image/png", "thumb": null, "note": "Open Settings" }],
  "title": "Steps 8 Dec 2026",
  "steps": true
}
```

- `files[].note`: text shown under the file's image in the gallery and
  at the bottom of the lightbox for that file. At most 500 characters
  (code points; the page cuts a longer one, the apps write no more than
  that), shown with `textContent` (never HTML), line breaks kept
  (`white-space: pre-line`). An empty note is left out. Written after
  `thumb` (and after `captions` / `chapters` when a file has them).
- `title`: the gallery's heading instead of "{n} files", its embed code's
  title, and its `<title>` / `og:title` / `twitter:title` (the head's
  title for a gallery is `title` when present, else as in "Head").
  Written after `burn`.
- `"steps": true`: the gallery is a guide. Each tile gets its number
  ("1.", "2.", ... in file order) in a circle of the accent colour before
  its name, the lightbox bar shows the number too, and the grid is one
  column with the whole image (contained, up to 70% of the window's
  height) instead of square-ish tiles. Written after `title`.

`reference.mjs` (`buildPage`) carries `note`, `title` and `steps` the same
way; `test.mjs` checks the data (absent fields, 500 characters, nothing can
end the script element) and `browser-test.mjs` checks a steps page in
Chrome (heading and `<title>`, numbers in the accent colour, notes as text
with their line breaks, lightbox number and note) and that an older
gallery has no numbers or notes. The template stays one file with the
same bytes on every platform.

## 9. New Note (December 2026)

A window (a screen on phones) to write Markdown or plain text and share it
as a text page, for what would otherwise be pasted from another app. In the
panel's More menu, the Mac's File menu (Command-N) and the phones' More menu.

- Name, Markdown or Plain Text, the text, and for Markdown a live preview
  (the previews' own renderer: no tables; the page shows them).
- One draft, kept on the device as it's typed (Mac:
  `Application Support/Aktar/note-draft.json`, desktop: the window's
  `localStorage`, phones: the key-value store) until **New Note** starts
  another; it asks first when there's something not shared yet.
- **File name**: the typed name, or the first line that has words, without a
  leading `#`, list or quote mark; `/ \ : * ? " < > |`, backticks and control
  characters become spaces, spaces are joined, dots and spaces at the ends go,
  60 characters at most; `note` when nothing's left. A typed extension that a
  text page knows stays (`deploy.sh`); otherwise `.md` or `.txt` is added.
  The three apps' tests share one table.
- **Create Link** is a normal upload (path template, Delete after, short
  links, history, the sensitive info check, the password prompt) that gets a
  share page whatever the destination's Share Page says, when the destination
  can hold pages and doesn't encrypt; an encrypted destination makes its own
  page. The page's link is copied.
- **Update**, once it's shared: Replace File with the new text, so the file
  and its page are written again at the same link (the page is cached for a
  minute). The name, format and destination are fixed then. When the upload
  was deleted, or is encrypted, sharing makes a new one.

## Testing

`node docs/share-page/browser-test.mjs` (run where `puppeteer` resolves,
for example the browser extension's folder) checks the views of part 6 in
Chrome: waveform, video extras, CSV and Markdown, lightbox, embed, themes,
both burn pages, and part 8's notes and steps.

- `node docs/share-page/test.mjs` (template, reference, vectors).
- Each app: unit tests for filling the template (escaping, head tags, data
  JSON for each kind), the encryption vectors, page/gallery key rules, the
  request collection's name sanitizing and slot pairing, and the CORS rule
  merge. Integration tests against MinIO where the app has them (Mac
  `scripts/test-integration.sh`, Windows live tests): page written next to
  the file, deleted with it; request slots presigned, a PUT with the signed
  headers accepted, a PUT with another Content-Type refused (403), collection
  moves the file into history.
- Device QA (not possible here): Slack/Discord/iMessage/X cards for a page on
  a custom domain, decrypting a 1 GB file in Safari and Chrome, a request
  link opened on a phone.

### Device QA (2026-11-16)

Mac 0.21.0 (build 28), Cloudflare R2 destination with a custom domain
(`aktar-demo`, Share Page on), pages opened in Chrome and Safari on macOS.

Passed:

- Share page, gallery (2 files: "2 files · 3.3 MB") and text page: served as
  `text/html; charset=utf-8`, og:title/description/image correct, Turkish
  text and symbols intact.
- Key in the Link, 279 MB zip: header matches the format (AKE1, kdf 0,
  64 KB records), page shows only "Encrypted file", the `#k=` fragment never
  reaches the network, decrypted in ~10 s in Chrome, also opens in Safari.
- Ask for a Password, 2.7 MB PNG: kdf 1, 600 000 iterations, random salt;
  a wrong password shows "wrong password or damaged file" and the form again;
  the right one decrypts and previews.
- File request on R2: two files (12 MB + a small text file) sent from Chrome,
  all four PUTs (file + `.json`) 200, no console errors. Another
  Content-Type: 403. No `If-None-Match`: 403. Writing a used slot again: 412.
  The app collected both into history (source: the request, no share page,
  as specified) and deleted the temporary copies (404).

Found (all four fixed afterwards, same day; see each item):

1. **The encrypted page keeps the whole plaintext in memory.** Decryption is
   streamed record by record, but every record is pushed into `parts`
   (`template.html` `aktarDecrypt`) and turned into one Blob at the end; the
   JS heap reached ~300 MB for the 279 MB file. The spec says "never the
   whole file in memory". Fine in desktop Chrome/Safari at this size; a 1 GB
   file on iOS Safari is the likely failure. A fix needs streaming to disk
   (File System Access API where available, a service worker otherwise), so
   it's a template change for every app. *Fixed:* see "Where the decrypted
   file goes" under Format. Same 279 MB file: the page now reads ~4 MB before
   Download and saved the file with a peak JS heap of ~120 MB (garbage not
   yet collected, nothing kept), SHA-256 equal to a Node decryption; the
   Blob path for browsers without the picker ended at ~41 MB of heap.
2. **R2 keys can't write CORS, and the error doesn't say so.** An R2 key
   with Object Read & Write (the usual one) can't call `PutBucketCors`;
   "This bucket doesn't let browsers upload to it" is shown without the
   reason. Worth a provider-specific hint for R2 ("this key can't change
   bucket settings; add the rule in the Cloudflare dashboard"). *Fixed:*
   on a 403/AccessDenied the message gets a hint (for R2 with the dashboard
   path `R2 > <bucket> > Settings > CORS Policy`).
3. **"Create Link" keeps failing after the rule exists.** With the rule
   already on the bucket, every "Create Link" retries `ensureCORSRule`, fails
   on the key's permission and shows the CORS error again; only "I Added the
   Rule" gets past it. Suggested fix: when writing the rule fails, send the
   browser's preflight (`OPTIONS` with `Origin` and
   `Access-Control-Request-Method: PUT`) to the upload origin and go ahead if
   it's allowed. *Fixed:* when reading or writing the rule fails, the app
   sends that preflight (unsigned `OPTIONS` to slot 1's file URL with
   `Origin`, `Access-Control-Request-Method: PUT` and the headers the page
   will send) and carries on, remembering the origin, if the answer allows
   it (`CORSPreflight` on Mac, the same on Windows and mobile).
4. Minor: pages don't declare an icon, so browsers ask for `/favicon.ico`
   and log a 404 on custom domains. *Fixed:* `<link rel="icon" href="data:,">`.

Not done yet: file request on AWS S3 (no S3 destination on the test Mac),
Windows, iOS and Android, iOS Safari with a 1 GB encrypted file, a request
link opened on a phone, Slack/Discord/iMessage/X cards.

## Decisions made while building the Mac app

Where the spec above left a choice, the Mac app (the reference) does this;
the ports follow it.

- **Filling the template:** every value is inserted literally.
  `reference.mjs` used string replacements for `{{LANG}}` and `{{TITLE}}`,
  which JavaScript reads as patterns (`$&`, `$'` in a file name pulled the
  placeholder or the rest of the template in); it now passes functions, like
  `{{META}}` and `{{DATA}}`. Ports that use a plain string replace are fine.
- `lang`: the app's UI language (Mac: the first of the bundle's preferred
  localizations).
- `files[].type` is the bare MIME type (`text/plain`, no `; charset=...`),
  and so is the encrypted metadata's `type`. The metadata's `syntax` is
  written for text types only, and left out when it would be `text`.
- **Galleries** are made only when every file of the group goes to one
  destination that has Share Page on and no encryption. Several files
  dropped on such a destination form the group (before, each copied its own
  link). A drop that "Use for" splits across destinations copies links one
  per line, as before. Several files to an encrypting destination are grouped
  too, so their links are copied together, one per line.
- A gallery group where only one file made it gives that file its own page
  (`kind: file`, `<key>.html`) and copies that link. Files of the group that
  reused an earlier upload's link are listed in the gallery, but their records
  keep their own `sharePageKey` (and note the gallery in `galleryPlaces`,
  part 2). "Copy as" Custom copies a gallery as its plain URL.
- **Which uploads are encrypted:** uploads to a key Aktar makes. A folder
  goes to an encrypting destination as a ZIP (the key ignores the path, so
  its structure can't be kept). An upload to an exact key (bucket browser,
  local API `prefix=`) is not encrypted, unless it writes over an encrypted
  upload (Replace File, a watched folder keeping its link): that re-encrypts
  with the upload's own key and salt and rewrites its page.
- An encrypted record's `byteSize` is the encrypted file's length (what's in
  the bucket, which watched folders compare); its `contentHash` is empty, so
  it's never reused. The Library shows only the local thumbnail for it,
  opens its page, and doesn't offer Copy Temporary Link (the file alone is
  noise). The local API's `url` for it is the page link with its key.
- **Failures:** an encrypted upload whose page can't be written deletes the
  encrypted file and fails (it can't be opened without the page). A plain
  upload whose page can't be written copies the file's own link and says so.
- **Password prompt:** one per file, before it's queued, with a second field
  to repeat the password; a mismatch asks again.
- **Temporary links** with an instant link: the page link is signed when
  it's copied, the file's (in the page data) when the page is written.
- **File requests:** CORS is set up when the page's origin differs from the
  upload origin and `requestCorsOrigin` isn't that origin already. When the
  bucket refuses, the sheet shows the message and the rule as JSON with Copy
  Rule and "I Added the Rule" (for a key that can't read or write CORS: it
  records the origin and creates the request). `requestCorsOrigin` is
  cleared when the endpoint, bucket, region, public base URL or temporary
  link setting changes.
- Collected files go through the destination's upload as an unattended
  upload: no copied link, notification, share page, hooks or Undo; an
  encrypting destination seals them with the key in the link. A name cut to
  200 characters keeps an extension of up to 16 characters.
- Close Now (and the close after the last check) deletes `index.html` first,
  then the rest of the prefix. Removing a destination closes its requests
  and empties their prefixes in the background, with its keys as they were.
- The Requests list shows open requests first; a closed one can be removed
  from the list.

## Not in v1

E-mail on new files (the notify URL covers it through ntfy or a webhook
service; real e-mail waits for an optional Worker), per-upload choice of page or no page in the panel, rewriting a gallery when
one of its files is moved or renamed, page themes or branding settings, password
protection without encryption (impossible without a server), request links
made by the CLI or local API, receiving files into an encrypted destination
encrypted (they're collected and then uploaded as the destination says).
