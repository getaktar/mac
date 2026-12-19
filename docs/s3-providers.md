# S3-compatible services

`s3-providers.json` lists S3-compatible services offered under **Other
S3-Compatible**. Every app ships a copy: the Mac bundles this file, Windows
embeds `docs/s3-providers.json` (a Rust test compares it with this one), mobile
bundles `src/lib/storage/s3-providers.json`. Update all three together.

## How it works

- Picking a service in the destination form fills in the endpoint (with the
  region), the region (a picker when the service has several), path-style
  addressing and, while the field is empty or still holds what was filled
  in, the public base URL once a bucket name is typed.
- The destination stays `customS3`; `s3Provider` keeps the service's id so
  lists show its name. Versions without the list, QR transfers and the
  local API still read it as a plain S3-compatible destination.
- The form's footer says when a service has no public buckets (use a
  temporary link or a CDN), only some accounts can make them public
  (Wasabi), or takes no lifecycle rules (no Delete after), with a link to
  the service's docs.

## Fields

`id`, `name`, `endpoint` (may contain `{region}`), `regions` (empty: one
endpoint), `defaultRegion`, `pathStyle`, `publicURL` (may contain `{bucket}`
and `{region}`; null when buckets can't be public through S3), `lifecycle`,
`publicBuckets` (`yes`, `limited`, `no`), `docs`.

## What's in and what isn't (checked 2026-11-30)

In: Wasabi, Hetzner, Tigris, Storj, IDrive e2, Scaleway, OVHcloud, Akamai
(Linode), Vultr, Yandex, Filebase, Synology C2, Bunny Storage, each from its
own docs; Google Cloud Storage since Mac 0.33.0 (2026-12-19).

**Google Cloud Storage** goes through its XML API with HMAC keys
(Settings > Interoperability in the Cloud console, which also needs a
default project): endpoint `https://storage.googleapis.com`, region `auto`,
path style, SigV4 presigned links (up to 7 days) and S3 multipart uploads
work. `lifecycle` is false because the XML API's lifecycle and CORS bodies
are GCS's own formats, not S3's; Request Files falls back to the browser's
CORS preflight check as for any key that can't set CORS. Public buckets are
`limited`: objects are public only through IAM (`allUsers` with Storage
Legacy Object Reader, set in the console or gcloud, never through S3; not
Storage Object Viewer, which also lets anyone list the bucket: checked
2026-12-19, anonymous ListObjectsV2 answered 200 with Object Viewer and 403
with Legacy Object Reader, and Check Bucket flags the first), and an
organisation's public access prevention can forbid it; a temporary link
works either way.

Left out for now:
- **MEGA S4**: its docs couldn't be read to check.
- **Oracle Cloud**: its S3 API has no SigV4 query presigning, lifecycle or
  public access.
- **Alibaba OSS**: virtual-hosted only and its S3 docs ask for SigV2 with
  boto3; untested with Aktar's signing.
- **Tencent COS**, **Huawei OBS**: presigning and lifecycle through the S3
  API aren't documented; Huawei's SigV4 needs unsigned payloads.
- **Supabase Storage**: the endpoint is per project and lifecycle rules
  can't expire by prefix.

Not every service was tried with a real account; the endpoints and options
are from the docs. A service that answers differently is a bug report away
from a fix here.

## Prices

For Library > Statistics' estimated monthly cost (docs/library.md, "Price
data"). `schemaVersion` stays 1: every reader ignores keys it doesn't know.

- `pricesAsOf`: the day the prices were read.
- `price` on each entry of `providers`, and `presetPrices` for the built-in
  presets keyed by the `ProviderPreset` raw value (`cloudflareR2`,
  `amazonS3`, ...). `null` means unknown: the destination shows "Unknown,
  set a price" and its own price can be set on the device.
- Fields: `currency` (`USD`/`EUR`), `unit` (`GB` = 10^9 bytes, `GiB` =
  2^30), `perGBMonth`, and optional `freeGB`, `freePlanGB`, `includedGB`,
  `baseMonthly`, `minimumMonthly`, `minimumBilledGB`, `minimumDays`,
  `egress` (short English note, shown as is), `note`, `source` (URL).

The formula, per account (destinations with the same preset and, for R2,
the same account id in the endpoint; for the others the same endpoint and
access key id), split between its destinations by stored size:

```
billableGB = max(storedGB, minimumBilledGB ?? 0)
cost = (baseMonthly ?? 0)
     + max(0, billableGB - (includedGB ?? 0) - (freeGB ?? 0)) * perGBMonth
cost = max(cost, minimumMonthly ?? 0)
cost = 0 when freePlanGB is set and storedGB <= freePlanGB
```

Storage only: egress, requests, minimum storage durations and early-deletion
fees aren't counted. Prices are approximate list prices without tax; check
them whenever this file is touched and at least every six months.
