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
own docs.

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
