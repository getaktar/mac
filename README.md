# Aktar

<p align="center">
  <img src="docs/logo.png" alt="Aktar logo" width="120">
</p>

<p align="center"><strong>Your files. Your storage. One shortcut away.</strong></p>

A macOS menu bar app that uploads files to storage you own and copies the
link. Drag a file, paste from the clipboard, capture or record the screen, and
the link is on your clipboard. More on [getaktar.com](https://getaktar.com),
with [setup guides](https://getaktar.com/guides/).

## Features

- Lives in the menu bar; the Dock icon only shows while a window is open, and
  can be turned off
- Drag & drop, clipboard paste, or file picker to upload; text on the
  clipboard uploads as a file, and a copied link's file is downloaded and
  re-hosted in your bucket
- Capture: one shortcut to select an area, a window or the whole screen
  with Aktar's own overlay (magnifier with pixel position and color, color
  copy, ruler, repeat the last area, capture delay), uploaded with its link
  copied; macOS's own tool and other screenshot tools stay available
- Annotation editor: arrows, lines, shapes, pen, text, highlighter,
  numbered steps, blur, pixelate, crop and stamps, with undo, a backdrop
  (solid, gradient or blurred edges) and Edit Again on an upload, which
  replaces the file at the same link
- Pin a capture on screen, a quick access card after each capture, and
  Recent Captures in the menu bar panel
- Scrolling capture (stitched while you scroll, or with Auto-scroll) and
  step-by-step guides: numbered captures with captions, uploaded as one
  page or copied as Markdown
- Screen recording as MP4 or GIF with sound and a webcam bubble, uploaded
  while you record, and a trim editor
- Copy text from the screen and read QR codes, on your Mac
- A check for API keys, tokens, private keys, emails, card numbers, IBANs
  and phone numbers before an upload, on your Mac, with Blur and Upload
  or Mask and Upload
- The link is copied right away, before a large upload finishes; offline,
  uploads wait and go on when you're back, even after a restart
- Upload and paste: one shortcut uploads the clipboard (or a capture) and
  pastes the link where you're typing
- Undo for 10 seconds after an upload: deletes the file and its short link
  and puts back what was on the clipboard
- Bring your own storage: Amazon S3, Cloudflare R2, Backblaze B2,
  DigitalOcean Spaces, MinIO, Google Cloud Storage or any other S3-compatible
  service; WebDAV, Nextcloud, SFTP, SCP, FTP and FTPS servers; pCloud, a
  GitHub repository, Immich, Imgur, custom uploaders or a folder on your Mac
- Multiple destinations, switchable per upload or picked by file type
  (Use For), with copies to other destinations
- Share pages next to your files: a preview and a download button, galleries,
  notes, and HTML files shown as pages
- Encrypted links (a key in the link or a password), texts that can be read
  once, and Request Files: a link where others upload into your bucket
- Short links on your own domain or through your own shortener
- [Aktar Edge](https://github.com/getaktar/edge), an optional Worker in your
  own Cloudflare account: view counts, download limits, comments
- A Library with search (also for text in images), stars, tags, notes,
  collections, thumbnails and previews, and a Trash with Restore
- History Sync between your devices, end-to-end encrypted, through your own
  storage
- Captions for videos and audio, made on your Mac with Apple's on-device
  speech (off by default): uploaded as WebVTT next to the file, shown on its
  share page, and searchable in the Library
- Copy the link as a plain URL, Markdown, HTML, or a custom template
- Replace a file at the same link, or delete it from the Library
- Watched Folders: files that land in a folder you pick (your screenshots
  folder, for one) are uploaded on their own, each folder with its own
  destination, path, filters and what happens to the original afterwards
- Expiring uploads: "Delete after" 1 day up to a year, deleted by the
  bucket's own lifecycle rules even when Aktar isn't running
- Browse each bucket folder by folder, including files uploaded elsewhere:
  search the whole bucket, preview, copy links or temporary links, upload into a folder, create
  folders, rename, move, and delete
- Works with the [Raycast extension](https://www.raycast.com/merttopuz/aktar),
  the [`aktar` command and MCP server](https://github.com/getaktar/cli) and
  editor plugins, through a local API that's off until you turn it on in
  Settings > Integrations
- In 17 languages
- Launch at login

## Install

Download the [latest DMG](https://github.com/getaktar/mac/releases/latest/download/Aktar.dmg),
or install with [Homebrew](https://brew.sh):

```bash
brew install --cask getaktar/tap/aktar
```

Aktar updates itself, so there's no need to run `brew upgrade` for it.

## Privacy & security

Your storage credentials are kept in the macOS Keychain and never leave your
Mac except in direct requests to the storage you configure (or, encrypted, when
you move a destination to another device yourself). Aktar has no backend, no
telemetry, and no account system. Besides your storage it contacts:

- this repository's latest GitHub release, for the update check
  ([Sparkle](https://sparkle-project.org) downloads `appcast.xml`, which sends
  no information about you or your Mac; you can turn it off in Settings)
- the links you've shared, to check that they still work (once a day, can be
  turned off)
- services you set up yourself, such as a link shortener, webhooks, Aktar Edge
  or VirusTotal

When you upload a link you copied, Aktar downloads that file (no cookies, no
cache) to upload it to your storage.
Capture needs the Screen Recording permission (Aktar's overlay takes a still
of each display, and macOS's screenshot tool runs on Aktar's behalf); captures
are kept in Aktar's container (`Application Support/Aktar/Captures`, 30 days
by default) and never leave the Mac unless you upload them, and pasting links for you needs Accessibility (Device Control
and Data Access on macOS 27; Aktar presses ⌘V); both are asked for only when
you use those features. An upload whose
link was copied before it finished is kept in Aktar's container until it's
uploaded, then deleted.
If you turn on Settings > Integrations > Allow local connections (off by
default, and what the Raycast extension uses), Aktar also listens on
`127.0.0.1` for requests carrying a random token that is kept in the Keychain.
It never accepts connections from other machines or from web pages.
Before sending the token, a companion can check that it's really talking to
Aktar: `GET /v1/hello?nonce=<16 to 128 characters of A-Z, a-z, 0-9, - or _>`
needs no token and answers `{"app": "Aktar", "proof": "<hex>"}`, where the
proof is the lowercase hex HMAC-SHA256 of `aktar-hello-v1:<nonce>` keyed with
the token (an invalid or missing nonce gets 400). When an app other
than Finder asks Aktar to upload files (through the Services menu or the
Share menu), Aktar asks you first.
If you turn on Settings > Library > Transcribe videos on this device (off by
default), videos and audio you upload are transcribed on the Mac with Apple's
on-device speech recognition (it asks for the Speech Recognition permission);
the captions go to your own storage next to the file, and nothing is sent to a
speech service.
A watched folder's webhooks, if you add any, send each upload's link and
file name to the address you give.
See [SECURITY.md](SECURITY.md) for the disclosure policy.

## Requirements

- macOS 14+
- [Xcode](https://developer.apple.com/xcode/)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- [Rust](https://rustup.rs) with both Mac targets, for the SFTP core that Xcode
  builds along with the app

## Building

The Xcode project is generated from `project.yml` and isn't committed to
the repo, so generate it after cloning:

```bash
brew install xcodegen
rustup target add aarch64-apple-darwin x86_64-apple-darwin
xcodegen generate
open Aktar.xcodeproj
```

Select your own Team under Signing & Capabilities, then build and run
(`Cmd+R`).

The unit tests run with `Cmd+U`, or:

```bash
xcodebuild test -scheme Aktar CODE_SIGNING_ALLOWED=NO
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) and our [Code of Conduct](CODE_OF_CONDUCT.md).
Changes are tracked in [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)

## Other platforms

- Windows and Linux: [getaktar/desktop](https://github.com/getaktar/desktop)
- iPhone, iPad and Android: [App Store and Google Play](https://getaktar.com/#platforms)
- Terminal, editors and more: the [getaktar organization](https://github.com/getaktar)
