# Bucket cleanup: duplicates, orphans, large files

A **Clean Up…** view for a destination's bucket finds duplicate files, files
no history knows about, history records whose files are gone, and the
largest files, and deletes what the user picks. Mac, desktop and mobile do
the same; this file is the spec they follow.

## Where

- Bucket browser toolbar: **Clean Up…** for the destination being browsed.
- Mac / desktop: a window; mobile: a screen pushed from the bucket browser.
- Only for destinations whose backend can list (S3, WebDAV, SFTP, FTP/FTPS,
  local folder, GitHub). Hidden for custom HTTP uploaders, Imgur, Immich,
  Nextcloud shares, pCloud, and SCP: SCP has no listing (its capabilities say
  `list: false`), so there is nothing to scan.

## Scan

**Scan** lists every object of the bucket (all prefixes, through the
backend's list, the same listing the bucket-wide search uses), with a
progress count and Cancel. Skipped while scanning:

- `.aktar/` (request pages, gallery data), `.aktar-trash/`;
- the destination's bucket thumbnail prefix when thumbnails are in the
  bucket;
- share page files (`<key>.html`, `<key>.gallery.html`, and a closed link's
  `.closed` copy) whose file is still there or that belong to a known record
  (they are found again under Orphans only when their file is gone). Other
  sections never count page files.

Only S3 listings carry an ETag; the other kinds give none, so their size
groups always start as "same size, not checked".

The results are kept until the view closes; **Rescan** starts over.

## Sections

### Duplicates

Groups of two or more objects with the same content:

- Same size and same ETag, when the ETag is a plain MD5 (32 hex, no `-N`
  multipart suffix): **identical**.
- Same size but no usable ETag (multipart ETags, WebDAV/SFTP/FTP without
  hashes): **same size, not checked**. **Check** downloads both (only when
  each is at most 200 MB) and compares SHA-256; groups that differ are
  removed, equal ones become identical. Records' `contentHash` is used when
  a record points at the key, saving the download. Files that couldn't be
  hashed (over 200 MB, or the download failed) stay together as "same size,
  not checked" when two or more are left; files that match nothing else
  leave the results.
- In a size group where every object has a plain MD5, the MD5s decide alone
  (a group of different MD5s is not shown). Groups are sorted by the space
  they waste (size times extra copies).
- Zero-byte objects are not grouped.

Each group shows its keys, sizes, dates and whether a history record uses
each key (with its file name). **Select All but Newest** (per group and for
all groups) selects the others for deletion; a key used by a record is never
preselected, and if every key in a group is used, nothing is.

### Not in history (orphans)

Objects that no history record on this device knows: not a record's
`objectKey`, `sharePageKey` (+ `.html`/`.gallery.html`), thumbnail, trash key
or mirror copy key, counting records that came by History Sync. Note above
the list: "Files uploaded by other apps, by other devices without History
Sync, or before you installed Aktar show here too. Check before deleting."
Nothing is preselected.

### Missing files

History records for this destination whose object is not in the listing
(and not trashed or deleted already: `trashedAt` or `remoteDeletedAt` set). Action: **Remove from History** for
the selected records (no bucket call).

### Largest files

The 100 largest objects, biggest first, with size, date and record name.
Total size of the listing at the top ("2,431 files, 18.4 GB").

## Delete

**Delete Selected…** confirms with the count and total size
("Delete 14 files (1.2 GB)?"). It goes through the app's normal delete path:
to the trash when the destination has Trash on (docs/trash.md), else a real
delete; records that point at the deleted keys are marked deleted as when
deleting from the bucket browser (on the Mac: with Trash on they go to the
trash with the file; without it they leave history, their thumbnails and
short links are cleaned up, as the bucket browser's Delete does). Keys of
deleted files no longer count as used by a record. Deleted objects leave the results; errors
are listed per key and the rest go on.

## Tests

- duplicate grouping (plain ETags, multipart ETags, zero bytes, hash check);
- orphan detection with share pages, thumbnails, trash and mirror keys;
- missing files;
- Select All but Newest never selects a key used by a record.
