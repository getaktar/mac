# Trash

Deleting an upload moves it to a trash folder in the same bucket instead of
removing it, for 30 days. It can be restored from there with the same link.
Nothing is kept on a server: the trash is a prefix in the user's own bucket,
emptied by the bucket's lifecycle rule (or by the app when the key can't set
one). Every platform (Mac, desktop, mobile) does the same; this file is the
spec they follow.

## Setting

Per destination: **Trash** (`trash` in destinations.json and the destination
transfer payload; `false` turns it off, absent or `true` is on). Default on,
for new and existing destinations. Older apps ignore the key.

Setting copy (en): "Keep Deleted Files for 30 Days" / "Deleted files go to a
trash folder in your bucket first, so you can restore them with the same
link." Localize with the app's other strings.

## Where deleted files go

`.aktar-trash/<yyyy-MM-dd>/<original key>`, the date being the day of the
delete (UTC). Example: `2026/12/x7Kp2.png` deleted on 2026-12-04 goes to
`.aktar-trash/2026-12-04/2026/12/x7Kp2.png`. The original key keeps its
`tmp/{N}d/` part, so the original path can always be read back from the
trash key. The move is the backend's `move` (a rename where the storage has
one, otherwise copy + delete), so WebDAV and SFTP work the same way.

A key under `aktar-limited/` (Aktar Edge's download limits) never goes to
the trash: it's deleted for good from every delete path, see
docs/aktar-edge.md, E2.

What goes to the trash: the file itself and, when it has one and no other
history record still uses it, its share page (`.html`, same rule as today's
page delete), and its captions (`<file>.vtt`, docs/local-transcripts.md),
which come back with a restore. A gallery that lists the file is written again
without it, and goes to the trash with its last file (share-pages.md, "When a
file of a gallery is deleted"). Bucket thumbnails are deleted as today (they're remade on
restore). Short links aren't touched: while the file is in the trash they
lead to a 404, after a restore they work again.

What goes through the trash (when the destination has it on):

- Delete in the Library / history (one or many), and in the menu bar panel.
- Delete in the bucket browser (files; a folder delete moves each file).
- Watched folders deleting a file from the bucket because its local copy was
  deleted.
- The local API's `DELETE /v1/uploads/{id}` and
  `DELETE /v1/destinations/{id}/objects`, so the CLI and Raycast too.

What doesn't: Undo right after an upload (the upload is withdrawn, as if it
never happened), Replace File (the old bytes are overwritten), Delete after
(the bucket's own expiry), closing a file request, and anything already under
`.aktar-trash/` (deleting from the Trash view deletes for good).

## Emptying

When the destination has Trash on, the app makes sure the bucket has this
lifecycle rule, next to the expiry rules and with the same merge rules (the
bucket's other rules sent back exactly as they came, nothing written when
it's already there, read back afterwards):

```xml
<Rule>
  <ID>aktar-trash-30d</ID>
  <Filter><Prefix>.aktar-trash/</Prefix></Filter>
  <Status>Enabled</Status>
  <Expiration><Days>30</Days></Expiration>
</Rule>
```

Removing Aktar's expiry rules leaves this one in place, and the expiry merge
keeps it (its ID isn't one of the expiry IDs).

It's set up when Trash is turned on or a destination with Trash on is saved
or imported, the same moment the expiry rules are set up. When the key can't
manage lifecycle rules (`lifecycleNotAllowed`, an R2 "Object Read & Write"
token for one), or the storage has none (WebDAV, SFTP, MinIO without ILM),
the form shows under the toggle: "This key can't set a lifecycle rule, so
Aktar empties the trash itself while it's running." and the app sweeps:
at launch and once a day while running, it deletes `.aktar-trash/<date>/`
folders whose date is more than 30 days ago, for each destination with Trash
on and no rule in place. A trash folder whose name isn't a date is left
alone.

## Restoring

The Trash view (Mac: Library sidebar, under Requests; desktop: Library;
mobile: Library tab) lists, per destination with Trash on, what's under
`.aktar-trash/`: the original key's file name, its folder, the delete date,
size, and "Deleted for good in N days" (30 minus the days since the delete
date, at least 0). Newest first. Selecting several is allowed.

Actions:

- **Restore**: moves the object back to its original key. If something is
  already at that key, it asks "A file named <name> is already there.
  Restore it as <name-2.ext>?" and restores to the first free
  `<base>-<n>.<ext>` (the link then changes; say so). A restored share page
  goes back too, if it's in the same trash folder, and the file is back in
  its place in the galleries it left. The history record comes
  back: records are kept with `trashedAt` and `trashKey` while in the trash
  (hidden from the Library and the local API's uploads list), and a restore
  clears both. A file deleted from the bucket browser (no record) is restored
  without a record. Bucket thumbnails aren't made again in v1 (the Library
  keeps its local ones; the bucket browser shows the file without one).
- **Delete for Good** (confirm: "Delete <n> files for good? This can't be
  undone."): deletes the objects, with their own share pages and captions;
  their records are removed. A gallery's page goes with the last of its
  uploads (share-pages.md, "Deleted for good from the trash").
- **Empty Trash** (same confirmation with the count): every object under
  `.aktar-trash/` of that destination.

A record whose trash object is gone (the 30 days passed, or it was emptied on
another device) is removed the next time the Trash view lists that
destination.

A record that came by history sync can have another device's id for the same
storage (history-sync.md, "Destination references"). Deleting, listing and
restoring go by the storage it resolves to, not by the id alone.

## Bucket browser and local API

The bucket browser hides `.aktar-trash/` (other dot folders still show). The local
API's object listing hides it too; `GET /v1/uploads` leaves out trashed
records. No new local API routes in v1.

## Destination transfer

`trash: false` is sent when off; nothing when on. Decoders treat anything but
`false` as on.

## Not in v1

Making bucket thumbnails again after a restore, trash for galleries as a unit (each file goes on its own; the gallery page is
trashed with its last file), a trash size or count limit, restoring to a
different destination, a Trash view in the CLI or Raycast.
