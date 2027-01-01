# History sync

Upload history (and the Library data that hangs off it: star, note, tags,
collections, short links) follows the user across their
Mac, Windows / Linux and phone apps, through storage the user already owns.
Nothing goes to an Aktar server. Every file Aktar writes for this is
encrypted on the device with a key made from a sync passphrase only the
user knows.

Ships in the 0.28 wave: Mac 0.28.0, desktop (Windows and Linux) 0.22.0,
iOS and Android 1.17.0. This file is the spec all three follow; the format
is frozen once the Mac ships. `docs/sync/test.mjs` is the reference
implementation of the crypto, the fingerprint, the merge and the first-sync
dedupe; it writes `docs/sync/vectors.json`, which every app's unit tests
reproduce (byte for byte where it's bytes).

Related specs: destination-transfer.md (QR transfer, lenient decoding),
share-pages.md "Encrypted links" (AKE1, the model for the envelope and
vectors), trash.md, thumbnails.md, storage-backends.md (capabilities),
short-links.md, custom-uploaders.md. **library.md** (written in parallel)
owns the UI and the rules of star, note, tags, collections and text in
images; this spec only says how they travel (see "Entities and parts").
It follows library.md's "Shared rules for the new data": UUID ids,
tombstones instead of deletes, per-field LWW for star and note,
memberships keyed by `(kind, groupID, uploadID)`, merge of same-name tags
and collections by folded name keeping the older id. The text index
(recognized text) is **not** sync data, as library.md decides.

## Summary of the design

- The user picks one **sync destination** among destinations that can
  put, get, list and delete. All devices point at the same storage
  location; they find each other through `.aktar/sync/sync.json` there.
- **Each device writes only its own files** (`.aktar/sync/<syncID>/<deviceID>/`):
  small append-only **segments** with its own changes, and now and then a
  compacted **snapshot** of everything it knows. It reads the others'
  files. No file is ever written by two devices, so no storage needs
  conditional writes or locks for the data itself.
- The state is a set of entities (upload records, tags, collections,
  memberships, destination references, removed devices), each made of
  **parts** (`file`, `star`, `note`, ...). Each part is **last-writer-wins** on its own stamp
  `(u, d)`: a hybrid clock in milliseconds and the writing device's id as
  the tiebreak. A `deleted` part removes the entity for good (remove wins).
  The merge is commutative, associative and idempotent, so the order and
  repetition of reads don't matter.
- **Crypto**: PBKDF2-HMAC-SHA256 (600 000 iterations) from the passphrase,
  HKDF-SHA256 to a data key, HMAC check value in `sync.json` so a wrong
  passphrase is told apart from damage. Every file is AES-256-GCM in an
  `AKS1` envelope whose AAD binds the header and the file's path.

## Terms

| term | meaning |
|---|---|
| sync destination | the destination (on this device) whose storage holds `.aktar/sync/` |
| sync group | the devices sharing one `sync.json` (one `syncID`) |
| `syncID` | 22 random characters `[0-9A-Za-z]` made when the group is created (same generator as encrypted-link key names) |
| device id | uppercase UUID made when this device joins a group; never reused |
| epoch | integer in `sync.json`, starts at 1, +1 on every passphrase change |
| stamp | `{u, d}`: `u` integer Unix milliseconds from the hybrid clock, `d` the device id |
| part | one LWW unit of an entity: `{u, d, v}` (`v` absent for `deleted` when it has nothing to say) |

## Which destinations can hold sync

A destination qualifies when its kind declares `upload` (put), `get`,
`list` and `delete` (storage-backends.md, "Capabilities") and can address
keys under a folder it doesn't publish links for:

| kind | sync destination? | notes |
|---|---|---|
| `s3` (all presets) | yes | root of the bucket |
| `webdav` | yes | under the Server URL folder; writes go to a temporary name and `MOVE` |
| `sftp` | yes | under the base folder; part file + rename, as uploads already do |
| FTP / FTPS, local folder | yes, once those kinds exist | not shipped yet: they qualify by declaring the same capabilities, nothing else changes here. A local folder synced by Dropbox / iCloud Drive / OneDrive works; their "conflicted copy" files don't match the name patterns and are ignored |
| `http` (custom uploaders), hosted services | no | can't list or read back |

Records of **any** destination travel (custom uploader records included);
only the place sync lives is limited.

Ineligible destinations are listed disabled in the picker with the reason
("Can't list files" / "Can't read files back").

## Layout in the storage

```
.aktar/sync/sync.json                                    group header, plaintext JSON
.aktar/sync/<syncID>/<deviceID>/device.aks               device info (type 3)
.aktar/sync/<syncID>/<deviceID>/s-<epoch>-<seq>.aks      segment (type 1)
.aktar/sync/<syncID>/<deviceID>/snap-<epoch>-<seq>.aks   snapshot (type 2)
```

- `<seq>` is 10 decimal digits, zero padded (`0000000042`). Sequence
  numbers are per device, start at 1, never reset (not even on an epoch
  change) and are only advanced after a successful write.
- A snapshot's `<seq>` is the device's own last segment seq it covers.
- Names that don't match these patterns are ignored (temporary files,
  provider conflict copies, files of newer versions).
- The `<syncID>` folder means a reset (new group) never mixes with files a
  stale device still writes into the old one.
- WebDAV: write to `.<name>.tmp-<8 random chars>` in the same folder, then
  `MOVE` with `Overwrite: T`. SFTP: the existing part file + rename. S3: one
  `PUT` (atomic). Readers never see half a file except on storage without
  any of these; a half file fails GCM and is treated as "not ready yet".

### sync.json

Plaintext, so a device can tell "no sync here", "wrong passphrase" and
"newer version" apart before it has a key:

```json
{
  "aktarSync": 1,
  "id": "Q2v8Zr4NkT6pWm1XyB7cHd",
  "epoch": 1,
  "kdf": "pbkdf2-sha256",
  "iterations": 600000,
  "salt": "<base64url, 16 random bytes>",
  "check": "<base64url, 32 bytes>",
  "createdAt": 1796000000000,
  "changedAt": 1796000000000
}
```

Reading rules (lenient, like destination-transfer.md):

- Unknown fields: ignore. `aktarSync` greater than 1: "This sync was set up
  by a newer version of Aktar. Update Aktar to use it." and nothing is
  written. Missing or wrong-typed `id`, `epoch`, `salt`, `check`: "The sync
  data in <destination> is damaged." with Reset as the way out.
- `kdf` must be `pbkdf2-sha256`; `iterations` accepted in 100 000 ...
  10 000 000 (written as 600 000).
- Size limit 16 KiB.

Writing: on creation, with `If-None-Match: *` where the destination has
`conditionalWrites` (R2, Amazon S3; a 412 means another device created it
first: switch to Join). Elsewhere: `exists`, then put, then read it back
after 2 seconds; a different `id` means another device won, switch to
Join. Changing the passphrase overwrites it and reads it back the same
way (see "Changing the passphrase").

## Crypto

### Passphrase

- Normalized: Unicode NFC, then white space trimmed at both ends: exactly
  the set JavaScript's `String.prototype.trim` removes (`test.mjs`), its
  WhiteSpace (tab, U+000B, U+000C, space, U+00A0, U+FEFF and every Zs
  character) and LineTerminator (U+000A, U+000D, U+2028, U+2029). That's
  not Unicode's whole White_Space: U+0085 (NEL) is kept. Inner spaces are
  kept. KDF input is its UTF-8.
- At least 12 characters (Unicode scalar values after normalizing). The
  field offers **Suggest**: 20 characters from the transfer code's Crockford
  alphabet as `XXXX-XXXX-XXXX-XXXX-XXXX` (100 bits), typed exactly as
  shown, hyphens included (no transfer-code style normalizing: it's a
  passphrase like any other).
- Never stored. Never logged. Never sent anywhere.

Why a passphrase and why 12: `sync.json` holds the salt and check value,
and on a bucket with a public domain anyone who guesses the path can fetch
it and try passphrases offline at 600 000 PBKDF2 iterations each. A short
passphrase would fall to that.

### Keys

```
master  = PBKDF2-HMAC-SHA256(passphrase, salt, iterations, 32 bytes)
dataKey = HKDF-SHA256(ikm = master, salt = UTF-8 syncID, info = "aktar-sync-v1 data", 32 bytes)
check   = base64url( HMAC-SHA256(dataKey, "aktar-sync-v1 check|" + syncID + "|" + epoch) )
```

- The check is computed from `dataKey`, so a device that got the key from
  a QR transfer (without the passphrase) can verify it too.
- A device keeps only `dataKey`, `syncID` and `epoch`, in the Keychain /
  Credential Manager / keyring / SecureStore, marked this-device-only
  (Keychain `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`; on iOS that
  keeps it out of backups). A device that finds its sync settings but not
  the key (restored from a backup, keyring wiped) asks for the passphrase
  and joins as a **new device id**.
- Wrong passphrase: the computed check differs from `sync.json`'s:
  "That passphrase doesn't match the one set on your other devices."
  (Compare in constant time.)
- Platform crypto: Mac CryptoKit (`AES.GCM`, `HKDF<SHA256>`, `HMAC<SHA256>`)
  + CommonCrypto PBKDF2, as DestinationTransfer; Rust `aes-gcm`, `pbkdf2`,
  `hmac`, `sha2` already in Cargo.toml plus `hkdf` (RustCrypto, the version
  that matches `sha2 0.11`); mobile `expo-crypto` AES-GCM (systemCipher.ts)
  and `@noble/hashes` (`pbkdf2Async`, `hkdf`, `hmac`). 600 000 iterations
  take a few seconds on a phone: show progress ("Checking passphrase...").

### Envelope (AKS1)

All integers big-endian.

```
header (24 bytes)
  0   4  "AKS1"            41 4B 53 31
  4   1  version           1
  5   1  type              1 segment, 2 snapshot, 3 device
  6   1  compression       0 none, 1 raw DEFLATE (RFC 1951, no zlib or gzip header)
  7   1  reserved          0
  8   4  epoch
  12  12 nonce             12 random bytes, new for every write
body
  AES-256-GCM(dataKey, nonce, AAD, payload) || tag (16)
  AAD = header (24 bytes) || UTF-8 of the file's path below ".aktar/sync/",
        e.g. "Q2v8.../B3A1F0C2-.../s-1-0000000001.aks"
payload
  compression 0: the UTF-8 JSON
  compression 1: raw DEFLATE of the UTF-8 JSON
```

- The path in the AAD binds the group, device, epoch and seq: a file copied
  to another name or another device's folder fails to open. The epoch in the
  name must also equal the header's.
- Nonces are random per write. Every file is written once except
  `device.aks` and a retried segment (same name, new nonce); a key sees far
  fewer than 2^32 writes, so random nonces are safe.
- Opening: shorter than 40 bytes or not `AKS1` or version 0: "not a sync
  file" (ignored, logged). Version above 1, reserved not 0, or compression
  above 1: **newer**: skip the file without advancing past it and show
  "Another device uses a newer version of Aktar. Update Aktar here to
  sync everything." GCM failure, type or epoch not matching the name, a
  DEFLATE error or output over the limit: **damaged** (see "Interrupted
  and damaged files").
- **Compression**: only snapshots are compressed. Segments are small (one
  debounce batch) and compressing them next to secrets with attacker
  influenced text (a file request sender picks the file name and message)
  would let someone watching the bucket learn from sizes (CRIME-like).
  Snapshots are written rarely and hold everything, which leaves nothing
  useful to observe. Writers: Mac `NSData.compressed(using: .zlib)` /
  `COMPRESSION_ZLIB` (raw DEFLATE), Rust `flate2` (already in the tree via
  `zip`'s `deflate` feature; add it as a direct dependency), mobile `fflate`
  (`deflateSync` / `inflateSync`, pure JS; add with `pnpm expo install`).
  DEFLATE output differs between libraries, so the vectors give the
  compressed payload: apps must seal that payload to the vector's bytes and
  inflate it to the vector's JSON, not reproduce the compression.
- Limits (refuse larger, as damaged): `device.aks` 16 KiB; segment
  plaintext 1 MiB (a writer splits bigger batches into several segments);
  snapshot file 64 MiB and inflated JSON 256 MiB (inflate with an output
  cap; the vectors' test includes a 300 MB zip bomb that must be refused).
- Open and seal whole files in memory (they're bounded above); no
  streaming format like AKE1 is needed.

## Plaintext JSON

### Segment and snapshot

```json
{
  "v": 1,
  "type": "segment",
  "device": "B3A1F0C2-7D4E-4E2B-9A55-0C1D2E3F4A5B",
  "seq": 42,
  "epoch": 1,
  "at": 1796000000000,
  "covers": { "B3A1F0C2-...": 42, "0F9E8D7C-...": 17 },
  "entities": {
    "record":      [ { "id": "<record id>", "parts": { "<part>": { "u": 0, "d": "<device>", "v": ... } } } ],
    "collection":  [ ... ],
    "destination": [ ... ],
    "device":      [ ... ]
  }
}
```

- `covers` only in snapshots: for each device, the highest seq of its
  segments whose content is included (its own seq for itself).
- A segment holds the parts this device changed since its last segment
  (whole parts, not field diffs). A snapshot holds every entity the device
  knows, every part with its original stamp.
- `device`, `seq`, `epoch`, `type` must match the file's name and header;
  otherwise damaged.

### device.aks

```json
{ "v": 1, "name": "Mert’s MacBook Pro", "platform": "macos", "app": "0.28.0", "at": 1796000000000, "left": false }
```

`platform`: `macos`, `windows`, `linux`, `ios`, `android`. `left: true`
when the device turned sync off (see "Turning sync off"). Rewritten at most
once a day, and when the name, app version or `left` change. "Last seen" in
the device list is the newest `Last-Modified` in that device's folder.

### Lenient decoding (never crash, never lose other data)

- `v` above 1 in a file: treated as **newer** (skip, don't advance).
- Unknown top-level fields: ignore.
- **Unknown entity types and unknown parts are kept**: stored as raw JSON
  with their stamp, merged by the same LWW rule and written back in this
  device's snapshots. A newer app adding a part must not see it erased by
  an older device's compaction.
- **Unknown fields inside a known part's `v` are kept too**: each device
  stores the raw `v` it last applied; a local edit writes the raw object
  with the known fields overwritten.
- A part without a numeric `u` or a string `d` is skipped (the rest of the
  entity still applies). An entity without a string `id`: skipped.
- Inside `file.v`, the required fields are `objectKey`, `publicURL`,
  `destinationID`, `createdAt`; a `file` part without them is kept raw but
  the record isn't shown. Every other field: wrong type means unset.
- Ids: record and destination ids are normalized to uppercase UUIDs where
  they parse as UUIDs, else kept as they are (string compare).

## Entities and parts

### `record` (one upload)

| part | `v` | changes when |
|---|---|---|
| `file` | object below | upload, Replace File, rename/move, delete from storage, expiry sweep, trash and restore, Close / Reopen Link |
| `links` | array of short links, below | a short link is made, deleted, updated |
| `star` | `true` / `false` | library.md (its `starUpdatedAt` is this part's `u`) |
| `note` | string (empty = none) | library.md (its `noteUpdatedAt` is this part's `u`) |
| `deleted` | `{ "mergedInto": "<id>" }` or absent | removed from history (Delete for Good, Remove from History, Clear History, trash object gone, dedupe) |

`file.v` (field names as the Mac persists them, so the Mac maps 1:1):

| field | type | Mac | Windows (`history.rs`) | mobile (`repository.ts`) |
|---|---|---|---|---|
| `localFilename` | string | `localFilename` | `local_filename` | `localFilename` |
| `objectKey` | string, required | `objectKey` | `object_key` | `objectKey` |
| `publicURL` | string, required | `publicURLString` | `public_url` | `publicURLString` |
| `destinationID` | UUID, required | `destinationID` | `destination_id` | `destinationID` |
| `destinationName` | string | `destinationName` | `destination_name` | `destinationName` |
| `mimeType` | string | `mimeType` | `mime_type` | `mimeType` |
| `byteSize` | integer | `byteSize` | `byte_size` | `byteSize` |
| `createdAt` | ms, required | `createdAt` | `created_at` | `createdAt` |
| `expiresAt` | ms | `expiresAt` | `expires_at` | `expiresAt` |
| `remoteDeletedAt` | ms | `remoteDeletedAt` | (its column) | `remoteDeletedAt` |
| `replacedAt` | ms | `replacedAt` | `replaced_at` | `replacedAt` |
| `contentHash` | hex | `contentHash` | `content_hash` | `contentHash` |
| `sharePageKey` | string | `sharePageKey` | `share_page_key` | `sharePageKey` |
| `sharePageClosed` | bool | `sharePageClosed` | `share_page_closed` | `sharePageClosed` |
| `trashedAt`, `trashKey` | ms, string | same | `trashed_at`, `trash_key` | same |
| `encryptionKey`, `encryptionSalt` | base64url, hex | same | `encryption_key`, `encryption_salt` | same |
| `watchedFolderID`, `watchedFolderName` | string | same | `source` = `watchedFolder:<ID>`, `source_name` | (none today) |
| `requestID`, `requestTitle`, `requestNote` | string | same | (as stored) | `requestTitle`, `requestNote` |
| `requestedBy` | string | (none) | (none) | `requestedBy` |
| `importSource` | string (`sharex`, ...) | `importSource` | (as stored) | (none) |
| `deletionURL`, `thumbnailURL` | string | same | `deletion_url`, `thumbnail_url` | same |
| `origin` | device id that made the upload | new | new | new |
| `mirrorCopies` | array of copies (docs/mirror-destinations.md) | `mirrorCopiesJSON` | (as stored) | (as stored) |
| `fallbackFrom` | string, the primary's name | `fallbackFrom` | (as stored) | (as stored) |
| `captureId` | string (UUID), the capture in the device's captures folder (docs/capture-editor.md) | `captureId` | (as stored) | (as stored) |
| `transcriptKey`, `transcriptLang` | string (the `.vtt` key next to the file), BCP 47 tag (docs/local-transcripts.md) | same | (as stored) | (as stored) |

A field a platform has no column for is kept in the raw `v` (lenient rule)
and shown where the platform can. `origin` is set when the record is made;
records from before sync get this device's id at the first sync.
`watchedFolderID` and `requestID` only mean something on `origin`: other
devices show the label ("Watched: Screenshots") and never match their own
watched folders or requests against it.

`links` entries (from the Mac `ShortLink` model / the other apps'
`short_links` tables): `id`, `provider`, `providerName`, `providerId`,
`domain`, `shortUrl`, `targetUrl`, `createdAt`, `expiresAt`, `status`.
Click counts and `statsCheckedAt` don't travel: they change on every stats
refresh, and each device asks the provider itself. The provider's token
stays in the destination's credentials (it travels by QR transfer only).

### `tag`, `collection`

One entity per tag or collection, id = its UUID from library.md. Parts:
`info` (`v` = the fields library.md defines: `name`, `foldedName`,
`createdAt`, and for collections their order or colour if it has them) and
`deleted` (library.md's `deletedAt` row). The rules of names (length,
uniqueness by `foldedName`, limits) are library.md's; a device applying
merged data that breaks a limit keeps the data and only refuses new local
additions past it.

Same folded name, two ids (created separately on two devices): after a
merge, the older one (`createdAt`, then the smaller id) survives; the
other gets `deleted: {mergedInto: <survivor>}` and its memberships are
re-made on the survivor (new `membership` entities, fresh stamps). Every
device does this the same way, so they converge.

### `membership`

Id: `<kind>:<groupID>:<uploadID>` with `kind` `tag` or `collection`
(library.md keys memberships this way, never by their own id, so the same
tag added on two devices is one membership). One part, `state`, `v` =
`{ "removed": false }` or `{ "removed": true }` (library.md's `removedAt`).
Adding and removing are both LWW writes of `state`, so a tag added on one
device and another tag removed on another both survive; add vs remove of
the same tag: later wins. A membership whose upload or group is deleted is
ignored.

### Text in images

Not synced (library.md "Privacy": the text of a screenshot can hold
secrets). Each device reads the images it can reach, including records
that arrived by sync, through library.md's Older Uploads.

### `destination` (the directory that maps records to destinations)

`info.v = { "fp": "<fingerprint>", "name": "R2 Images", "kind": "s3" }`.
Each device writes one for each of its destinations that has records, and
again when the name or fingerprint changes. **Never** credentials,
endpoints beyond the fingerprint, or any other destination setting.

### `device`

Only `deleted` (with `v: {}`): the device was removed from the group by
another device (see "Removing a device"). Device info lives in `device.aks`.

## Merging

- Stamp order: `a` beats `b` when `a.u > b.u`, or `a.u == b.u` and
  `a.d > b.d` (plain comparison of the ASCII device ids).
- For each `(type, id, part)`: keep the part with the winning stamp.
- **Remove wins**: an entity with a `deleted` part is deleted, whatever the
  other parts' stamps; its other parts are dropped. Among `deleted` parts
  the usual LWW picks one. Tombstones are kept for good (an id and a stamp,
  about 120 bytes): without them a device that was offline long enough
  would bring deleted records back. While sync is on, library.md's 180-day
  purge of deleted tags, collections and memberships only drops the local
  rows; their `deleted` / `removed` parts stay in `sync_parts`.
- Applying a merged change to the history:
  - New record: insert (thumbnail made lazily per thumbnails.md).
  - `file` changed: update the columns. A trashed record hides as today.
  - `deleted`: remove the record and its local thumbnail. **Only the
    record**: a tombstone never deletes anything from storage (the device
    that deleted already did, or chose not to).
  - `deleted` with `mergedInto`: also redirect anything local that points at
    the old id (local API ids handed out, selection) to the survivor.
- **Hybrid clock**: a local write stamps `u = max(now_ms, lastU + 1)`, where
  `lastU` is the highest `u` this device has written or merged. Remote
  stamps more than one hour ahead of local `now` are merged as they are but
  don't raise `lastU`; the status line warns "<device>'s clock is ahead by
  about N hours; its changes may win over newer ones until it's fixed."
  This keeps an edit made after seeing another device's edit ordered after
  it even when this device's clock is a little behind.
- The vectors' `merge` cases (different parts, same part, tie, delete vs
  later edit, unknown parts/types, a membership added and later removed,
  unreadable part) must give the
  `expected` result in any input order and when applied twice.

## Destination references

Records name a destination by `destinationID`. A device resolves it:

1. A local destination with that id (ids survive QR transfer with Update
   Existing).
2. Else a local destination whose fingerprint equals the directory's `fp`
   for that id. Several: the one with the same name, else the default,
   else the first by id. Add as Copy and hand-made destinations land here.
3. Else **not on this device**.

The record keeps the original `destinationID` in sync data (resolving is a
view, so the record doesn't flap between devices).

### Fingerprint

`<kind>|<location>|<container>` (`test.mjs` `fingerprint`, vectors in
`fingerprints`):

- kind from the preset: S3 presets `s3`, `webdav`, `sftp`, `customHTTP`
  `http`, any later preset its own name.
- `s3`: endpoint trimmed, scheme removed, query and fragment removed,
  host lowercased, `:443` / `:80` removed, path percent-decoded, lowercased
  and its trailing slashes removed; any `*.amazonaws.com` host (and its path)
  becomes `amazonaws.com` (bucket names are global there, and devices often
  differ only in the regional endpoint). Container: bucket trimmed, case
  kept.
- `webdav`, `http`: as above but the path keeps its case; container empty.
- `sftp`: endpoint trimmed and lowercased, `:22` removed. Container: the
  base folder trimmed, trailing slashes removed (`/` stays `/`).

This is a new function (`destinationFingerprint`); mobile's
`comparableEndpoint` in `src/lib/thumbnails/keys.ts` stays as it is for
thumbnails.

### Records whose destination isn't here

- Shown in the Library and history greyed, with the destination's name and
  "Not on this device". Filter in the Library: **Destinations on this
  device** / **All devices** (default: all). The device filter from
  library.md (by `origin`) works on them too.
- Allowed: copy link (formatted as usual from `publicURL`, share page,
  short link, `encryptionKey` fragment), open, QR code, info, and all
  Library edits (star, note, tags, collections).
- Not allowed (disabled with "Add <destination> to this device to manage
  this file. Use Share to Another Device on <origin device name>."):
  delete, Replace File, rename/move, trash restore and delete for good,
  Close Link, short link delete, bucket thumbnails.
- Thumbnail: `thumbnailURL` when set; else, for an image or video that
  isn't encrypted, the file is downloaded from its public link (25 MB
  limit, as thumbnails.md) once, while the row is shown. Never for encrypted
  uploads (the key travels, but decrypting arbitrary files for thumbnails
  isn't worth it in v1).
- When a matching destination is added later, the rows become normal with
  no sync needed (resolving is live).

## What travels and what never does

Travels (inside the encrypted files): every history field above, share
page key and closed state, trash state, short links (without stats),
deletion URLs, encryption keys of encrypted links, Library fields
(star, note, tags, collections, memberships), destination names and
fingerprints, device names and platforms.

**Encryption keys of encrypted links travel.** Without `encryptionKey` the
other devices can't copy a working "Key in the Link" link (the key is its
fragment) or Replace File on it, which defeats the point of a shared
history. The risk is bounded: the sync files are encrypted end to end with
a key only the user's devices hold, and anyone who could read the sync
data could read the links (with their keys) anyway. For a password upload
`encryptionKey` is the derived key: it lets Replace File keep the link; the
password itself was never stored. Same reasoning for `deletionURL`.


Never travels:

- Destination credentials, tokens (short link, Cloudflare), SSH keys and
  passphrases, the local API token, the sync key or passphrase.
- Local paths: thumbnail files, failed-thumbnail markers, watched folder
  paths, outbox / offline queue items, files waiting for upload, the
  clipboard, Undo state.
- Settings of any kind (destinations, shortcuts, output templates). Moving
  destinations stays the job of QR transfer.
- Short link click counts and when stats were checked.
- Text recognized in images (library.md's text index).

## Running a sync

One sync at a time per app (a lock). Steps:

1. **Header**: GET `sync.json` (conditional with its ETag where the backend
   gives one; SFTP compares size and mtime).
   - Missing, or `id` differs from ours: first list this device's own
     folder (`.aktar/sync/<syncID>/<deviceID>/`). A real reset deletes it
     too, so if it still holds any object the storage we reach just isn't
     showing the group's header (a wrong endpoint, port or bucket, a proxy
     or CDN answering 404, a half-restored bucket): that's a storage error
     ("sync.json is missing there, but this device's sync files are still
     there. Check the destination's settings" as `<error>`), retried with
     the usual backoff, nothing wiped, sync stays on. A failed listing is a
     storage error too. Only when the folder is empty or gone: "Sync was
     reset on another device." Sync turns off here (history kept); offer
     Turn On again.
   - `epoch` above ours: "The sync passphrase was changed on another device.
     Enter the new passphrase." Sync pauses until it's entered (then
     "Rejoin after a change" below).
   - Same epoch, different `check`: the passphrase was changed twice at
     once elsewhere or the file was replaced: same prompt.
2. **List** `.aktar/sync/<syncID>/` recursively (S3 `ListObjectsV2` with the
   prefix; WebDAV `PROPFIND Depth: 1` per device folder; SFTP readdir).
3. **Clone check**: if this device's folder holds a segment with a seq above
   the last one this device wrote, another installation is writing as this
   device (the app data was copied by Migration Assistant, a backup restore,
   a copied profile). Take a **new device id**, write a full snapshot under
   it and carry on; the status says "This device now syncs as a new device
   (its data was copied from another one)."
4. **Read** other devices (skip removed ones). For device D with
   `seen[D]` = the highest seq of D merged here:
   - Needed: D's segments of the current epoch with seq above `seen[D]`.
   - If the first needed one isn't there (D compacted it away), or
     `seen[D]` is unknown (first sync): read D's newest snapshot first,
     then the segments after it.
   - First sync: read the newest snapshot of the whole group (by `at`),
     take its `covers` as `seen` for every device, then fill gaps as above.
     Reading extra is harmless: the merge is idempotent.
   - Each file: open, merge into the local store in **one transaction**,
     then advance `seen[D]`. A failure leaves `seen` where it was.
5. **Write** this device's changes: the parts marked dirty since the last
   segment go into `s-<epoch>-<seq+1>.aks` (split at 1 MiB plaintext).
   Parts edited while the write runs stay dirty. Advance seq and clear the
   flags only after the write succeeded.
6. `device.aks` if due. **Compact** if due. Clean up (below).
7. Status: "Synced just now".

### When it runs

| | Mac, desktop | iOS, Android |
|---|---|---|
| start | 10 s after launch | 3 s after the app comes to the foreground |
| interval | every 15 min while running, and on wake / network back | every 5 min while in the foreground |
| after local changes | 30 s after the last change, at most 2 min after the first | 10 s after the last change |
| by hand | Sync Now (Settings, Library toolbar status) | Sync Now, pull to refresh in Library |
| leaving | best effort flush on quit | best effort flush when going to the background |

Mobile has no background sync in v1 (no background fetch today);
unsynced changes stay dirty locally and go next time. Mac timers sit next
to the hourly/daily sweeps in `AppState.swift`; desktop next to the
startup schedules in `lib.rs`; mobile on `AppState` `active`.

Failures retry with backoff 1, 5, 15, 15... min (network errors, 5xx, 429),
reset by a success or Sync Now. Offline: "Waiting for the network".

A history on this device that can't be read or saved is such a failure too:
the run stops before anything is stamped, no deletion is written and what was
merged stays pending. What's missing from a failed read must never look like
uploads deleted here, since a deletion goes to every other device.

### A history that was replaced

The same goes for a history that isn't the one the parts were applied to. On
the Mac the history and the sync tables are two files, so one can be lost
without the other: the history's file is missing or empty and a new one is
made at launch, or an older copy is put back from a backup. What it lacks
wasn't deleted here.

- The sync tables keep the history store's own id and the highest row number
  its uploads ever had (`historyStore`, `historyLastRow` in `sync_state`).
- Before each comparison they're checked. Another id, or a lower row number:
  no part counts as applied any more (`k` is cleared) and every record, tag,
  collection and membership is pending, so the history is made again from
  the parts. Nothing is stamped as deleted; unsent changes stay unsent. What
  was deleted in the lost history and not synced yet comes back.
- No mark kept yet (synced before marks existed): the same when the history
  has no uploads at all and the parts say it had some.
- The file is gone or is another one while the app has it open: the run stops
  like one that can't read the history, until the app is opened again.

Desktop and mobile keep both in one database, so they're lost together and
the device joins as a new one.

### Bandwidth

An idle sync is two requests (header with ETag, one listing; WebDAV one
`PROPFIND` per device). Only new segments are downloaded, known by their
name; own files are never read back. Snapshots are read only on a first
sync and on a gap. At 15 minutes that's under 200 requests a day per
desktop, inside every provider's free tier. A first sync of 10 000 records
is roughly a 1-3 MB snapshot.

### Compaction

A device writes a snapshot of everything it knows when it has 200 or more
own segments since its last snapshot, or 7 days have passed since its last
one and it wrote anything since, or on demand (epoch change, clone, first
sync, its own snapshot found missing). Then:

- deletes its previous snapshot;
- deletes its own segments covered by the new snapshot that are older than
  14 days (readers that missed them fall back to the snapshot);
- may delete the folder of a device that **left** or was **removed**, once
  its own new snapshot covers that device's last segment. This is the only
  time a device deletes files in another device's folder (besides Reset
  and old epochs, below).

Self-healing: when a device's listing of its own folder lacks its latest
snapshot (a lifecycle rule or a person deleted it), it writes a new one.

### Interrupted and damaged files

- A failed write is retried with the same seq (and a new nonce): the owner
  may overwrite its own unadvanced file.
- A file that fails to open (damaged) is retried on the following syncs
  without advancing past it. When a later file of the same device opens and
  the damaged one is over an hour old, it's skipped: the reader loads that
  device's snapshot if it covers the seq, else carries on and logs the gap.
  The status shows "Some sync data from <device> couldn't be read." until
  the device writes a snapshot that covers it.
- **Newer** files are never skipped silently (status above).

## First sync on a device with history

Joining a group when this device already has history:

1. Read the group as in "Running a sync".
2. Give every local record that has no stamps yet a `file` part (and the
   Library parts it has) stamped with the hybrid clock, `origin` = this
   device.
3. **Dedupe**: alive records (no `deleted`, no `remoteDeletedAt`) on the same
   destination (same id, or same fingerprint in the merged directory) with
   the same `objectKey` are one upload. The smallest id survives and takes
   the other's parts where they win (LWW, stamps kept, so two devices doing
   this at once end up identical); the others get
   `deleted: {mergedInto: <survivor>}` with a fresh stamp. Vector `dedupe`.
   Records whose file was deleted from storage are never merged (the key
   may have been reused for another file).
4. Write a full snapshot (not segments).

Shows a progress line: "Merging 1 234 uploads from 2 devices..."

## Setting up

### Turn On

1. Pick the sync destination (eligible destinations of this device).
2. The app probes: put, get, list and delete `.aktar/sync/probe-<random>`
   (fails: "Aktar can't write to <destination>: <error>." with the
   backend's usual error wording; a read-only key can't sync).
3. Reads `sync.json`:
   - **Missing**: "Start History Sync in <destination>". Passphrase twice
     (or Suggest), the warning "Write it down. Aktar can't recover it; you'll
     need it on your other devices.", Start. Creates `syncID`, salt, epoch 1,
     writes `sync.json`, then the first sync.
   - **Present**: "Join the History Sync in <destination>". Passphrase once,
     Join. Wrong: the message above.
4. First sync with progress, then the Sync settings page.

### With a QR transfer

When the destination shared by Share to Another Device is this device's
sync destination, the share window has **Include History Sync** (on by
default; the line under it: "The other device can read your synced
history without typing the passphrase."). The transfer payload gets an
optional object (older apps ignore it; format version unchanged):

```json
"sync": { "id": "<syncID>", "epoch": 1, "key": "<base64url of dataKey>" }
```

The passphrase is never sent; the derived key is (it's what the device
would keep anyway). The receiver, after the import's review, offers "Also
turn on History Sync with this destination" (on). It reads `sync.json`,
checks `id`, `epoch` and the check value, and joins. Mismatch (the
passphrase changed since): fall back to asking for the passphrase.
destination-transfer.md gets a line for `sync` when this ships; the shared
transfer vectors stay without it.

## Managing it

### Changing the passphrase

From Settings > Sync > Change Passphrase (the current passphrase is asked
for, not taken from the stored key, so someone at an unlocked device can't
lock the owner out silently; the new one twice).

1. Sync (read everything).
2. New salt, `epoch + 1`, new keys; write own full snapshot
   `snap-<epoch+1>-<seq>.aks` and `device.aks` with the new key.
3. Write `sync.json` (new salt, epoch, check, `changedAt`); read it back;
   if another device won a simultaneous change, ask for the passphrase.
4. Delete every file of an older epoch, in all device folders. A device
   that wrote old-epoch changes in the meantime still has them locally
   (dirty or merged) and puts them into the full snapshot it writes when it
   rejoins.

Other devices: "The sync passphrase was changed on <device>. Enter the new
passphrase." **Rejoin after a change**: verify, store the new key, write a
full snapshot in the new epoch, continue. A device that never rejoins stays
paused; its files are gone, and its folder is removed with the next
compaction once it has nothing in the current epoch for 30 days.

This is also how a lost device is locked out (see below).

### Removing a device

Settings > Sync > Devices > a device's menu > Remove. Confirmation: "Remove
<name> from History Sync? Its synced history stays on your other devices.
If the device is lost or not yours any more, also change the passphrase:
otherwise it can still read sync data." with a checkbox **Also change the
passphrase** (then the change flow follows).

Writes `device` `<id>` `deleted` in this device's next segment; the
device's folder is deleted at the next compaction that covers it. The
removed device, on its next sync, sees itself removed: sync turns off
there, its history stays, the status says "This device was removed from
History Sync on <device>." Turning sync on again joins as a new device id.

### Turning sync off (this device)

Settings > Sync > Turn Off. "Turn off History Sync on this device? Your
history stays here and on your other devices." Writes `device.aks` with
`left: true` and stops. Its folder isn't deleted right away (other devices
may not have read its last segments yet); other devices remove it at a
compaction that covers it. The key, `syncID`, device id, seen-table and
stamps are deleted locally; history stays. Turning on again joins as a new
device.

Deleting the sync destination in Settings > Destinations warns first:
"<name> holds History Sync. Deleting it turns sync off on this device."

Changing the sync destination = Turn Off, then Turn On with the other one
(the history is already local, so the new group starts with all of it).

### Reset (delete sync data)

Settings > Sync > Delete Sync Data... (destructive): "Delete History Sync
data from <destination>? Sync stops on all your devices. History on each
device is kept." Deletes everything under `.aktar/sync/` (permanently, never
through the trash), then turns off here. Others see "Sync was reset on
another device."

## Hiding and protecting `.aktar/sync/`

On every platform:

- Bucket browser, its search, and the local API's object listing hide
  `.aktar/sync/`, and `.aktar/` when it only leads to hidden folders
  (thumbnails, requests, sync). Same rule shape as thumbnail folders.
- Uploads, renames and moves refuse a key under `.aktar/sync/` (path
  templates, watched folders, local API, bucket browser).
- Sync files never go through the trash; Empty Trash, expiry sweeps and
  thumbnail cleanup never look inside `.aktar/sync/`.
- Aktar's lifecycle rules are on `tmp/` and `.aktar-trash/` only, so none
  touches it. A bucket-wide expiry rule the user made would; self-healing
  covers that.
- Older Aktar versions show `.aktar/sync/` in their bucket browser. Deleting
  it there is a Reset (the other devices say so).

## Local API

No new routes in v1 (nothing to start, stop or read sync through the local
API: the CLI, Raycast and integrations have no need, and every route is
attack surface). `GET /v1/uploads` includes synced records (they're history)
with two new optional DTO fields: `origin` (device name, absent for this
device's uploads) and `destinationAvailable` (false when the destination
isn't on this device). Actions on such a record answer 409 with "This
upload's destination isn't on this device."

## Settings UI

### Mac

Settings gets a **Sync** tab (SF Symbol `arrow.triangle.2.circlepath`).

Off:

- Title "History Sync", text: "Keep your upload history, tags, notes and
  short links the same on all your devices, through your own storage.
  Everything is encrypted with a passphrase only you know." Link "How it
  works" (site page).
- Turn On... (sheet as in "Turn On").

On:

- Status line (below), Sync Now.
- "Sync destination: <name>" (Change... = Turn Off + Turn On).
- **Devices**: name, platform icon, app version, last seen; this Mac first
  as "This Mac"; menu per other device: Remove...
- Change Passphrase..., Turn Off..., Delete Sync Data... (red, at the bottom).

Library: a small status button in the toolbar (icon + "Synced 2 min ago"
on hover) that opens a popover with the status and Sync Now; the filter
(Destinations on this device / All) and greyed rows as above.

### Desktop (Windows, Linux)

Settings > Sync section with the same content (React, Fluent UI), Library
toolbar status the same. Tray menu: nothing new.

### iOS, Android

Settings > History Sync screen with the same content (Devices as a list,
swipe or long press to Remove). Library: pull to refresh syncs; status in
the list header when not "Synced".

### Status line

| state | text |
|---|---|
| ok | "Synced just now" / "Synced N minutes ago" / "Synced at 14:05" |
| running | "Syncing..." / first sync: "Merging N uploads from M devices..." |
| offline | "Waiting for the network" |
| storage error | "Can't reach <destination>: <error>. Retrying in N minutes." (header missing but this device's folder still there: `<error>` is "sync.json is missing there, but this device's sync files are still there. Check the destination's settings") |
| passphrase changed | "The sync passphrase was changed on <device>. Enter the new passphrase." + Enter Passphrase |
| reset | "Sync was reset on another device." + Turn On |
| removed | "This device was removed from History Sync on <device>." |
| newer | "Another device uses a newer version of Aktar. Update Aktar here to sync everything." |
| damaged | "Some sync data from <device> couldn't be read." |
| clock | "<device>'s clock is ahead by about N hours..." |
| clone | "This device now syncs as a new device (its data was copied from another one)." |
| destination gone | "The sync destination was removed from this device. Turn sync on again to pick another." |

## Local storage per platform

Same logical tables everywhere (Mac as SwiftData models, desktop and
mobile as SQLite tables in the history database):

- `sync_state` (one row): enabled, sync destination id, `syncID`, epoch,
  device id, next seq, last snapshot seq and time, `lastU` (hybrid clock),
  last sync time, last error, the ETag of `sync.json`. The key lives in the
  secure store, not here.
- `sync_seen`: device id, epoch, highest seq merged, snapshot seq read.
- `sync_parts`: entity type, id, part, `u`, `d`, raw JSON of `v`, dirty
  flag. Holds stamps for known parts (whose values also live in the history
  tables), whole unknown parts and entity types, and tombstones.
- `sync_devices`: id, name, platform, app, last seen, left, removed (from
  `device.aks` and listings).

Every write to history goes through the repository (Mac
`UploadRepository`, `history.rs`, `repository.ts`) and the Library store,
which stamps the changed parts and marks them dirty when sync is on. Bulk
operations (Clear History) stamp in one transaction. Remote applies don't
mark dirty.

## Privacy

In-app (under Turn On) and on the site:

"History Sync keeps your upload history the same on your devices. It
stores encrypted files in a folder named .aktar/sync in the storage you
choose; nothing goes to Aktar or anyone else. They're encrypted on your
device with a key made from your passphrase, which never leaves your
devices. They contain your history: file names, links, notes, tags,
collections, short links, and the keys of encrypted links (text found in
images stays on each device). Your
storage provider can see how many sync files there are, their sizes and
when they change, but not what's in them. If your storage is public,
anyone who finds the folder can download the encrypted files; without your
passphrase they can't read them, so choose a long one. Aktar can't recover
a forgotten passphrase: set a new one by resetting sync."

The site's privacy page gets a "History Sync" paragraph saying the same.

## Phases

1. **Mac 0.28.0**: format, crypto, merge, local tables, sync engine for
   S3, WebDAV and SFTP, Settings > Sync, Library display (greyed rows,
   filter, status), QR transfer `sync` field, hide rules, local API DTO
   fields, unit tests on the vectors, integration tests. Can ship before
   the others (a group with one Mac and nothing else is still useful as an
   encrypted history backup).
2. **Desktop 0.22.0**: Rust `sync/` module (format, merge, engine) + React
   UI, same tests; QR `sync` field; hide rules.
3. **iOS / Android 1.17.0**: TS `src/lib/sync/` + Settings screen,
   foreground-only scheduling, `fflate`; QR `sync` field (scanning the
   desktop's QR is the easiest way to join on a phone).
4. Site: changelog post, "History Sync" docs page, privacy page, feature
   list on the platform pages.

library.md's fields can ship in the same releases or later: an app that
doesn't have them yet keeps their parts raw and passes them on.

## Strings

New strings for every UI text and status above, in all 17 languages (en,
tr, de, fr, es, pt-BR, ja, zh-Hans, zh-Hant, ko, it, nl, pl, ru, uk, id,
vi): Mac `Localizable.xcstrings`, desktop via `scripts/windows_strings.json`
and `pnpm locales`, mobile locale files. "History Sync" is translated (it's
not a brand name). Passphrase wording uses each language's usual word for
a password phrase, distinct from the encrypted-link "password".

## Testing

### Unit (each app)

- `node docs/sync/test.mjs` passes and leaves `vectors.json` unchanged.
- Keys: `masterKey`, `dataKey`, `check`, `checkEpoch2` from
  `vectors.keys`; the three `normalize` inputs give one key; length 17.
- Envelopes: seal each vector's `payload` with its nonce and path, compare
  `hex`/`sha256`; open each, inflate the snapshot, compare to `plaintext`.
- Every `refused` case gives its error (`damaged`, `newer`, `notAktar`);
  a wrong key gives `damaged`; the inflate cap refuses a 300 MB bomb.
- Fingerprints: every `fingerprints` entry.
- Merge: every `merge` case, in both orders and twice; dedupe vector.
- Lenient decoding: unknown fields, parts and entity types survive a
  read, local edit and snapshot write unchanged.
- Hybrid clock, clone detection, gap fallback, the size limits.

Commit `vectors.json` with a `.gitleaksignore` entry if gitleaks flags the
test keys (it did for the share page vectors).

### Integration (two instances, one machine)

Two app instances with separate data folders (a test-only data-folder
override on each platform) against MinIO (S3), `rclone serve webdav` and
`rclone serve sftp`:

- Create on A, join on B; wrong passphrase on B; join via QR `sync` field.
- Upload on A appears on B; tag on A + note on B (both kept); same part on
  both (later wins); delete on A vs later edit on B (deleted).
- Clock skew: one instance with a fake clock +2 days / -2 days; hybrid clock
  ordering, the warning.
- Offline edits on both, then reconnect.
- Interrupted writes: kill during a PUT; a truncated and a bit-flipped
  segment put in by hand; a WebDAV temp file left behind.
- Compaction: 250 segments, deleted segments, B catching up through the
  snapshot; own snapshot deleted by hand (self-heal).
- Passphrase change on A while B is offline; simultaneous changes on A and
  B; remove device; turn off and on; reset; clone (copy A's data folder to
  C).
- Hand-made destinations with different ids on the same bucket (fingerprint
  match), records of a destination B doesn't have (greyed, actions
  disabled), adding it later.
- A file with `v: 2` and one with version byte 2 (newer status, nothing
  lost).
- Scale: 10 000 records first sync (time and memory), idle sync request
  count.

### Cross-platform

Mac, Windows (aktar-win), Linux VM and the Android emulator / iOS simulator
in one group against MinIO; then R2 for real. Device QA: phone joining
through the desktop's QR code, sync after the app comes back to the
foreground, PBKDF2 time on an older phone.

## Not in v1

Background sync on mobile (BGAppRefresh, WorkManager), syncing settings or
destinations, syncing text recognized in images, sharing a group
between people, recovering a forgotten passphrase, a sync history / undo, syncing local thumbnails (bucket
thumbnails already cover devices that share a destination).
