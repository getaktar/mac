# Release 4: Google Cloud Storage, Slack and Discord, Dock icon

Shipped as Mac 0.33.0 (build 42), desktop (Windows and Linux) 0.27.0 and
mobile 1.22.0 on 2026-12-19.

## Why this scope

A first draft (2026-12-19) also had Azure Blob, a Linear integration,
Dropshare import and ARM64 desktop builds. Usage data argued against them:
about 7-10 active Macs a day, three outside issues ever and no request for
any of those items, while one user's bug (getaktar/mac#3) had been open for
five weeks. The release was cut to the open bug plus three cheap items whose
code was ready or nearly ready. Azure, Linear (AKT-117 rest), Dropshare
import (AKT-140) and ARM64 (AKT-138) stay in the backlog until someone asks.

## What's in

1. **Dock icon (getaktar/mac#3), Mac only.** `DockIcon.swift`: only titled,
   normal-level, non-panel windows that can be main make Aktar a regular
   app; panels (menu bar panel, quick access, pins, capture overlays,
   recording controls, open/save panels) never do. The policy is
   recomputed when a window becomes key, closes, or is hidden without
   closing (occlusion change). Settings > General > Show Dock icon
   (`showDockIcon`, default on) off keeps Aktar an accessory app even with a
   window open; the window is still activated and brought to the front.
2. **pCloud (AKT-151), moved out.** The destination kind shipped hidden in
   0.28 (more-destinations.md, "pCloud"). pCloud's app registration needs
   their approval (requested 2026-12-19, pending), so the client id isn't
   set and pCloud stays hidden. Once approved: set the client id on all
   three platforms, add the redirect URI `aktar://pcloud` in pCloud's app
   settings, test sign-in, ship in a point release.
3. **Google Cloud Storage (part of AKT-97).** An S3 service preset
   (`gcs` in s3-providers.json, all three copies): XML API with HMAC keys,
   region `auto`, path style, no lifecycle (GCS's own XML format), public
   buckets `limited` (IAM only). See s3-providers.md.
4. **Slack and Discord (part of AKT-117).** Destination and watched-folder
   webhooks whose address is a Slack or Discord webhook get
   `{"text"}` / `{"content"}` with `<file name>: <link>` instead of the JSON
   payload, using the notify URL's address test. See
   destination-automation.md, part 4.

## Testing

- Dock: QA build (Developer ID) on the M2: repeated menu bar clicks keep
  the app `UIElement`; Settings and Library make it `Foreground` and closing
  the last one returns it to `UIElement`; with Show Dock icon off a Library
  window opens in front without a Dock icon.
- Webhook bodies: unit tests on Mac (`HookChatMessageTests`), desktop
  (`watched::hooks::tests`) and mobile (`verify-logic`).
- GCS: provider list tests on all platforms, plus a real bucket (temporary
  project, deleted afterwards) from the desktop QA app: Test Connection,
  Check Bucket, a 40 MB single upload, an 80 MB multipart upload, the public
  link and a 1 hour presigned link. `allUsers` with Storage Object Viewer
  also allows anonymous listing; Storage Legacy Object Reader doesn't, so
  the docs recommend that role.
- Slack: a real incoming webhook received the `{"text"}` body, both from
  curl and from the desktop app's watched folder Test hook.
