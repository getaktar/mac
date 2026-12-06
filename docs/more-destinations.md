# More destinations

Aktar uploads to S3, WebDAV, SFTP and custom uploaders
(storage-backends.md, custom-uploaders.md). This spec adds the rest of
what people asked for: FTP, FTPS and SCP servers, and six ready-made
destinations: Imgur, Nextcloud, a GitHub repository, Immich, pCloud and a
local folder (which also covers iCloud Drive and a mounted NAS share).

Releases: Mac 0.28.0, desktop (Windows and Linux) 0.22.0, phone app
(iOS and Android) 1.17.0. The three follow this spec the same way, so
destinations.json, the credential entry and QR transfers stay
interchangeable.

## Phases

1. **Mac 0.28.0**: everything below. The FTP core and the SCP code are
   written in the desktop repo first (it's their source of truth, as for
   the SFTP core) and copied to the Mac repo, but the Mac ships first.
2. **Desktop 0.22.0**: the same, with the Rust cores used directly and
   the React forms.
3. **Phone app 1.17.0**: everything except the local folder. iOS goes
   through the Rust cores (one XCFramework), Android through Kotlin (sshj
   for SCP, Apache Commons Net for FTP and FTPS). CLI and Raycast learn the
   new `kind` values in the same week.

QR transfer format 4, the local API kinds and the imports ship with each
platform's phase; nothing in a later phase changes the JSON of an earlier
one.

## Summary

| preset | kind | display name | platforms | QR format |
|---|---|---|---|---|
| `ftp` | `ftp` | FTP | all | 4 |
| `ftps` | `ftp` | FTPS | all | 4 |
| `scp` | `scp` | SCP | all | 4 |
| `nextcloud` | `webdav` | Nextcloud | all | 4 |
| `github` | `github` | GitHub Repository | all | 4 |
| `immich` | `immich` | Immich | all | 4 |
| `pcloud` | `pcloud` | pCloud | all | 4 |
| `localFolder` | `local` | Folder | Mac, Windows, Linux | never sent |
| `customHTTP` with `uploadProvider: "imgur"` | `http` | Imgur | all | 3 |

As before (storage-backends.md, "The destination's kind"), the kind is
told by the preset. Every new preset is unknown to Mac 0.27.x, desktop
0.21.x and phone 1.16.x, so they keep such a destination as raw JSON,
write it back untouched and don't list it (phase 0 of storage-backends.md).
Imgur is the exception on purpose: it's a custom uploader with a provider
id, so 0.27.x apps read and use it as a plain custom uploader.

Nextcloud gets its own preset although its kind is `webdav`, because its
links come from the share API: an older app would read it as plain WebDAV
and make links from an empty Public Base URL.

### Shared changes

**Upload records** gain one optional object, kept in history, returned to
paired local API clients like `deletionURL`, never put in notifications:

```
remote {
  id: String?,       // GitHub blob sha, Immich asset id, pCloud file id
  linkId: String?,   // Nextcloud share id, Immich shared link id, pCloud link id
  created: Bool?     // Immich: false when the server already had the asset
}
```

**Capabilities** (storage-backends.md, "Capabilities") gain two:

| capability | meaning | false for |
|---|---|---|
| `keyLinks` | a file's link can be made from its key with no request (`publicBaseURL` + key) | Nextcloud with share links, Immich, pCloud, a custom uploader, a local folder without a Public Base URL |
| `exists` | the app can ask whether a key is taken, cheaply and reliably | SCP without shell commands, Immich, a custom uploader |

Where `keyLinks` is false, the link is the one stored with the upload
(`publicURL` in the record); the bucket browser's Copy Link asks the
backend (`link(for: key)`, a request) and shows a spinner. Share pages,
galleries, encrypted links and text pages need `keyLinks`, since a page
links to files next to it. Where `exists` is false: no "Already
uploaded" check against the storage, no numbered names (a taken name is
overwritten only with Replace File, otherwise the upload uses a random
suffix), short keys use the long random form.

The backend interface gains `link(for key) -> URL` (async; `publicURL`
for kinds with `keyLinks`) and `deleteUpload(record)` (uses `remote`
where the kind needs it; the default is `delete(key)`).

**Trash** (trash.md) needs `keys` and either `copy` or `rename`; where
they're missing the Trash toggle is hidden and deleting is final.

**Credentials** keep the `StorageCredentials` JSON. Per preset below:
`accessKeyId` (user name or login), `secretAccessKey` (password, key,
token), `keyPassphrase` (SSH keys). Keychain on the Mac, Credential
Manager on Windows (chunked over 2400 bytes as for SFTP), the Secret
Service keyring on Linux, expo-secure-store on the phone.

## FTP and FTPS

Presets `ftp` ("FTP") and `ftps` ("FTPS"), kind `ftp`. They work with any
FTP server: vsftpd, ProFTPD, Pure-FTPd, FileZilla Server, IIS, shared web
hosting (cPanel, Plesk), NAS boxes, `rclone serve ftp`, usually with a web
server serving the same folder for links.

### Fields

| field | FTP / FTPS |
|---|---|
| `endpoint` | `host`, `host:port` or `[v6]:port`; port 21 when left out (990 for implicit FTPS) |
| `bucket` | base folder, absolute (`/public_html/files`) or relative to the login folder; empty is the login folder |
| `region`, `forcePathStyle` | `""`, `false` |
| `publicBaseURL` | required (FTP has no links), as for SFTP |
| `objectPathTemplate` | as for S3 |
| `ftpsMode` (new, `ftps` only) | `"explicit"` (default: `AUTH TLS` on the normal port) or `"implicit"` (TLS from the first byte, port 990) |
| `tlsCertFingerprint` (new, `ftps` only, optional) | the server certificate trusted on first use, see "Certificates" |

Credentials: `accessKeyId` user name, `secretAccessKey` password.
Anonymous FTP is user `anonymous` with any password.

Form: Server, Folder, User name, Password, (FTPS) Encryption: Explicit /
Implicit, Public Base URL, path template. Bucket, region, access keys and
path style are hidden. A plain `ftp` form shows one line under Password:
"FTP sends your password and files unencrypted. Use FTPS or SFTP if the
server offers them." Plain FTP isn't blocked: the user picked it next to
FTPS and SFTP, and it's common on a home network.

### Connecting

- TCP connect timeout 15 s; each reply may take 60 s; a data connection
  idle for 60 s fails the transfer.
- Implicit FTPS starts TLS at once. Explicit FTPS sends `AUTH TLS` right
  after the greeting; a server that refuses it fails with "This server
  doesn't offer FTPS. Use FTP, or turn on TLS on the server." Aktar never
  falls back to plain FTP for an `ftps` destination.
- After TLS: `PBSZ 0`, `PROT P` (data connections encrypted too; a server
  that refuses `PROT P` fails the same way, Aktar doesn't send files in
  clear over FTPS).
- `USER` / `PASS`, then `FEAT`. `OPTS UTF8 ON` when `FEAT` lists `UTF8`.
  `TYPE I` always: suppaftp starts in ASCII mode, and an ASCII `STOR`
  rewrites line endings.
- Data connections: passive only. `EPSV` when the control connection is
  IPv6 or `FEAT` lists `EPSV`, else `PASV`. The address in a `PASV`
  answer is ignored and the control connection's peer address is used
  with the announced port (suppaftp `set_passive_nat_workaround(true)`;
  on Android the same by hand). This fixes servers behind NAT that
  announce a private address, as FileZilla does, and means a server can't
  point Aktar's data connection at another host. Active mode isn't
  offered (it fails behind NAT and on phones); ShareX accounts with
  `IsActive` are imported as passive with a note.
- TLS on data connections reuses the control connection's TLS session
  (the same rustls `ClientConfig` and its session store). vsftpd
  (`require_ssl_reuse=YES`, its default) and FileZilla Server refuse data
  connections that don't. See "Not verified".

### Certificates

FTPS checks the server's certificate against the system's roots and the
host name (rustls-platform-verifier on the Mac, Windows and Linux, the
same through the iOS framework; Android's default `X509TrustManager` and
endpoint checking).

A certificate that fails (self-signed, unknown issuer, wrong name,
expired) is trusted on first use like an SSH host key: Test Connection
shows "The server's certificate isn't trusted by this device
(SHA256:...). Trust it?" with the reason and the fingerprint (SHA-256 of
the leaf certificate's DER, `SHA256:` + unpadded base64, as for host
keys), and saving the form stores it in `tlsCertFingerprint`. After that:

- the stored certificate is accepted whatever its name, issuer or dates;
- a different certificate that passes the system check is accepted too
  (a server that moved to Let's Encrypt keeps working), and the stored
  fingerprint is left alone;
- a different certificate that fails the check is refused before
  `USER` is sent: "The server's certificate has changed (SHA256:...). If
  you expected this, run Test Connection again and save." Test Connection
  then shows the saved and the new fingerprint and takes the new one into
  the form, as for SSH.

Uploads never trust a certificate on their own: an `ftps` destination
without `tlsCertFingerprint` whose certificate fails the check fails with
"The server's certificate isn't trusted. Run Test Connection to review
it." (unlike SSH, where the first upload may trust the key, because a
form save always runs before an FTPS upload can). The fingerprint isn't a
secret: it travels in QR transfers and destinations.json.

Client certificates (ShareX's `FTPSCertificateLocation`) aren't
supported.

### Operations

Paths are `<Folder>/<key>`, `/`-separated, never `..`, as for SFTP.

| operation | FTP |
|---|---|
| upload | `MKD` each missing parent (550 / 521 for one that exists is fine; a later `STOR` failure says which), `STOR <dir>/.<name>.aktar-part` streamed, then `RNFR` part, `RNTO` target. When `RNTO` is refused because the target exists (IIS, some NAS servers) and overwriting is meant (Replace File, the same name again), `DELE` target, then `RNTO` again. The part file is removed (`DELE`) on failure or cancel |
| put (pages, thumbnails) | same, from memory |
| get / download | `RETR` |
| delete | `DELE` (550 counts as done); a folder key with `RMD` only when empty |
| exists / info | `MLST` when `FEAT` offers it, else `SIZE` + `MDTM`; 550 is missing |
| list | `MLSD` when offered, else `LIST` parsed (Unix `ls -l` and DOS/IIS formats); one page; `.`, `..`, `.*.aktar-part` left out |
| listRecursively | `list` on each subfolder in turn |
| copy | through the app (download and upload streamed, part-file rule); FTP has no server-side copy |
| move | `RNFR` / `RNTO` (capability `rename`), with the same short link rule as SFTP |
| createFolder | `MKD` with parents |
| publicURL | `publicBaseURL` + key |

Capabilities: `keys`, `exists`, `keyLinks`, `list`, `copy`, `rename`,
`bucketThumbnails`, `sharePages` yes; `conditionalWrites` no (`MLST`
then `STOR` isn't atomic, so short keys check first, as for WebDAV);
`multipart`, `temporaryLinks`, `expiryRules`, `fileRequests`,
`cloudflareSetup` no. Files of any size go in one streamed `STOR`.

### Connection pool

FTP can't run two transfers on one control connection, and many servers
allow only a few connections per address (vsftpd and shared hosting often
2 to 4). So: up to 2 control connections per server, port, user, secret
and TLS mode, shared by all destinations that match; a third operation
waits. A connection idle for 60 s is closed with `QUIT`; one idle for
more than 30 s gets a `NOOP` before reuse and is replaced if that fails
(servers drop idle control connections, often after 300 s, some sooner).
No keepalive is sent during a transfer (some servers answer `NOOP`s out
of order then).

### Errors and retries

Same wording family as SFTP: "Could not sign in. Check your user name
and password." (530), "Folder not found on the server (<path>). Check the
Folder." (550 on the base folder), "Not allowed to write here." (550 /
553 on `STOR` or `MKD`), "The server is out of space." (552, 452),
"<host> refused the connection. Check the server and port.", "<host>
didn't answer in time.", "<host> couldn't be found. Check the server
name.", "The server couldn't open a data connection. Check that passive
mode is allowed through its firewall." (425 or a data connect timeout),
"Too many connections to this server. Try again in a moment." (421 at
login). Network errors, 421, 425, 426, 450 and 451 are retried with the
S3 backoff; 530, 550, 552, 553 are not.

### Test Connection

1. Connect (shows "Encrypted (TLS 1.3)" or "Not encrypted", and for FTPS
   the certificate check or the trust question above).
2. Sign in.
3. Check the folder (`MLST`, or `CWD` and back).
4. Test upload, public link check and delete, with the same result lines
   as S3. A refused test upload reads as "can read but can't write".
5. A line for passive mode when the data connection failed: the server
   address it announced and the one used.

### Libraries

- **Mac, desktop, iOS**: a new crate `aktar-ftp-core` in the desktop repo
  (`crates/ftp-core`, source of truth, unit tests and live tests), on
  `suppaftp` with features `tokio` and `tokio-rustls-ring` (ring, no
  aws-lc, like russh), plus `deprecated` for implicit FTPS
  (`connect_secure_implicit` is behind it). `rustls-platform-verifier`
  for the system check, wrapped in a verifier that knows the stored
  fingerprint. The core holds paths, the pool, the operations, part
  files, retries and error kinds; the desktop's `storage/ftp.rs` is a
  thin adapter, as `storage/sftp.rs` is.
- The Mac keeps an exact copy in `rust/ftp-core`;
  `scripts/sync-sftp-core.sh` copies and checks both cores (its name
  stays, so `release.sh` and CI don't change). `rust/aktar-sftp-ffi`
  exports the FTP client too (one static library and one XCFramework:
  two Rust libraries would each carry a Tokio runtime and clash on
  symbols). Swift gets `FtpClient` next to `SftpClient`, with the same
  progress, cancel and error shapes; `FTPBackend.appError` words the
  errors.
- **Android**: Apache Commons Net (`FTPClient`, `FTPSClient(isImplicit)`),
  in the existing native module (`modules/aktar-sftp`, Kotlin), with
  `setFileType(BINARY_FILE_TYPE)`, `execPBSZ(0)`, `execPROT("P")`,
  `enterLocalPassiveMode()`, `setUseEPSVwithIPv4` as above, connect,
  control-reply and data timeouts as above, and a trust manager that
  applies the fingerprint rule.

## SCP

Preset `scp` ("SCP"), kind `scp`. For SSH servers that offer `scp` but
not the SFTP subsystem: older NAS boxes and routers, `scponly`-style
accounts, some embedded systems. Where SFTP works, the form says so
("This server also offers SFTP, which can list and delete files. Use
SFTP?", shown when Test Connection finds the SFTP subsystem).

### Fields and credentials

Exactly as SFTP: Server, Folder, User name, Password or Private Key, Key
Passphrase, Public Base URL (required), path template; `sshHostKey`
trusted on first use with the same rules and messages. One new optional
field, `scpCommands` (Bool), set by Test Connection: whether the server
runs the few POSIX shell commands below. Missing means `false`.

### How it works

The SSH connection, host key check and authentication are the SFTP
core's: `connect` is split into "connect and authenticate" (shared) and
"open the SFTP subsystem" or "open an exec channel". The pool is the same
one (server, port, user, secret), so an SCP and an SFTP destination on
the same server share a connection.

Upload (the classic SCP protocol, which every `scp` binary still speaks
on the server side):

1. Exec `scp -r -t '<Folder>'` (POSIX single-quoted; a `'` in a path is
   written `'\''`). An empty Folder is `.`.
2. For each parent segment of the key, `D0755 0 <name>\n` (an existing
   folder is fine), then `C0644 <size> <name>\n`, the bytes streamed,
   `\0`, then `E\n` per folder. Each step waits for the `\0` answer; `\1`
   or `\2` + message is the server's error, shown as it is.
3. Names with a newline, or a key with `..`, are refused before
   connecting.

With `scpCommands`:

- the file is sent as `.<name>.aktar-part` and moved with exec
  `mv -f -- '<part>' '<target>'` (`mv` without `-f` and a prior
  `test -e` when not overwriting);
- delete is `rm -f -- '<path>'`, exists/info is
  `stat -c '%s %Y' -- '<path>'` (GNU) falling back to `ls -ln`, and
  createFolder is `mkdir -p --`;
- a failed or cancelled upload removes the part file.

Without `scpCommands` the file is written in place (SCP has no rename), a
failed upload may leave a partial file, and delete isn't possible:
deleting an upload removes the record and says "This server doesn't let
Aktar delete files. The file is still on the server." (one confirm, as
for a custom uploader without a deletion URL).

get / download (previews through the destination): exec
`scp -f '<path>'`, the sink side of the same protocol.

Capabilities:

| capability | `scp` with commands | without |
|---|---|---|
| `keys`, `keyLinks`, `bucketThumbnails`, `sharePages` | yes | yes |
| `exists`, `delete` (Undo, Replace File's old copy, Trash) | yes | no |
| `list`, `copy`, `rename` | no | no |
| `conditionalWrites`, `multipart`, `temporaryLinks`, `expiryRules`, `fileRequests` | no | no |

Why no list even with commands: parsing `ls` across GNU, BusyBox and BSD
is fragile, and anyone with a shell almost always has SFTP too, which
lists properly. Why commands at all: delete and Undo are core features,
and `rm` is the one thing every POSIX shell has. Windows OpenSSH servers
(cmd.exe or PowerShell) get `scpCommands: false`; their `scp -t` may
also refuse single-quoted paths, which Test Connection reports with
"This server's scp didn't accept the folder. If it's a Windows server,
use SFTP."

### Test Connection

1. Connect and show the fingerprint, sign in (as SFTP).
2. Probe the SFTP subsystem (open and close it); offer SFTP when it's there.
3. Exec `scp -r -t '<Folder>'` and close it after the server's first
   `\0` (folder exists and scp runs).
4. Test upload, public link check.
5. Exec `rm -f -- '<test file>'`: success sets `scpCommands = true` and
   deletes the test file; failure sets `false` and the result says "The
   test file stays at <path>. This server doesn't run commands, so Aktar
   can't delete uploads here."

Errors and retries as SFTP, plus "The server has no scp. Use SFTP." (exec
answers 127 or "command not found").

Android: the same protocol written in Kotlin over sshj's exec channel
(`session.exec`), not sshj's `SCPFileTransfer`, so the folder records,
quoting and messages match the Rust code.

## Nextcloud

Preset `nextcloud` ("Nextcloud"), kind `webdav`. WebDAV for the files
(storage-backends.md, "WebDAV"), Nextcloud's OCS Share API for the links.
Works with Nextcloud and probably ownCloud 10 (same API); ownCloud
Infinite Scale isn't covered.

### Fields

| field | value |
|---|---|
| `endpoint` | the WebDAV folder, built: `<server>/remote.php/dav/files/<userId>/<folder>` |
| `bucket`, `region`, `forcePathStyle` | `""`, `""`, `false` |
| `publicBaseURL` | `""` with share links; set only for `links: "publicBaseURL"` |
| `nextcloud` (new) | `{ server, userId, folder, links }` |

```
nextcloud {
  server: String,      // https://cloud.example.com (may have a path: https://example.com/nextcloud)
  userId: String,      // from /ocs/v2.php/cloud/user, may differ from the login (LDAP, email logins)
  folder: String,      // "Aktar" by default, relative to the user's root
  links: "page" | "download" | "publicBaseURL"   // default "page"
}
```

Credentials: `accessKeyId` the login, `secretAccessKey` an app password
(Settings > Security > Devices & sessions; required when two-factor sign
in is on, recommended always; the form links to it).

Form: Server, Login, App Password, Folder, Links: "Share page" /
"Direct download" / "Public Base URL" (then the field appears), path
template. The WebDAV URL is shown read-only under the folder once Test
Connection has found the user id.

### Links

After each upload (and for Copy Link on a file without one):

```
POST <server>/ocs/v2.php/apps/files_sharing/api/v1/shares
OCS-APIRequest: true
Accept: application/json
Authorization: Basic ...
Content-Type: application/x-www-form-urlencoded

path=/<folder>/<key>&shareType=3&permissions=1
```

The answer's `ocs.data.url` (`https://host/s/<token>`) is the share page;
`links: "download"` appends `/download` (what ShareX does for its
"direct link"). `ocs.data.id` goes in `remote.linkId`. `ocs.meta.statuscode`
other than 200, or HTTP 4xx, fails the link step: 403 or 400 mentioning
a password reads "Your Nextcloud requires a password on public links.
Ask the admin to turn that off, or use Public Base URL links."; 404
"Nextcloud couldn't share the file." The file stays uploaded and the row
offers Retry for the link.

Before creating, `GET .../shares?path=/<folder>/<key>&reshares=false`
reuses an existing public link (Replace File and a second Copy Link don't
pile up shares). WebDAV `MOVE` keeps the file id, so a moved or renamed
file keeps its share and link.

Deleting: `DELETE .../shares/<linkId>` (404 counts as done), then the
WebDAV `DELETE`. Without `linkId` (an older record) the WebDAV delete
alone.

Capabilities: as WebDAV, except `keyLinks` false with share links, so
share pages, galleries, encrypted links and text pages are hidden (a
Nextcloud share page wouldn't render them anyway: its download answers
are attachments). With `links: "publicBaseURL"` it's exactly WebDAV.
Temporary links: no in this release (shares can take `expireDate`; see
"Open questions").

### Test Connection

1. `GET <server>/status.php`: `installed` true, shows the product name
   and version. Not Nextcloud: "This doesn't look like a Nextcloud server.
   Check the Server."
2. `GET <server>/ocs/v2.php/cloud/user` (OCS headers, Basic auth): 401 is
   "wrong login or app password"; the answer's `id` becomes `userId`.
3. `PROPFIND Depth: 0` on the folder; 404 creates it (`MKCOL` with
   parents) and says so.
4. Test upload, share creation, link check (200 for the page, 200 or
   a download for `/download`), share and file delete; the same result
   lines as other kinds plus "Share link: ...".

## GitHub repository

Preset `github` ("GitHub Repository"), kind `github`. Files are committed
to a branch through the REST API and linked through jsDelivr, raw
GitHub, GitHub Pages or any URL in front of the repo. For people who
host images for READMEs, docs and blogs.

### Fields

| field | value |
|---|---|
| `endpoint` | API base, `https://api.github.com` (GitHub Enterprise Server: `https://host/api/v3`, Public Base URL required) |
| `bucket` | `owner/repo` |
| `region`, `forcePathStyle` | `""`, `false` |
| `publicBaseURL` | from the link style, editable: `https://cdn.jsdelivr.net/gh/<owner>/<repo>@<branch>`, `https://raw.githubusercontent.com/<owner>/<repo>/<branch>`, or a custom one (Pages: `https://<owner>.github.io/<repo>`) |
| `objectPathTemplate` | as for S3, default `images/{yyyy}/{mm}/{filename}.{ext}` |
| `githubBranch` (new) | the branch; filled with the default branch by Test Connection |

Credentials: `secretAccessKey` a fine-grained personal access token for
that repository with "Contents: Read and write" (classic tokens with
`repo` work too); `accessKeyId` `""`. The form links to
`https://github.com/settings/personal-access-tokens/new`.

Form: Repository (`owner/repo`, or a pasted github.com URL), Branch,
Token, Links: jsDelivr / raw.githubusercontent.com / Custom (Public Base
URL), path template. A note: "Every upload is a commit. Deleted files
stay in the repository's history."

### Requests

All with `Authorization: Bearer <token>`, `Accept:
application/vnd.github+json`, `X-GitHub-Api-Version: 2022-11-28`,
`User-Agent: Aktar/<version>`. Writes to one repository are serialized
(GitHub answers 409 when contents writes and deletes run at once).

| operation | request |
|---|---|
| upload, put | `PUT /repos/{o}/{r}/contents/{path}` with `message` ("Upload <key>"), `content` (base64), `branch`; with `sha` when replacing. The answer's `content.sha` goes in `remote.id` |
| get | `GET .../contents/{path}?ref=<branch>` with `Accept: application/vnd.github.raw+json` |
| exists / info | `GET .../contents/{path}?ref=<branch>`: 404 missing; `size`, `sha`; no modification date |
| delete | `DELETE .../contents/{path}` with `message` ("Delete <key>"), `sha` (from `remote.id`, else looked up), `branch`; 404 counts as done |
| list | `GET .../contents/{dir}?ref=<branch>`: files and folders, one page (GitHub returns up to 1000 entries per folder) |
| listRecursively | `GET .../git/trees/<branch>?recursive=1`; when `truncated`, `list` per folder |
| copy, move | Git Data API in one commit: read the branch ref and its commit's tree, `POST .../git/trees` with `base_tree` and the new entry (`mode 100644`, the blob `sha`; for a move also the old path with `sha: null`), `POST .../git/commits`, `PATCH .../git/refs/heads/<branch>` (409 or 422 on a moved ref: read again and retry once) |
| createFolder | nothing (git has no empty folders); the bucket browser shows the folder until it's left |
| publicURL | `publicBaseURL` + key |

`conditionalWrites`: a `PUT` without `sha` for a path that exists is
refused (422), which is exactly "only if new". Short keys use it.

Size: files over 50 MB are refused before sending ("GitHub repositories
aren't meant for files over 50 MB."); the request body is base64, so
the file is read and encoded streaming but sent with a known length.
jsDelivr links: files over 20 MB get a warning in the result ("jsDelivr
won't serve files over 20 MB; the file is in the repository.").

Links: jsDelivr caches a branch link for up to 12 hours and a deleted
file for days; Replace File and delete send
`GET https://purge.jsdelivr.net/gh/<owner>/<repo>@<branch>/<path>` (best
effort, not awaited). raw.githubusercontent.com serves everything as
`text/plain`, so images display but HTML doesn't.

Capabilities: `keys`, `exists`, `keyLinks`, `list`, `copy`, `rename`,
`conditionalWrites`, `bucketThumbnails` yes; `sharePages` only with a
custom Public Base URL (jsDelivr and raw serve HTML as text); `multipart`,
`temporaryLinks`, `expiryRules`, `fileRequests` no. Trash works (a move,
one commit).

Errors: 401 "The token is wrong or expired."; 403 or 404 on the repo
"The token can't write to <owner>/<repo>. Give it Contents: Read and
write for this repository."; 409 "The branch changed while uploading."
(retried once); 422 on upload without replace "A file with this name is
already in the repository."; 403 with `x-ratelimit-remaining: 0` or a
secondary rate limit "GitHub's rate limit was reached. Aktar will try
again at <time>." (waits for `retry-after` or `x-ratelimit-reset`). 5xx
retried with the S3 backoff.

### Test Connection

1. `GET /repos/{o}/{r}`: name, `private`, `default_branch`,
   `permissions.push` (false: the write error above). A private repo with
   jsDelivr or raw links: "This repository is private, so these links
   won't open for others."
2. `GET /repos/{o}/{r}/branches/<branch>` (404: "Branch not found").
3. Test upload of `aktar-test.png` under the path template's folder, link
   check (jsDelivr can take a few seconds the first time: retried for up
   to 10 s), delete. Two commits; the result says so.

## Immich

Preset `immich` ("Immich"), kind `immich`. Uploads photos and videos to
a self-hosted Immich library and links to them through Immich's shared
links.

Its own kind, not a multi-step custom uploader: an upload needs two
requests (the asset, then a shared link for its id), delete needs a
JSON body and two requests, the server may answer "duplicate" with
another asset's id, and the form needs a permission check. Teaching the
custom uploader request chains for one service would make that format
much harder for everyone else.

### Fields

| field | value |
|---|---|
| `endpoint` | the server, `https://photos.example.com` (no `/api`) |
| `bucket`, `region`, `forcePathStyle` | `""`, `""`, `false` |
| `publicBaseURL` | the address shared links use, default `""` = the server; Test Connection fills Immich's External Domain when the server has one |
| `objectPathTemplate` | the file name Immich gets, default `{filename}.{ext}` |
| `immichLinks` (new) | `"page"` (default: Immich's share page) or `"original"` (the file itself) |

Credentials: `secretAccessKey` an API key (Account Settings > API Keys)
with at least `asset.upload`, `asset.delete`, `asset.share`,
`sharedLink.create`, `sharedLink.delete` (or "all"); `accessKeyId` `""`.

### Requests

All with `x-api-key: <key>`, under `<endpoint>/api`.

Upload: `POST /api/assets`, multipart, streamed:

| field | value |
|---|---|
| `assetData` | the file, with its name and MIME type |
| `fileCreatedAt`, `fileModifiedAt` | the file's dates, ISO 8601 with offset (clipboard images and captures: now) |
| `filename` | the rendered path template |
| `deviceAssetId` | `aktar-<upload id>` |
| `deviceId` | `aktar` |

`deviceAssetId` and `deviceId` were required up to Immich 2.x and are no
longer in the 3.x schema (checked against the OpenAPI files of v1.130,
v2.0, v2.5, v3.0 and v3.4.2); 3.x validates with `z.object`, which drops
unknown keys, so sending them keeps both working.

The answer (201 created, 200 duplicate) is `{ id, status }`. `id` goes in
`remote.id`, `status == "created"` in `remote.created`.

Link: `POST /api/shared-links` with `{"type": "INDIVIDUAL", "assetIds":
[id], "allowDownload": true, "showMetadata": false}`; the answer's `id`
goes in `remote.linkId`, its `key` makes the link:

- `page`: `<base>/share/<key>` (what Immich's own web app builds; with a
  custom slug it would be `/s/<slug>`, which Aktar doesn't set);
- `original`: `<base>/api/assets/<id>/original?key=<key>`;

where `<base>` is `publicBaseURL` or `endpoint`.

Delete: `DELETE /api/shared-links/<linkId>` (404 done), then, only when
`remote.created` is true, `DELETE /api/assets` with `{"ids": [id],
"force": false}` (204). `force: false` puts it in Immich's trash, where
the user can restore it; a duplicate that was already in the library is
never deleted by Aktar, only its link.

Only photos and videos: Test Connection reads `GET /api/server/media-types`
and stores nothing; uploads check the type against a built-in list of
the same extensions (image and video types Immich takes) and refuse
others before sending: "Immich takes only photos and videos." Watched
folders and routing (Use For) skip Immich for other files.

Capabilities: all no except delete (by record), like a custom uploader
with a deletion URL: `keys`, `exists`, `keyLinks`, `list`, `copy`,
`rename`, `sharePages`, `bucketThumbnails` no. Thumbnails "On This Mac".
Undo works. No Trash in Aktar (Immich has its own).

Errors: 401 "The API key is wrong." 403 "The API key is missing the
<permission> permission." (Immich names it in the message; shown as
given). 400 on upload with an unsupported type: Immich's message. 413
"The file is too large for this server (check the reverse proxy's upload
limit)." 5xx and network errors retried with the S3 backoff; a `POST
/api/assets` is retried too, because Immich deduplicates by checksum and
answers "duplicate" with the same asset.

### Test Connection

1. `GET /api/server/ping` (`{"res": "pong"}`; anything else: "This
   doesn't look like an Immich server.").
2. `GET /api/api-keys/me`: 401 wrong key; its `permissions` checked
   against the list above, missing ones named.
3. `GET /api/server/about` for the version (shown), and the External
   Domain from `GET /api/server/config` while that still answers (it's
   marked deprecated in 3.4.2; a 404 is fine).
4. Test upload of a 70-byte PNG, shared link, link check, delete of both
   (the test asset goes to Immich's trash; the result says so).

## pCloud

Preset `pcloud` ("pCloud"), kind `pcloud`. Files go into a folder of the
user's pCloud; links are pCloud public links (share pages with a
download button; pCloud's API gives no permanent direct file links).

### Fields

| field | value |
|---|---|
| `endpoint` | the API host: `api.pcloud.com` (US) or `eapi.pcloud.com` (Europe), from the sign-in |
| `bucket` | the folder, absolute in the user's pCloud, default `/Aktar` |
| `region`, `forcePathStyle`, `publicBaseURL` | `""`, `false`, `""` |
| `objectPathTemplate` | as for S3 |

Credentials: `secretAccessKey` the OAuth access token, `accessKeyId` `""`.

Sign in: "Sign in with pCloud" opens
`https://my.pcloud.com/oauth2/authorize?client_id=<Aktar's>&response_type=token&redirect_uri=aktar://pcloud`
(the token flow, so the app carries no client secret). The redirect's
fragment gives `access_token`, `locationid` and `hostname`
(`api.pcloud.com` or `eapi.pcloud.com`), which becomes `endpoint`. Mac,
desktop and phone already handle `aktar://` links. Needs an Aktar app
registered with pCloud; see "Open questions".

### Requests

`https://<endpoint>/<method>` with `access_token=<token>`. Every answer
has `result`: 0 is success, anything else an error with `error`.

| operation | request |
|---|---|
| upload, put | `createfolderifnotexists` for each parent (its `metadata.folderid`), then `POST uploadfile` multipart with `folderid`, `filename`, `nopartial=1`, the file streamed; `fileids[0]` goes in `remote.id` |
| link | `getfilepublink?fileid=<id>`: `link` is the link, `linkid` goes in `remote.linkId` |
| get | `getfilelink?fileid=<id>` (or `path`), then GET `https://<hosts[0]><path>` |
| exists / info | `stat?path=<path>` (2009 / 2002: missing); `size`, `modified` |
| delete | `deletepublink?linkid=<linkId>` when there is one, then `deletefile?fileid=` (or `path=`); 2009 counts as done |
| list | `listfolder?path=<dir>`: `metadata.contents`, files and folders, one page |
| listRecursively | `listfolder?path=<dir>&recursive=1` |
| copy | `copyfile?path=<from>&topath=<to>` (after `createfolderifnotexists`) |
| move | `renamefile?path=<from>&topath=<to>`; a pCloud public link follows the file, so short links don't need updating |
| createFolder | `createfolderifnotexists` per segment |

Uploading over an existing name replaces it only for Replace File
(`deletefile` of the old one first, so its public link goes with it);
otherwise `stat` decides like `exists` (no `conditionalWrites`).

Capabilities: `keys`, `exists`, `list`, `copy`, `rename`,
`bucketThumbnails` yes; `keyLinks` no (a link is a request), so share
pages are hidden; `conditionalWrites`, `multipart`, `temporaryLinks`,
`expiryRules`, `fileRequests` no. Trash works (a move).

Errors: 1000 / 2000 / 2094 (invalid token) "pCloud signed you out. Sign
in again."; 2003 "Not allowed to write here."; 2005 "Folder not found.";
2008 "Your pCloud is full."; 2014 "Verify your pCloud email address to
make public links."; 4000 "Too many sign-in attempts. Wait a few
minutes."; 5000 / 5001 and network errors retried with the S3 backoff.

### Test Connection

`userinfo` (email, quota shown), `createfolderifnotexists` of the folder,
test upload, `getfilepublink`, link check, `deletepublink`, `deletefile`.

## Imgur

A provider of the custom uploader, not a new kind: preset `customHTTP`,
new optional field `uploadProvider: "imgur"` (like `s3Provider`), and the
`httpUploader` the provider list fills in:

```
endpoint: https://api.imgur.com/3/image
httpUploader {
  method: POST, body: multipart, fileField: "image",
  headers: { "Authorization": "Client-ID {token}" },
  url: "{json:data.link}",
  deletionURL: "https://api.imgur.com/3/image/{json:data.deletehash}",
  deleteMethod: DELETE,
  errorMessage: "{json:data.error}",
  source: "manual"
}
```

The token is the user's own Imgur Client ID (register an application at
`https://api.imgur.com/oauth2/addclient`, "Anonymous usage without user
authorization"). Aktar doesn't ship one: a shared Client ID shares one
rate limit across every Aktar user. Uploads are anonymous (they don't go
to the user's Imgur account). The deletion URL is on the endpoint's
host, so the `Client-ID` header goes with the delete (custom-uploaders.md,
"Deleting").

Form: Name and Client ID; the request is fixed. "Edit as Custom
Uploader" opens the full custom uploader form and drops `uploadProvider`.

Only images: the provider's `accepts` (`image/*`) is checked before
sending: "Imgur takes only images." (Imgur takes videos in a `video`
field, which a custom uploader with one file field can't switch to; see
"Open questions"). A 0.27.x app ignores `uploadProvider` and `accepts`
and sends anything, which Imgur refuses with its own error.

Test Connection: as for any custom uploader (upload, link, delete).

### Upload provider list

`docs/upload-providers.json`, like `s3-providers.json` (every app ships a
copy: the Mac bundles it, the desktop embeds it with a Rust test that
compares the copies, mobile bundles `src/lib/storage/upload-providers.json`).
It lists services that are a custom uploader with a fixed request, so
adding one (catbox, 0x0.st, Zipline's template) is data, not code:

```
{
  "schemaVersion": 1,
  "verifiedAt": "2026-12-06",
  "providers": [
    {
      "id": "imgur",
      "name": "Imgur",
      "endpoint": "https://api.imgur.com/3/image",
      "httpUploader": { ...as above... },
      "token": { "label": "Client ID", "required": true, "help": "https://api.imgur.com/oauth2/addclient" },
      "accepts": ["image/*"],
      "maxBytes": null,
      "notes": ["Uploads are anonymous: they don't appear in your Imgur account."],
      "docs": "https://apidocs.imgur.com/"
    }
  ]
}
```

The form lists providers under Add > Custom Uploader > "From a service".
An app that doesn't know a destination's `uploadProvider` id shows it as
a plain custom uploader.

## Local folder

Preset `localFolder` ("Folder"), kind `local`. Mac, Windows and Linux
only. Copies files into a folder on this computer: a folder a web server
serves, iCloud Drive, Dropbox / OneDrive / Google Drive folders, a
mounted NAS share (SMB, NFS, AFP).

### Fields

| field | value |
|---|---|
| `endpoint` | the folder's absolute path on this computer (`/Users/me/Sites/files`, `C:\inetpub\files`) |
| `bucket`, `region`, `forcePathStyle` | `""`, `""`, `false` |
| `publicBaseURL` | optional: the URL the folder is served at |
| `objectPathTemplate` | as for S3 |
| `folderBookmark` (new, Mac only) | the security-scoped bookmark of the folder, base64 |

No credentials (no Keychain item).

On the Mac (sandboxed) the folder is picked with an open panel, never
typed; the bookmark is made with `.withSecurityScope` as watched folders
do, resolved with `.withoutUI` and refreshed when stale. A bookmark that
won't resolve (folder deleted, volume not mounted, another Mac): "Aktar
can't open <path>. Choose the folder again." with a Choose button.
Desktop: a folder picker plus a typed path.

### Operations

| operation | local |
|---|---|
| upload, put | create parents, copy to `<dir>/.<name>.aktar-part` (APFS clone where possible), then rename over the target; "only if new" uses an exclusive rename (`renamex_np` `RENAME_EXCL` on the Mac, `renameat2` `RENAME_NOREPLACE` on Linux with a `link` + `unlink` fallback, `MoveFileExW` without `MOVEFILE_REPLACE_EXISTING` on Windows); the part file is removed on failure |
| get, exists, info | read, `stat` |
| delete | remove (missing counts as done); a folder only when empty |
| list | read the folder; part files and dot files left out; iCloud placeholders (`.<name>.icloud`) listed as `<name>` |
| copy | clone or copy, same part-file rule |
| move | rename (copy + delete across volumes) |
| publicURL | `publicBaseURL` + key; without one, the `file://` URL |

Capabilities: `keys`, `exists`, `list`, `copy`, `rename`,
`conditionalWrites`, `bucketThumbnails` yes; `keyLinks` and `sharePages`
only with a Public Base URL; `multipart`, `temporaryLinks`,
`expiryRules`, `fileRequests` no. Without a Public Base URL the copied
link is the `file://` URL (output formats still work), short links and
QR codes are hidden, and History offers Show in Finder / Explorer.

A destination folder inside a watched folder, or containing one, is
refused in the form ("Aktar would upload its own uploads again.").

iCloud Drive and other synced folders: the upload is done when the copy
is in the folder; syncing happens later. The form says so.

Test Connection: the folder exists and is writable (write and remove
`.aktar-test`), and with a Public Base URL the usual test file, link
check and delete.

Not on phones: the add form doesn't offer it, and a local folder never
leaves the computer (below).

## QR transfer

Format 4 for the new presets: `ftp`, `ftps`, `scp`, `nextcloud`,
`github`, `immich`, `pcloud` (envelope byte and payload `v`, AAD still
`aktar-transfer-v1`). Apps that read up to 3 turn it down with "needs a
newer version of Aktar". S3 stays 1, WebDAV and SFTP 2, custom uploaders
(Imgur too) 3, so transfers of those between old and new apps keep
working.

The payload is the destination's JSON with its new fields (`ftpsMode`,
`tlsCertFingerprint`, `scpCommands`, `nextcloud`, `githubBranch`,
`immichLinks`, `uploadProvider`) and its credentials as for any
destination. A v4 payload is refused when its preset is unknown to the
receiver, or when it's `localFolder`.

Local folders aren't sent: Share to Another Device is disabled for them
with "A folder destination stays on this computer." `folderBookmark` and
`endpoint` mean nothing on another machine.

## Local API

`DestinationDTO.kind` gains `ftp`, `scp`, `github`, `immich`, `pcloud`,
`local` (Nextcloud is `webdav`, Imgur `http`; `provider` is the preset
as before, and a new `uploadProvider` carries `imgur`). Endpoints a kind
can't serve answer 409 as before: bucket routes for `immich` and for
`scp` listing, `move` for `scp`, pages for kinds without `keyLinks`.
`DELETE /v1/uploads/<id>` answers 409 for an `scp` destination without
commands; `UploadDTO.deletable` tells clients first. CLI and Raycast show
the new kinds' display names.

## Imports

All end in the review list and the form, as today (sharex-import.md,
custom-uploaders.md "Imports").

### ShareX

| ShareX | Aktar |
|---|---|
| `FTPAccountList`, `Protocol` FTP (0) | `ftp`: `Host`, `Port` (default 21), `Username`, `Password` (DPAPI), folder and Public Base URL from `SubFolderPath`, `HttpHomePath`, `HttpHomePathAutoAddSubFolderPath`, `BrowserProtocol` with the SFTP account's rules |
| `Protocol` FTPS (1) | `ftps`, `FTPSEncryption` Explicit (0) / Implicit (1) to `ftpsMode`; `FTPSCertificateLocation` set: note "Client certificates aren't supported." |
| `IsActive` true | imported passive, note "Aktar uses passive mode." |
| `Protocol` SFTP (2) | as today |
| ownCloud with `OwnCloudCreateShare` | `nextcloud`: `OwnCloudHost`, `OwnCloudUsername`, `OwnCloudPassword`, folder `OwnCloudPath`; links `download` when `OwnCloudDirectLink`, else `page`; `OwnCloudUsePreviewLinks`, `OwnCloudAutoExpire` / `OwnCloudExpiryTime`, `OwnCloudAppendFileNameToURL` named in the review as not imported |
| ownCloud without `OwnCloudCreateShare` | WebDAV, as today |
| Imgur (`ImgurAccountType` anonymous or user) | Imgur provider with an empty Client ID ("Enter your Imgur Client ID."); a user account notes that uploads will be anonymous; `ImgurDirectLink` false, albums and thumbnail type noted |
| `LocalhostAccountList` ("Shared folder") | `localFolder`: `LocalhostRoot` + `SubFolderPath`, Public Base URL from `HttpHomePath` with the same rules; on the Mac the folder has to be chosen again (the path is a Windows one) |
| GitHub Gist, Dropbox, OneDrive, Google Drive, Box, Flickr, Seafile, GCS | still skipped |

The skipped reason changes to "Aktar can't upload there." (the list of
kinds no longer fits in a sentence).

### PicGo / PicList

| type | Aktar |
|---|---|
| `github` | `github`: `repo` (`owner/repo`), `branch`, `token`, `path` as the path template's folder, `customUrl` as a custom Public Base URL (else jsDelivr) |
| `imgur` | Imgur: `clientId`; `proxy` noted as not imported |
| `local` (PicList) | `localFolder` (desktop and Mac; on the Mac the folder is chosen again), Public Base URL from its URL prefix |

### uPic

| type | Aktar |
|---|---|
| `github` | `github`: owner, repo, branch, token, `saveKeyPath` mapped as for S3, its domain choice (CDN / raw / custom) to the link style |
| `imgur` | Imgur: its client id |

### ishare

`github` and `folder` stay skipped: their sub-objects aren't documented.

## Compatibility

- Older apps keep new-preset destinations as raw JSON, untouched and
  unlisted (Mac 0.22.1 and later, desktop 0.16.1 and later, phone
  1.16.x). Imgur is read as a custom uploader by 0.27.x / 0.21.x /
  1.16.x.
- QR: format 4 refused by older apps with the newer-version message.
- Upload records with `remote` are read by older apps as before (unknown
  fields skipped); deleting such an upload there falls back to delete by
  key, which for Nextcloud leaves the share (Nextcloud removes it with
  the file) and for Immich and pCloud can't happen (their destinations
  aren't listed there).

## Testing

- **Unit**: SCP protocol framing and quoting (names with spaces, `'`,
  UTF-8, refused newlines), FTP reply parsing, `LIST` parsers (Unix,
  DOS, BusyBox), `MLSD` facts, the passive address rule, the certificate
  trust rule (pinned, valid other cert, invalid other cert), GitHub tree
  edits, Nextcloud OCS JSON (and the XML it may still send on error),
  Immich and pCloud answers, every importer against real files (ShareX
  `UploadersConfig.json` with FTP/FTPS/localhost/ownCloud/Imgur
  accounts, PicGo and uPic exports).
- **FTP**: `rclone serve ftp <dir> --addr 127.0.0.1:<port> --user u
  --pass p --passive-port 30000-30010`; with `--cert` / `--key` for
  explicit FTPS (self-signed: the trust-on-first-use path). Implicit
  FTPS and TLS session reuse against vsftpd in Docker
  (`implicit_ssl=YES`, `require_ssl_reuse=YES`) and FileZilla Server or
  Pure-FTPd; a server that announces a private `PASV` address (vsftpd
  `pasv_address=10.0.0.1`) for the NAT rule; `LIST` without `MLSD`
  (Pure-FTPd with `MLSD` off or vsftpd, which has no `MLSD`).
- **SCP**: OpenSSH in Docker (`linuxserver/openssh-server`), password and
  key, with a shell (commands on) and with a `ForceCommand` wrapper that
  only allows `scp -t` / `scp -f` (commands off); the host key change
  path as for SFTP. `rclone serve sftp` probably doesn't run `scp`;
  check, and use it only for the "SFTP offered" probe.
- **Mock servers** (one Python script, `scripts/mock-services.py`, run
  like MinIO in the tests): Imgur (`/3/image`, `/3/image/<hash>`),
  Nextcloud (`status.php`, OCS `cloud/user`, shares create / list /
  delete, WebDAV handed to `rclone serve webdav`), GitHub (contents,
  trees, refs, commits, 409 / 422 / rate limit answers), Immich (ping,
  api-keys/me, assets with created / duplicate, shared links), pCloud
  (`userinfo`, `uploadfile`, `getfilepublink`, `listfolder`, error
  codes).
- **Live, before release**: Nextcloud in Docker (`nextcloud:stable`),
  Immich with its docker compose (current 3.x and one 2.x), a throwaway
  public GitHub repo with a fine-grained token, a real pCloud account
  (US and EU), a registered Imgur Client ID.
- **Device QA**: Mac (each kind's form, Test Connection, upload, Undo,
  bucket browser where listed), aktar-win and the Linux VM (local folder
  on an SMB share, FTPS to vsftpd), iPhone and Android (FTPS, SCP,
  Nextcloud, Immich, pCloud sign-in).

## Strings

New UI strings in all 17 languages (en, tr, de, fr, es, pt-BR, ja,
zh-Hans, zh-Hant, ko, it, nl, pl, ru, uk, id, vi): the display names
that aren't brands ("Folder", "GitHub Repository"), every field label
(Encryption, Explicit, Implicit, Login, App Password, Links, Share page,
Direct download, Repository, Branch, Token, Client ID, Sign in with
pCloud, Choose Folder...), every error and Test Connection line quoted
above, the certificate trust question and change message, the SCP and
Immich delete notices, the import notes, "A folder destination stays on
this computer.", and the plain FTP warning. Brand names (Nextcloud,
GitHub, jsDelivr, Immich, pCloud, Imgur, iCloud Drive) stay as they are.
The Mac's `Localizable.xcstrings` is the source; the desktop's
`pnpm locales` and the phone's strings follow.

## Not verified

Checked on 2026-12-06: suppaftp's features and API (Context7: `tokio`,
`tokio-rustls-ring`, `deprecated` for implicit, `Mode::Passive` default,
ASCII default type, `set_passive_nat_workaround`, `put_with_stream`);
Commons Net `FTPSClient` (Context7); Immich's OpenAPI files (v1.130 to
v4.0.0-rc.0) and its web app's share URL code (v3.4.2); Nextcloud's OCS
docs (Context7, the `Accept: application/json` header); GitHub's
contents API (Context7); pCloud's `uploadfile`, `getfilepublink`,
`deletefile`, `getfilelink`, OAuth `authorize` (Context7); ShareX's
source for its Imgur, ownCloud, FTP and localhost settings.

Not verified, to check while building:

- **Imgur**: apidocs.imgur.com couldn't be fetched. The endpoint
  (`/3/image`; ShareX uses `/3/upload`), `data.link` and `data.deletehash`
  (confirmed only through ShareX's source), `DELETE /3/image/<deletehash>`,
  the shape of `data.error`, size limits, whether new Client IDs can
  still be registered, and Imgur's block of UK users.
- **suppaftp**: that data connections resume the control connection's
  TLS session (needed by vsftpd and FileZilla Server); that
  `rustls-platform-verifier` builds with ring only.
- **Commons Net on Android**: Java's `SSLSocket` doesn't reuse the
  control session for data connections; servers that require it may
  fail on Android (a known Commons Net limitation, usually worked around
  by reflection on the session cache, which may not work with Conscrypt).
- **Nextcloud**: `<share url>/download` (from ShareX's source, not the
  docs), `cloud/user` returning `id`, how an admin-enforced share
  password answers, that deleting a file removes its shares.
- **GitHub**: the size limit of a contents `PUT` (50 MB here is a
  choice), `sha: null` deleting a tree entry, jsDelivr's 20 MB file limit,
  12 h branch caching and the purge URL.
- **Immich**: that 3.x accepts the extra `deviceAssetId` / `deviceId`
  multipart fields in practice (only the Zod schema was read); that
  `asset.share` is needed for `sharedLink.create` with `assetIds`; the
  `key` query parameter on `/original` for individual shared links.
- **pCloud**: whether the token flow accepts an `aktar://` redirect,
  whether tokens expire, whether `getfilepublink` returns the existing
  link for a file that has one, `deletepublink`, `copyfile` /
  `renamefile` parameter names, the 2094 code, upload size limits.
- **Imports**: PicList `local` and uPic `github` / `imgur` field names.
- **Test tools**: whether `rclone serve ftp` offers implicit TLS (vsftpd
  covers it either way) and whether `rclone serve sftp` runs `scp`.

## Open questions

- pCloud: register an "Aktar" app with pCloud (user's account) and pick
  the redirect URI it accepts. If custom schemes are refused, a loopback
  `http://127.0.0.1:<port>` redirect on desktop and a hosted
  `https://getaktar.com/pcloud-callback` page that bounces to `aktar://`
  on phones.
- Nextcloud: sign in with Login Flow v2 (browser, returns an app
  password) instead of typing one? Temporary links via share
  `expireDate`?
- Immich: an album to add uploads to (`PUT /api/albums/<id>/assets`)?
- Imgur: videos (a per-type file field in `httpUploader` would change
  the custom uploader format for every client).
- GitHub: the Git LFS case (files in LFS can't be written through the
  contents API) and GitHub Enterprise Server: tested or left out?
- SCP on Windows OpenSSH servers: refuse in the form, or leave it to
  Test Connection's message?
