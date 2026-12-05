# Custom uploaders

Aktar uploads to storage it can address by key: S3, WebDAV, SFTP. Many
people instead run an upload server (Zipline, XBackBone, chibisafe,
Chevereto, Pomf, Uguu, catbox, a script of their own) or use a ShareX,
ishare, PicGo / PicList or uPic setup they already have. This spec adds a
fourth kind of destination, the **custom uploader**: Aktar sends the file in
an HTTP request that the user (or an imported file) describes and takes the
link from the answer. It also brings in those apps' configurations.

Roadmap items: F3 (custom HTTP uploader, full `.sxcu` and `.iscu`), N2
(imports from ishare, PicGo / PicList, uPic), N3 (ShareX history on the
Mac, and ShareX's custom uploaders in "Import from ShareX").

The Mac, the desktop app (Windows and Linux) and the phone app follow it
the same way, so destinations.json, the credential entry and QR transfers
stay interchangeable.

## Phases

1. Mac: the `http` kind, its form with Test Connection, `.sxcu` and
   `.iscu` import, history, delete through the deletion URL.
2. Desktop (Rust core + React form), the same behaviour; QR transfer
   format 3 on both.
3. Phone app; local API `kind: "http"` for the CLI and Raycast.
4. Imports: ShareX `CustomUploadersList` file uploaders, ShareX history on
   the Mac (N3), PicGo / PicList `data.json`, uPic `uPic_hosts.json`.
   Site: the destination docs, "Switch from ShareX" and a new "Switch
   from PicGo / uPic" section.

Each phase ships on its own; nothing in a later phase changes the JSON of
an earlier one.

## The destination

Preset `customHTTP`, kind `http`, display name "Custom Uploader". As with
WebDAV and SFTP (storage-backends.md, "The destination's kind"), the kind
is told by the preset, so older versions keep such a destination as raw
JSON and don't touch it.

| field | value for `http` |
|---|---|
| `endpoint` | the request URL, `https://` (see "Security") |
| `bucket`, `region` | `""` |
| `forcePathStyle` | `false` |
| `publicBaseURL` | `""` (links come from the answer) |
| `objectPathTemplate` | the file name sent, default `{filename}.{ext}`, same tokens as today |
| `httpUploader` | new optional object, below |

```
httpUploader {
  method: "POST" | "PUT" | "PATCH",              // default POST
  query:   { name: value },                      // added to endpoint's own query
  headers: { name: value },
  body: "multipart" | "binary",                  // default multipart
  fileField: String,                             // multipart only, default "file"
  formFields: { name: value },                   // multipart only
  url: Template,                                 // required: the link
  thumbnailURL: Template?,                       // kept with the upload, shown in History
  deletionURL: Template?,                        // see "Deleting"
  deleteMethod: "GET" | "DELETE" | "POST",       // default GET (ShareX opens it in a browser)
  errorMessage: Template?,                       // shown when the server answers 4xx/5xx
  source: "manual" | "sharex" | "ishare" | "picgo" | "upic"  // for the form's note only
}
```

Credentials: `StorageCredentials.secretAccessKey` holds one token (empty
when the uploader needs none), `accessKeyId` is `""`. Request values refer
to it as `{token}`. Same rule as the shortener's `.sxcu` import
(short-links.md, "Custom HTTP and `.sxcu`"): values that look like secrets
are moved into the token on import, two different secrets refuse it.

### Request values

Header, query and form field values, and the endpoint, may hold:

| token | value |
|---|---|
| `{token}` | the credential |
| `{filename}` | the file name being sent (the rendered `objectPathTemplate`), percent-encoded in the endpoint and query, as is elsewhere |
| `{basename}`, `{ext}` | its parts |
| `{mime}` | the MIME type |

Nothing else is evaluated in a request; other braces are text. ShareX's
`{random}`, `{select}`, `{inputbox}`, `{prompt}`, `{base64}`, `{header}`
and the rest are refused on import with their name, because Aktar
uploads without asking questions (`{base64:user:{token}}` style basic auth
is the one exception: imported as an `Authorization: Basic {basic}` header,
where `{basic}` is base64 of the token, which then holds `user:pass`).

### The answer

Templates use ShareX's syntax, the most widespread one, with the functions
that read the answer:

| function | value |
|---|---|
| `{response}` | the body, trimmed |
| `{json:path}`, `{json:input\|path}` | a JSON value; `path` as in ShareX (`$.a[0].b`, `a[0].b`, `$.` optional) |
| `{xml:xpath}` | the first match's text (XPath 1 subset: `/a/b`, `//b`, `@attr`) |
| `{regex:pattern\|group}`, `{regex:input\|pattern\|group}` | a match of the body (or of `input`); group number or name, whole match without one |
| `{header:Name}` | a response header |
| `{responseurl}` | the final URL, after redirects (only GET answers follow redirects, see "Security") |
| `{filename}` | as in the request |

Escaping as in ShareX: `\` escapes the next character; `{`, `}`, `|` and
`\` that are text must be escaped. A template with an unknown function is
refused when it's saved or imported, never at upload time.

The link must come out as an absolute `https://` or `http://` URL;
anything else fails the upload with "The server's answer didn't have a
link." and the first 200 characters of the body in the details. An empty
`url` template means "the whole body", as in ShareX.

### Uploading

- multipart: `multipart/form-data` with `formFields` (in their order),
  then the file part named `fileField`, with the file name and MIME type.
  Streamed from disk, so size isn't limited by memory.
- binary: the file as the body, `Content-Type` its MIME type.
- `Content-Length` is always sent (some servers refuse chunked uploads).
- `x-file-name` is not added (ishare's habit); an imported `.iscu` gets it
  as a header so its servers see what they expect.
- Image processing, watermark, metadata removal, Before Upload scripts and
  the file name template run before, as for any destination.
- Retries: 429 and 5xx are retried with the S3 backoff only when the
  request is idempotent (`PUT`); a `POST` that may have created a file is
  not retried automatically, the row shows Retry.
- Timeout: 60 s without progress.

The result is an `UploadResult` whose `objectKey` is the link's path
(History shows something sensible) and whose `publicURL` is the link.
The upload record gains two optional fields: `deletionURL` and
`thumbnailURL` (strings).

### Deleting

A record with a `deletionURL` is deleted by sending `deleteMethod` to it.
The create request's headers go along only when it's the same host as the
endpoint (as for shortener deletes). 2xx and 404 count as deleted. Without
a deletion URL, Delete removes the record and says "This server gave no
way to delete the file. It may still be online." (one confirm, with a
"Delete from History" button).

The deletion URL is a secret (anyone with it can delete the file): it's
kept in the history file like other upload data, never logged, never put in
notifications, the local API returns it only to paired clients, and QR
transfers carry the uploader, not history.

### What the kind can do

`StorageCapabilities` for `http` (storage-backends.md, "Capabilities"),
with one new capability, `keys`, true for the other kinds:

| capability | `http` |
|---|---|
| `keys` (new: the app picks the key and can address the file by it: `exists`, `info`, `get`, duplicate reuse, numbered names, short keys, Replace File, Undo through delete by key) | no |
| `list`, `copy`, `rename` | no |
| `conditionalWrites`, `multipart`, `temporaryLinks`, `expiryRules`, `fileRequests` | no |
| `bucketThumbnails`, `sharePages` | no |
| `cloudflareSetup` | no |

So for a custom uploader: no bucket browser, no Trash (deleting is final,
the Trash toggle is hidden), no share pages, galleries, encrypted links or
text pages, no Request Files, no Delete after, no temporary links, no
"Already uploaded - copied the existing link" (the content hash still
finds an earlier upload in this Mac's history and offers its link), no
Replace File, no move/rename. Undo works only when the upload has a
deletion URL. Short links (Bring Your Own Shortener) and output formats
work, since they only need the link. Thumbnails: "On This Mac" only, or the
server's `thumbnailURL` when the upload has one.

Code that calls a key-based operation checks `keys` first; the backend
throws `StorageError.unsupported` if it's reached anyway.

### The form

Settings > Destinations > Add > **Custom Uploader**, and **Import
Uploader File...** (`.sxcu`, `.iscu`, `.json`) next to Import from ShareX.

Fields: Name, Request URL, Method, Body (Multipart / Binary), File Field
(multipart), Form Fields, Headers, Query (key/value tables), Token (secure
field), Link (template, placeholder `{json:url}`), Thumbnail Link,
Deletion Link and its Method, Error Message, File Name (the path
template). A help line lists the functions. Test Connection uploads a
70-byte PNG named `aktar-test.png`, shows the link it got and whether
that link answers 200, then deletes it through the deletion URL when there
is one (or says the test file stays on the server). The result lines are
the same as for other kinds; a parse failure shows the answer's first
200 characters with any `{token}` value masked.

### Security

- `https://` is required for the endpoint and for links that are deleted
  through; `http://` only for `localhost`, `127.0.0.1`, `::1`, or with
  the "Allow insecure HTTP" choice, as for shorteners.
- Redirects are not followed for the upload or the delete (a 3xx is an
  error naming the new location), so the token never goes to another host.
- Import is a **consent screen**: "This uploader will send your files
  and your token to **files.example.com**." with the method, the full
  endpoint, which header/parameter carries the token, and every function
  the answer uses. Nothing is saved until the user confirms and saves the
  form.
- The token never appears in logs, history, notifications, errors or the
  test's body preview.

## QR transfer (phase 2)

A custom uploader is sent with format version 3 (envelope byte and payload
`v`), so 1.x/0.x apps that only know 1 and 2 turn it down with "needs a
newer version of Aktar". The payload carries `httpUploader` and the token
as any destination's credentials. S3 stays version 1, WebDAV and SFTP 2.

## Local API (phase 3)

`DestinationDTO.kind` gains `http`. Endpoints that need keys (`move`,
`exists`, listing, pages) answer 409 for it. `UploadDTO` gains
`deletable: Bool`; the deletion URL itself isn't returned.

## Imports

All imports end in the consent screen and the form, never in a silent
save. Several uploaders in one file give a review list (like Import from
ShareX) with a checkbox per uploader and the skipped ones with a reason.

### ShareX `.sxcu` (and `CustomUploadersList`)

Taken when `DestinationType` has `ImageUploader`, `FileUploader` or
`TextUploader` and `Body` is `MultipartFormData` or `Binary`. A file
with `URLShortener` too offers both (destination and short link
settings). Fields:

| ShareX | Aktar |
|---|---|
| `Name` (or the request host) | name, "ShareX: <name>" |
| `RequestMethod` (`RequestType` in old files) | method; GET or DELETE refused |
| `RequestURL` (its query moves to `query`), `Parameters` | endpoint, query |
| `Headers`, `Arguments`, `FileFormName` | headers, form fields, file field |
| `URL`, `ThumbnailURL`, `DeletionURL`, `ErrorMessage` | the templates as they are |
| `Version` <= 13.7.1 | `$...$` syntax converted as ShareX's `MigrateOldSyntax` does (each `$` alternates `{` / `}`, literal braces escaped), without its bug that drops the character after a `\` |
| empty `Version` or <= 12.3.1, `RegexList`, `ResponseType` other than Text | refused: "This uploader was made for an old ShareX version. Open it in ShareX 13 or later and export it again." |
| `JSON`, `FormURLEncoded`, `XML`, `None` body | refused: ShareX itself can't upload files that way |
| `{select}`, `{inputbox}`, `{prompt}`, `{outputbox}`, `{random}` anywhere | refused with the function's name |

### ishare `.iscu`

JSON5 (trailing commas, comments), keys matched without case.

| ishare | Aktar |
|---|---|
| `uploaderType` custom / http / missing | `http` destination |
| `uploaderType` s3, webdav, sftp | an S3, WebDAV or SFTP destination from its sub-object (`s3.endpoint`, `region`, `bucket`, `accessKeyId`, `secretAccessKey`, `pathStyle`, `publicURL` with `{{key}}` at its end becomes the public base URL; `keyTemplate` tokens mapped like ShareX's path template, unknown ones fall back to Aktar's default and are named in the review) |
| dropbox, googledrive, onedrive, github, folder, photos | skipped with the type's name |
| `name`, `requestURL`, `requestMethod`, `headers`, `formData`, `fileFormName`, `requestBodyType` | name "ishare: <name>", endpoint, method, headers, form fields, file field, body (`multipart`, `multipart/form-data`, `formdata` = multipart; `raw` = binary) |
| `responseURL`, `deletionURL` | `{{path}}` becomes `{json:path}`, `{{response}}` and `{{body}}` become `{response}` |
| `deleteRequestType` | delete method |
| `linkRewrite`, `autoDeleteAfterDays`, `viewCount`, `imageOptimization` | skipped with a note |

### PicGo / PicList (phase 4)

Mac: the user picks `data.json` (PicGo, PicList: `~/Library/Application
Support/{PicGo,PicList}/data.json`; picgo-core `~/.picgo/config.json`;
PicList-Core `~/.piclist/data.json`). Desktop: found in the same places
under `%APPDATA%` / `~/.config`, or picked. A `configPath` key inside
points to the real file, which is read instead when it exists.

Every config in `uploader.<type>.configList` is a row; when there's no
`uploader` section, `picBed.<type>` is one row.

| type | Aktar |
|---|---|
| `aws-s3-plist` | S3: `endpoint`, `region`, `bucketName`, `accessKeyID`, `secretAccessKey`, `pathStyleAccess`; path template `<uploadPath>/{filename}.{ext}`; public base URL `urlPrefix` (plus `/<bucket>` when path style and not `disableBucketPrefixToURL`); without `urlPrefix`, the review asks for one |
| `webdavplist` | WebDAV: `host` (+ `https://` when `sslEnabled`), `path`, `username`, `password`; public base URL `customUrl` |
| `sftpplist` | SFTP: `host`, `port`, `username`, `password` or `privateKey` (a path: the review asks for the file), `passphrase`, folder `uploadPath`, public base URL `customUrl` |
| `advancedplist` | custom uploader: `endpoint`, `method`, `formDataKey` (file field), `headers`, `body` (form fields), `resDataPath` (`data.url` becomes `{json:data.url}`), `customPrefix` prepended to the link |
| `tcyun`, `aliyun`, `qiniu`, `upyun`, `github`, `smms`, `imgur`, `local`, `lskyplist`, `alistplist`, `piclist`, `picgo-cloud`, plugins | skipped with the type's name (Tencent COS, Aliyun OSS and Qiniu have S3 endpoints, but their keys and URLs differ enough that the user should set them up with "Other S3-Compatible") |

PicList's rename `format` tokens: `{Y}` `{year}`, `{m}` `{month}`, `{d}`
`{day}`, `{filename}`, `{uuid}`, `{str-N}` `{random}`, `{sha256}`
`{sha256}`; others make the default template, named in the review.

### uPic (phase 4)

The user exports from uPic (Preferences > Hosts > Export), which writes
`uPic_hosts.json`: an array of strings, each `{"id","name","type","data"}`
with `data` itself a JSON string. `type` may be a number in old exports:
-1 custom, 9 s3 (the others are skipped).

| uPic | Aktar |
|---|---|
| `s3` | S3: `endpoint` (or Amazon's for `region`), `bucket`, `region`, `accessKey`, `secretKey`; public base URL `domain`, or `endpoint/bucket` when `customize`; path template from `saveKeyPath` |
| `custom` | custom uploader: `url`, `method`, `field`; `headers` and `bodys` (JSON arrays of `{key, value}`); a `Content-Type` header with `form-data` or `x-www-form-urlencoded` means multipart (the header itself is dropped, Aktar sets the boundary), anything else is uPic's JSON-with-base64 body, which is refused; `resultPath` `["data","url"]` becomes `{json:data.url}`; `domain` + `/` + it + `suffix` when `domain` is set |
| others (smms, qiniu_kodo, upyun_uss, aliyun_oss, tencent_cos, github, gitee, weibo, imgur, baidu_bos) | skipped with the type's name |

`saveKeyPath` tokens: `{year}` `{month}` `{day}` `{hour}` `{minute}`
`{second}` `{filename}` `{random}` map to Aktar's; `{.suffix}` and
`{suffix}` to `.{ext}` and `{ext}`; `{since_second}`,
`{since_millisecond}` and `{mimetype}` make the default template, named in
the review.

uPic's new plugin-based app (main branch) stores hosts differently; its
`custom-http` plugin exports aren't read until there's a released version
to check against.

### ShareX history on the Mac (N3, phase 4)

Import from ShareX on the Mac also takes `History.db` or `History.json`
(picked, or inside a `.sxb` backup) and imports entries under an imported
destination's public base URL, as Windows does (sharex-import.md,
"History"). Custom uploader entries are imported when their `URL` host is
the uploader's link host, with `DeletionURL` kept.

## Testing

- Unit: the template parser (functions, escapes, nested calls, unknown
  names), each importer against real files from the projects' repos
  (`ShareX/CustomUploaders`, `castdrian/ishare` examples) and hand-made
  PicGo / uPic files, secret extraction.
- Integration: a local server (a small Python or Node script in
  `scripts/`) that takes multipart and binary uploads, answers JSON, XML,
  text and headers, and has a deletion URL, run like MinIO in the tests.
- Device QA per platform: catbox (no account), a local Zipline in Docker,
  one ShareX `.sxcu` and one `.iscu` from the projects' repos.

## Strings

New UI strings in all 17 languages (en, tr, de, fr, es, pt-BR, ja,
zh-Hans, zh-Hant, ko, it, nl, pl, ru, uk, id, vi).

## Decisions made while building the Mac app

- "Import Uploader File..." (Settings > Destinations, next to Import from
  ShareX) takes `.sxcu`, `.iscu`, PicGo / PicList `data.json` and uPic
  `uPic_hosts.json`, told apart by their content. A file with exactly one
  custom uploader and nothing else opens its consent sheet, then the form
  filled in (nothing saved before Save). Anything else opens the ShareX
  review: custom uploaders are listed with the consent details, unticked,
  and saved only when ticked; S3 / WebDAV / SFTP destinations from PicList,
  ishare and uPic go through the same rows as ShareX's.
- ShareX files of 12.4.1 to 13.7.1 are converted from the `$` syntax; 12.3.1
  and older (and files with `RegexList` or a non-text `ResponseType`) are
  refused. `{input}` in a request (text uploads) becomes empty; any other
  function that asks or picks (`{prompt}`, `{select}`, `{random}`,
  `{inputbox}`, `{outputfilename}`) refuses the import by name.
- `Basic {base64:user:password}` in an Authorization header becomes
  `Basic {basic}` with `user:password` as the token.
- ishare: headers are taken as written (ishare doesn't evaluate them);
  `x-file-name: {filename}` is added because ishare sends it;
  `linkRewrite`, `autoDeleteAfterDays`, `viewCount`, `imageOptimization`
  and `linkOptions` are named in the review as not imported. WebDAV and
  SFTP `.iscu` files are listed as "add it as a WebDAV / SFTP
  destination" (their sub-objects aren't documented).
- A ShareX history entry belongs to a custom uploader when ShareX's
  `Host` ends with ": <uploader name>" or its link is on the request URL's
  host; its key is the link's path, `DeletionURL` and `ThumbnailURL` kept.
- QR transfer: a v3 payload is refused unless its `httpUploader` passes
  the same checks as the form (`problem()`, https rule).
- Local API: the bucket routes, `replace` and an upload with `prefix`
  answer 409 for a custom uploader; `DELETE /v1/uploads/<id>` answers 409
  when the upload has no deletion link; `UploadDTO.deletable` tells
  clients beforehand. The same on the desktop app.
- Uploads imported from ShareX's history are labelled "ShareX" in the
  Library, as on the desktop app.
- Phone app: the upload goes through the app's own native sender
  (`modules/aktar-http-upload`: URLSession on iOS, OkHttp on Android), which
  never follows a redirect, so the 3xx is the error as on the Mac. An iOS
  background URLSession always follows redirects, so on iOS a custom
  uploader's upload uses a foreground session with a background task:
  sent to the background, a long upload stops after the time iOS gives,
  waits in the offline queue and starts again when Aktar is open. WebDAV
  file uploads go through the same sender (2026-12-05: the redirect is
  refused everywhere, the background session's `HEAD` check left a gap),
  so they share that limit. S3 and SFTP uploads keep their background
  sessions (S3 URLs are signed, SFTP has no redirects). Builds without the
  module (Expo Go) ask with a `HEAD` first, as before.
