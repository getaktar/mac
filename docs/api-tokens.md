# API tokens per client and the access log

The local API (Mac `LocalHTTPServer`, desktop `local_api`) has had one bearer
token, shared by every companion: Raycast, the CLI and its MCP server, the
Obsidian, VS Code, Logseq and Joplin plugins, Alfred, Command Palette. This
adds named tokens, one per client, that can be revoked on their own, and a
log of what each client did. Mac and desktop do the same; mobile has no local
API. This file is the spec both follow.

## Tokens

- The existing token stays, as the token named **Default**. Nothing that is
  connected today breaks, and the pairing flows (Raycast and Obsidian
  `aktar://connect`) keep handing out the Default token in this version.
  Regenerate on Default works as today.
- **New Token…** asks for a name (1 to 60 characters, required, unique among
  tokens without regard to case, trimmed; "Default" is taken) and an access
  level:
  - **Full access**: everything the Default token can do.
  - **Read only**: only `GET` requests (and `HEAD`). Any other method answers
    `403 {"error":"This token can only read."}`.
- A new token is 32 random bytes, base64url without padding, prefixed
  `akt_` (so `akt_` + 43 characters). The Default token keeps its current
  format.
- After creation the token is shown once, with Copy, and never again; the
  list only shows its name, access level, created date, last used date and
  the first 8 characters of its id (below). Revoke deletes it at once; open
  requests with it finish, later ones get 401.
- Storage: Mac Keychain, desktop Credential Manager / Secret Service, like
  the Default token. One item holds a JSON array
  `[{ "id", "name", "token", "access": "full"|"read", "createdAt", "lastUsedAt" }]`
  (dates ISO 8601 UTC, `lastUsedAt` `null` until used). The Default token
  is not in this array: it stays in its own item, the bare token older
  versions read, and its last used date is kept next to it outside the
  secret store (Mac: UserDefaults). It has no created date. `lastUsedAt` is
  written at most once a minute per token. Tokens are never synced,
  transferred or logged.
- Token id: lowercase hex of SHA-256 over the token's UTF-8 bytes, first 16
  characters. The Default token has an id too, made the same way.

## `/v1/hello` with several tokens

The client still sends `GET /v1/hello?nonce=<nonce>` without a token and
checks `proof = hex(HMAC-SHA256(token, "aktar-hello-v1:" + nonce))` with its
own token. New: an optional `client=<token id>` query parameter.

- `client` names a known token: the proof is made with that token.
- `client` is missing or unknown: the proof is made with the Default token
  (what every client does today).
- The answer is the same shape: `{"app":"Aktar","proof":"..."}`. A
  `client` that matches no token is not reported as such (the proof just
  won't match), so the endpoint can't be used to test ids.

Older apps ignore `client`, so clients can start sending it right away.
Clients that should send it: the CLI (and so its MCP server and Alfred), the
Obsidian, VS Code, Logseq and Joplin plugins, the Raycast extension. Until a
client sends it, it only works with the Default token; Settings says so under
the token list: "Older plugins and the Raycast extension may only work with
the Default token. Update them to use a token of their own."

## Access log

Every request that reaches the router after the token check is logged, and
so is every refused request (401, 403):

`{ "at": ISO date, "tokenId": id or null, "client": token name or null,
   "method": "GET", "path": "/v1/uploads", "status": 200, "bytes": 1234 }`

- `path` without the query string (queries can hold file names and search
  terms). `bytes` is the request body size (`Content-Length`), so an upload
  shows the file size and a request without a body 0.
- `null` (not a missing key) for `tokenId` and `client` when no token
  matched.
- Refused requests include the browser (`Origin`) and Host checks (403),
  logged with the token if the request carried a valid one.
- `/v1/hello` is not logged.
- A refused request with a token that matches none is logged with
  `tokenId: null, client: null`.
- Kept in `access-log.jsonl` in the app's data folder (Mac
  `Application Support/Aktar/`, desktop the app data folder), newest last,
  at most 2000 lines and 30 days: trimmed on start and every 200 writes.
- Settings shows the latest 200 entries (time, client, method + path,
  status), a filter by client, **Export…** (the JSONL file) and **Clear**.
  A setting **Keep an Access Log** (default on) turns it off and deletes
  the file.

## Settings UI (Integrations)

Under the local API switch, a section **API Tokens**: the token list (Default
first) with access level, last used ("Never" when unused) and a Revoke
button (Regenerate for Default), then **New Token…**, then **Access Log…**
which opens the log view.

## Local API

`GET /v1/tokens` (full access only; a read-only token gets 403) lists
tokens without their secrets, Default first:
`[{ "id", "name", "access", "createdAt", "lastUsedAt", "isDefault" }]`
(`createdAt` is `null` for Default, `lastUsedAt` `null` when unused), so
the CLI can show `aktar whoami`-style info. Tokens can't be created or
revoked through the API.

## Tests

- hello with no client, a known client and an unknown client;
- read-only token: GET passes, POST and DELETE get 403 and are logged;
- revoked token gets 401;
- log trimming by count and by age, and that the query string is never
  written.
