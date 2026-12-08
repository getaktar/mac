# Copies to other destinations and fallback

A destination can send a copy of every upload to other destinations
(**mirrors**, for a backup) and can name another destination to use when
its own upload fails (**fallback**). Mac, desktop and mobile do the same;
this file is the spec they follow.

## Settings

Two optional fields in destinations.json (older apps ignore them):

- `mirrors`: array of destination ids (strings, the ids in the same file).
  "Also Copy To" in the destination form, a multi-select of the other
  destinations. At most 3.
- `fallback`: one destination id. "If an Upload Fails, Use" picker:
  None (default) or another destination.

Rules, checked when saving and again at upload time (a destination may have
been deleted since):

- A destination can't name itself, and the fallback can't also be a mirror.
- Ids that no longer exist are dropped silently on load.
- Mirrors and fallback are not followed further: the fallback's own
  fallback and mirrors, and a mirror's own mirrors, are ignored for this
  upload. So there are no chains and no loops.
- Encrypted destinations (`encryption` set) can only mirror to and fall back
  to encrypted destinations; the form hides the others and says why: "Only
  destinations that encrypt too can hold copies of encrypted files."
- Mirrors must be destinations that take keys (`capabilities.keys`): the
  copy's key comes from the mirror's template. Custom uploaders and Immich,
  where the service names the file, can be a fallback but not a mirror.
- Deleting a destination drops it from every other destination's `mirrors`
  and `fallback` at once. An Update Existing import keeps the destination's
  own `mirrors` and `fallback`.
- The destination transfer (QR) payload and ShareX/other imports don't carry
  `mirrors` or `fallback` (they are local ids).

Form footer copy (en): "Copies keep the same file in more places. The link
you get is always the first destination's. If an upload fails, the fallback
destination takes it and you get its link instead."

## Upload flow

1. Upload to the primary as today.
2. If it fails and a fallback is set, upload the same input to the fallback
   with the fallback's own settings (path template, image processing, share
   page, short link, hooks). This happens for any failure except: the user
   cancelled; the file was refused by a rule (size, type, before-upload
   script); the upload was a Replace File (it must stay on its key). No
   fallback for file requests, Share Once and gallery edits either.
   While the device is offline there's no fallback: the upload waits for
   the network as before. Online, a failure the app would otherwise retry
   later (a 5xx, a timeout) does go to the fallback. A watched folder's
   file falls back too.
   - "Delete after" carries over only when the fallback has the lifecycle
     rule for that duration; otherwise the fallback's upload is kept.
   - The record belongs to the fallback destination and gets
     `fallbackFrom: <primary destination name>`.
   - The user is told: notification / toast "Uploaded to {fallback} because
     {primary} failed: {error}". The link copied is the fallback's.
   - If an instant link was already copied for the primary (capture and
     instant links), the clipboard is replaced with the fallback's link only
     if it still holds the primary's link, as Retry does today.
   - Fallback fails too: the upload fails with the primary's error and a line
     "The fallback {name} failed too: {error}". The upload goes back to the
     primary, so Retry starts there (and may fall back again).
3. After the upload (to the primary or the fallback) succeeds, copy the
   final bytes (after image processing, watermark, conversion, i.e. what was
   uploaded) to every mirror of the destination that took it (primary's
   mirrors, or for a fallback upload the primary's mirrors minus the
   fallback). The key comes from the mirror's own path template; nothing
   else of the mirror's settings applies (no share page, short link, hooks,
   image processing, thumbnails in the bucket). A key the template makes
   without a unique part (`{uuid}`, `{short}`...) is numbered when taken
   ("name 2.png"), as uploads are. Encrypted uploads copy the encrypted
   bytes under the same random key (`e/...`) as the primary, so the same
   key fragment opens them.
   - Mirrors run in the background, after the link is copied, one at a time
     per upload, and never delay or fail the main upload.
   - Each copy is recorded on the record as `mirrorCopies`:
     `[{ "destinationId", "destinationName", "objectKey"?, "url"?,
         "status": "done"|"failed"|"pending", "error"? }]`.
     `objectKey` is set on the first try and kept for retries; `url` once
     the copy is there.
   - The bytes wait in the app's data folder until no copy is pending (Mac:
     `Application Support/Aktar/Mirrors/<record id>/file`, a clone of what
     was sent); folders no pending record needs are removed on start.
   - A failed copy: the Library shows "1 copy failed" on the record with
     **Retry Copies**. Pending copies left when the app quits are retried
     on the next start (from the local file if it still exists; otherwise
     downloaded from the record's own destination, else marked failed with
     "The original file is gone.").
4. Folder uploads, galleries and multipart uploads mirror every file the
   upload wrote (the ZIP, or each file of a kept folder structure). Share
   pages and gallery pages are not mirrored, only the uploaded files. A kept
   folder structure goes under the mirror's own folder prefix (its template
   applied to the folder name, as for the primary) plus each file's path in
   the folder. A reused link (the same file uploaded before) makes no copy.

## Delete, Trash, Replace

- Deleting a record whose `mirrorCopies` has done copies asks
  "Also delete the copies on {names}?" with **Delete Copies Too** (default)
  and **Keep Copies**. With Trash on for a mirror destination, its copy goes
  to that destination's trash; restore restores only the primary. Copies
  that can't be deleted are reported in a notification; the upload itself
  is gone by then.
- Where nobody can be asked, the default applies: the local API's
  `DELETE /v1/uploads/{id}` deletes the copies too, and so does Undo (it
  takes the whole upload back). Deleting a watched folder's file does too.
- Replace File replaces the primary and then the copies at their keys.
- Expiring uploads (`expiryDays`, Delete after): copies follow the mirror
  destination's own rules; nothing extra.

## Library, History Sync, local API

- Record detail: a "Copies" row listing each mirror destination with its
  status and link (Copy / Open), "N copies failed" with **Retry Copies**
  when any failed, and "Uploaded to {fallback} because {primary} failed"
  when `fallbackFrom` is set.
- History Sync carries `mirrorCopies` and `fallbackFrom` as optional fields
  (older apps keep them untouched or drop them; they are informational).
- Local API upload objects add `"fallbackFrom"` when used and
  `"mirrors": [{ "destination", "destinationId", "status" }]` with the state
  at response time (usually pending right after an upload); both are
  omitted when there are none. The Mac adds them to every upload object
  (lists too), not only upload responses.

## Tests

- fallback used on a server error, not used on cancel / rule refusal /
  Replace File;
- self / fallback-as-mirror / deleted ids rejected or dropped;
- mirror key from the mirror's template, bytes equal the uploaded bytes;
- failed copy recorded, Retry Copies works, pending copies resumed;
- delete with and without the copies.
