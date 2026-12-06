// node docs/sync/test.mjs
//
// Reference for docs/history-sync.md: key derivation, the AKS1 envelope,
// destination fingerprints, the merge and the first-sync dedupe. Checks
// itself and writes vectors.json, which every app's unit tests reproduce:
// derived keys and sealed files byte for byte (compare hex or sha256), the
// merge and dedupe results structurally. Node built-in modules only.

import assert from 'node:assert/strict';
import { createCipheriv, createDecipheriv, createHash, createHmac, hkdfSync, pbkdf2Sync } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deflateRawSync, inflateRawSync } from 'node:zlib';

const here = fileURLToPath(new URL('.', import.meta.url));
const hex = (b) => Buffer.from(b).toString('hex');
const fromHex = (s) => Buffer.from(s, 'hex');
const b64url = (b) => Buffer.from(b).toString('base64url');
const sha256 = (b) => createHash('sha256').update(b).digest('hex');
const utf8 = (s) => Buffer.from(s, 'utf8');

// ---------------------------------------------------------------- keys

export const ITERATIONS = 600000;
export const MIN_PASSPHRASE = 12;

/** NFC, then the white space String.prototype.trim removes, at both ends. */
export function normalizePassphrase(p) {
  return p.normalize('NFC').trim();
}

export function passphraseLength(p) {
  return Array.from(normalizePassphrase(p)).length; // Unicode scalar values
}

export function masterKey(passphrase, salt, iterations = ITERATIONS) {
  return pbkdf2Sync(utf8(normalizePassphrase(passphrase)), salt, iterations, 32, 'sha256');
}

export function dataKey(master, syncID) {
  return Buffer.from(hkdfSync('sha256', master, utf8(syncID), utf8('aktar-sync-v1 data'), 32));
}

export function checkValue(key, syncID, epoch) {
  return b64url(createHmac('sha256', key).update(utf8(`aktar-sync-v1 check|${syncID}|${epoch}`)).digest());
}

// ---------------------------------------------------------------- envelope

export const TYPES = { segment: 1, snapshot: 2, device: 3 };
export const HEADER = 24;
const MAX_INFLATED = 256 * 1024 * 1024;

export function header(type, compression, epoch, nonce) {
  const h = Buffer.alloc(HEADER);
  h.write('AKS1', 0, 'ascii');
  h[4] = 1; // version
  h[5] = type;
  h[6] = compression; // 0 none, 1 raw DEFLATE
  h[7] = 0;
  h.writeUInt32BE(epoch, 8);
  Buffer.from(nonce).copy(h, 12);
  return h;
}

/** `payload` is what goes into the cipher: the JSON, or its raw DEFLATE when compression is 1. */
export function seal({ key, path, type, compression, epoch, nonce, payload }) {
  assert.equal(nonce.length, 12);
  const h = header(type, compression, epoch, nonce);
  const cipher = createCipheriv('aes-256-gcm', key, nonce);
  cipher.setAAD(Buffer.concat([h, utf8(path)]));
  const body = Buffer.concat([cipher.update(payload), cipher.final()]);
  return Buffer.concat([h, body, cipher.getAuthTag()]);
}

export class SyncError extends Error {
  constructor(code) { super(code); this.code = code; }
}

/** Returns { type, epoch, json }. Errors: notAktar, newer, damaged (wrong key, moved file, altered or cut). */
export function open({ key, path, bytes, expectType, expectEpoch }) {
  if (bytes.length < HEADER + 16 || bytes.subarray(0, 4).toString('latin1') !== 'AKS1') throw new SyncError('notAktar');
  if (bytes[4] === 0) throw new SyncError('notAktar');
  if (bytes[4] > 1 || bytes[7] !== 0 || bytes[6] > 1) throw new SyncError('newer');
  const type = bytes[5];
  const epoch = bytes.readUInt32BE(8);
  if ((expectType && type !== expectType) || (expectEpoch !== undefined && epoch !== expectEpoch)) throw new SyncError('damaged');
  const h = bytes.subarray(0, HEADER);
  const decipher = createDecipheriv('aes-256-gcm', key, bytes.subarray(12, 24), { authTagLength: 16 });
  decipher.setAAD(Buffer.concat([h, utf8(path)]));
  decipher.setAuthTag(bytes.subarray(bytes.length - 16));
  let payload;
  try {
    payload = Buffer.concat([decipher.update(bytes.subarray(HEADER, bytes.length - 16)), decipher.final()]);
  } catch {
    throw new SyncError('damaged');
  }
  let text = payload;
  if (bytes[6] === 1) {
    try { text = inflateRawSync(payload, { maxOutputLength: MAX_INFLATED }); } catch { throw new SyncError('damaged'); }
  }
  return { type, epoch, json: JSON.parse(text.toString('utf8')) };
}

// ---------------------------------------------------------------- fingerprints

const S3_PRESETS = ['cloudflareR2', 'amazonS3', 'minIO', 'backblazeB2', 'digitalOceanSpaces', 'customS3'];

export function kindOf(preset) {
  if (S3_PRESETS.includes(preset)) return 's3';
  if (preset === 'customHTTP') return 'http';
  return preset; // webdav, sftp, and any later kind by its preset
}

function hostAndPath(endpoint, { lowerPath }) {
  let s = endpoint.trim();
  s = s.replace(/^[a-z][a-z0-9+.-]*:\/\//i, '');
  s = s.split('#')[0].split('?')[0];
  const slash = s.indexOf('/');
  let host = (slash < 0 ? s : s.slice(0, slash)).toLowerCase();
  let path = slash < 0 ? '' : s.slice(slash);
  host = host.replace(/:(443|80)$/, '');
  try { path = decodeURIComponent(path); } catch { /* keep as typed */ }
  path = path.replace(/\/+$/, '');
  if (lowerPath) path = path.toLowerCase();
  return { host, path };
}

export function fingerprint(d) {
  const kind = kindOf(d.preset);
  const bucket = (d.bucket ?? '').trim();
  if (kind === 's3') {
    let { host, path } = hostAndPath(d.endpoint, { lowerPath: true });
    if (host === 'amazonaws.com' || host.endsWith('.amazonaws.com')) { host = 'amazonaws.com'; path = ''; }
    return `s3|${host}${path}|${bucket}`;
  }
  if (kind === 'webdav' || kind === 'http') {
    const { host, path } = hostAndPath(d.endpoint, { lowerPath: false });
    return `${kind}|${host}${path}|`;
  }
  if (kind === 'sftp') {
    const host = d.endpoint.trim().toLowerCase().replace(/:22$/, '');
    const folder = bucket === '/' ? '/' : bucket.replace(/\/+$/, '');
    return `sftp|${host}|${folder}`;
  }
  const { host, path } = hostAndPath(d.endpoint ?? '', { lowerPath: false });
  return `${kind}|${host}${path}|${bucket}`;
}

// ---------------------------------------------------------------- merge

/** a beats b: later u, then the greater device id (plain string order of the ASCII ids). */
export function newer(a, b) {
  if (!b) return true;
  if (a.u !== b.u) return a.u > b.u;
  return a.d > b.d;
}

/** state: Map "type\u0000id" -> { type, id, parts: { name: {u, d, v?} } } */
export function emptyState() { return new Map(); }

export function apply(state, entities) {
  for (const [type, list] of Object.entries(entities ?? {})) {
    for (const entity of list) {
      const k = `${type}\u0000${entity.id}`;
      const have = state.get(k) ?? { type, id: entity.id, parts: {} };
      for (const [name, part] of Object.entries(entity.parts ?? {})) {
        if (typeof part?.u !== 'number' || typeof part?.d !== 'string') continue; // lenient: unreadable part
        if (newer(part, have.parts[name])) have.parts[name] = part;
      }
      if (have.parts.deleted) have.parts = { deleted: have.parts.deleted }; // remove wins
      state.set(k, have);
    }
  }
  return state;
}

export function toEntities(state) {
  const out = {};
  const keys = [...state.keys()].sort();
  for (const k of keys) {
    const e = state.get(k);
    const parts = {};
    for (const name of Object.keys(e.parts).sort()) parts[name] = e.parts[name];
    (out[e.type] ??= []).push({ id: e.id, parts });
  }
  return out;
}

/**
 * First sync: alive records (no deleted part, file.v.remoteDeletedAt unset)
 * on the same destination (same id, or same fingerprint in the destination
 * directory) with the same objectKey are one upload. The smallest id
 * survives and takes the other's parts (LWW where both have one, stamps
 * kept); the others get a deleted part {u, d, v: {mergedInto}}.
 */
export function dedupe(state, { u, d }) {
  const fp = new Map();
  for (const e of state.values()) if (e.type === 'destination' && e.parts.info?.v?.fp) fp.set(e.id, e.parts.info.v.fp);
  const groups = new Map();
  for (const e of state.values()) {
    const file = e.parts.file?.v;
    if (e.type !== 'record' || e.parts.deleted || !file || file.remoteDeletedAt != null) continue;
    const where = fp.get(file.destinationID) ?? `id:${file.destinationID}`;
    const g = `${where}\u0000${file.objectKey}`;
    (groups.get(g) ?? groups.set(g, []).get(g)).push(e);
  }
  for (const group of groups.values()) {
    if (group.length < 2) continue;
    group.sort((a, b) => (a.id < b.id ? -1 : 1));
    const [survivor, ...others] = group;
    for (const other of others) {
      for (const [name, part] of Object.entries(other.parts)) if (newer(part, survivor.parts[name])) survivor.parts[name] = part;
      other.parts = { deleted: { u, d, v: { mergedInto: survivor.id } } };
    }
  }
  return state;
}

// ---------------------------------------------------------------- vectors

const vectors = { note: 'See docs/history-sync.md. Byte vectors must match exactly; merge and dedupe results structurally.' };

// Keys.
const syncID = 'Q2v8Zr4NkT6pWm1XyB7cHd';
const salt = fromHex('73796e6373616c7473796e6373616c74');
const passphrase = 'correct horse battery staple';
const master = masterKey(passphrase, salt);
const key = dataKey(master, syncID);
vectors.keys = {
  passphrase, salt: b64url(salt), saltHex: hex(salt), iterations: ITERATIONS, syncID, epoch: 1,
  masterKey: hex(master), dataKey: hex(key), check: checkValue(key, syncID, 1), checkEpoch2: checkValue(key, syncID, 2),
};
// Normalizing: NFC and trimmed. Same key for all three at 100 000 iterations.
{
  const s = fromHex('00112233445566778899aabbccddeeff');
  const forms = ['  café au lait 2026\n', 'café au lait 2026', 'café au lait 2026'];
  const keys = forms.map((p) => hex(masterKey(p, s, 100000)));
  assert.ok(keys.every((k) => k === keys[0]));
  assert.notEqual(hex(masterKey('Café au lait 2026', s, 100000)), keys[0]);
  vectors.normalize = { saltHex: hex(s), iterations: 100000, inputs: forms, normalized: normalizePassphrase(forms[0]), masterKey: keys[0], length: passphraseLength(forms[1]) };
}
assert.equal(passphraseLength('  short pass  '), 10);

// Envelopes.
const device = 'B3A1F0C2-7D4E-4E2B-9A55-0C1D2E3F4A5B';
const other = '0F9E8D7C-6B5A-4948-8776-655443322110';
const recordID = '6F1C2B3A-4D5E-4F60-8172-93A4B5C6D7E8';
const segmentJSON = {
  v: 1, type: 'segment', device, seq: 1, epoch: 1, at: 1796000000000,
  entities: {
    record: [{ id: recordID, parts: {
      file: { u: 1796000000000, d: device, v: {
        localFilename: 'Ekran Resmi 2026-12-06.png', objectKey: '2026/12/x7Kp2.png', publicURL: 'https://img.example.com/2026/12/x7Kp2.png',
        destinationID: '11111111-2222-4333-8444-555555555555', destinationName: 'R2 Images', mimeType: 'image/png', byteSize: 48213,
        createdAt: 1795999990000, contentHash: 'b'.repeat(64), origin: device,
      } },
      star: { u: 1796000000000, d: device, v: true },
    } }],
    membership: [{ id: `tag:22222222-3333-4444-8555-666666666666:${recordID}`, parts: { state: { u: 1796000000000, d: device, v: { removed: false } } } }],
    destination: [{ id: '11111111-2222-4333-8444-555555555555', parts: { info: { u: 1796000000000, d: device, v: { fp: 's3|abc123.r2.cloudflarestorage.com|images', name: 'R2 Images', kind: 's3' } } } }],
  },
};
const deviceJSON = { v: 1, name: 'Mert’s MacBook Pro', platform: 'macos', app: '0.28.0', at: 1796000000000 };
const snapshotJSON = {
  v: 1, type: 'snapshot', device, seq: 7, epoch: 1, at: 1796100000000, covers: { [device]: 7, [other]: 3 },
  entities: segmentJSON.entities,
};
const base = `${syncID}/${device}/`;
const cases = [
  { name: 'segment', path: `${base}s-1-0000000001.aks`, type: TYPES.segment, compression: 0, epoch: 1, nonce: fromHex('000102030405060708090a0b'), json: segmentJSON },
  { name: 'device', path: `${base}device.aks`, type: TYPES.device, compression: 0, epoch: 1, nonce: fromHex('101112131415161718191a1b'), json: deviceJSON },
  { name: 'snapshot', path: `${base}snap-1-0000000007.aks`, type: TYPES.snapshot, compression: 1, epoch: 1, nonce: fromHex('202122232425262728292a2b'), json: snapshotJSON },
];
vectors.envelopes = [];
for (const c of cases) {
  const plaintext = utf8(JSON.stringify(c.json));
  const payload = c.compression === 1 ? deflateRawSync(plaintext, { level: 9 }) : plaintext;
  const sealed = seal({ key, path: c.path, type: c.type, compression: c.compression, epoch: c.epoch, nonce: c.nonce, payload });
  const got = open({ key, path: c.path, bytes: sealed, expectType: c.type, expectEpoch: c.epoch });
  assert.deepEqual(got.json, c.json);
  vectors.envelopes.push({
    name: c.name, path: c.path, type: c.type, compression: c.compression, epoch: c.epoch, nonce: hex(c.nonce),
    plaintext: plaintext.toString('utf8'), payload: hex(payload), length: sealed.length, sha256: sha256(sealed), hex: hex(sealed),
  });
}

// What must be refused. Each app opens these with vectors.keys.dataKey.
{
  const good = fromHex(vectors.envelopes[0].hex);
  const path = vectors.envelopes[0].path;
  const flip = (i) => { const b = Buffer.from(good); b[i] ^= 1; return b; };
  const bad = [
    { name: 'moved to another name', path: `${base}s-1-0000000002.aks`, bytes: good, error: 'damaged' },
    { name: 'other device folder', path: `${syncID}/${other}/s-1-0000000001.aks`, bytes: good, error: 'damaged' },
    { name: 'flipped bit in the ciphertext', path, bytes: flip(40), error: 'damaged' },
    { name: 'flipped bit in the epoch', path, bytes: flip(11), error: 'damaged' },
    { name: 'cut short', path, bytes: good.subarray(0, good.length - 1), error: 'damaged' },
    { name: 'version 2', path, bytes: (() => { const b = Buffer.from(good); b[4] = 2; return b; })(), error: 'newer' },
    { name: 'version 0', path, bytes: (() => { const b = Buffer.from(good); b[4] = 0; return b; })(), error: 'notAktar' },
    { name: 'not AKS1', path, bytes: Buffer.concat([utf8('AKE1'), good.subarray(4)]), error: 'notAktar' },
    { name: 'too short', path, bytes: good.subarray(0, 39), error: 'notAktar' },
  ];
  vectors.refused = bad.map((c) => {
    assert.throws(() => open({ key, path: c.path, bytes: c.bytes, expectType: TYPES.segment, expectEpoch: c.name === 'flipped bit in the epoch' ? undefined : 1 }), (e) => e.code === c.error);
    return { name: c.name, path: c.path, hex: hex(c.bytes), error: c.error };
  });
  // A wrong key fails the same way.
  assert.throws(() => open({ key: Buffer.alloc(32, 7), path, bytes: good }), (e) => e.code === 'damaged');
  // A zip bomb is refused: 300 MB of zeros deflates to ~300 KB.
  const bomb = deflateRawSync(Buffer.alloc(300 * 1024 * 1024), { level: 9 });
  const bombPath = `${base}snap-1-0000000008.aks`;
  const sealedBomb = seal({ key, path: bombPath, type: TYPES.snapshot, compression: 1, epoch: 1, nonce: fromHex('303132333435363738393a3b'), payload: bomb });
  assert.throws(() => open({ key, path: bombPath, bytes: sealedBomb }), (e) => e.code === 'damaged');
}

// Fingerprints.
const fpCases = [
  { preset: 'cloudflareR2', endpoint: 'https://ABC123.r2.cloudflarestorage.com/', bucket: ' images ' },
  { preset: 'customS3', endpoint: 'abc123.r2.cloudflarestorage.com', bucket: 'images' },
  { preset: 'amazonS3', endpoint: 'https://s3.eu-central-1.amazonaws.com', bucket: 'my-bucket' },
  { preset: 'amazonS3', endpoint: 'https://s3.amazonaws.com', bucket: 'my-bucket' },
  { preset: 'minIO', endpoint: 'http://192.168.1.10:9000', bucket: 'aktar' },
  { preset: 'backblazeB2', endpoint: 'https://s3.us-west-004.backblazeb2.com:443', bucket: 'Shots' },
  { preset: 'webdav', endpoint: 'https://Cloud.Example.com/remote.php/dav/files/Mert/Aktar%20Files/', bucket: '' },
  { preset: 'webdav', endpoint: 'https://cloud.example.com:443/remote.php/dav/files/Mert/Aktar Files', bucket: '' },
  { preset: 'sftp', endpoint: 'Files.Example.com:22', bucket: '/var/www/files/' },
  { preset: 'sftp', endpoint: 'files.example.com:2222', bucket: '/' },
  { preset: 'customHTTP', endpoint: 'https://Zipline.example.com/api/upload?x=1', bucket: '' },
];
vectors.fingerprints = fpCases.map((d) => ({ ...d, fingerprint: fingerprint(d) }));
assert.equal(vectors.fingerprints[0].fingerprint, vectors.fingerprints[1].fingerprint);
assert.equal(vectors.fingerprints[2].fingerprint, vectors.fingerprints[3].fingerprint);
assert.equal(vectors.fingerprints[6].fingerprint, vectors.fingerprints[7].fingerprint);

// Merge.
const A = 'AAAAAAAA-0000-4000-8000-000000000001';
const B = 'BBBBBBBB-0000-4000-8000-000000000002';
const r = (id, parts) => ({ record: [{ id, parts }] });
const mergeCases = [
  {
    name: 'different parts both survive',
    inputs: [r('R1', { star: { u: 100, d: A, v: true } }), r('R1', { note: { u: 90, d: B, v: 'hello' } })],
  },
  {
    name: 'same part: later stamp wins, whatever the order',
    inputs: [r('R1', { note: { u: 200, d: A, v: 'new' } }), r('R1', { note: { u: 100, d: B, v: 'old' } })],
  },
  {
    name: 'same stamp: greater device id wins',
    inputs: [r('R1', { star: { u: 100, d: A, v: true } }), r('R1', { star: { u: 100, d: B, v: false } })],
  },
  {
    name: 'delete wins over a later edit',
    inputs: [r('R1', { deleted: { u: 100, d: A } }), r('R1', { note: { u: 500, d: B, v: 'too late' } })],
  },
  {
    name: 'unknown parts and types are kept and merged like any other',
    inputs: [r('R1', { future: { u: 5, d: A, v: { x: 1 } } }), { gadget: [{ id: 'G1', parts: { info: { u: 1, d: B, v: 7 } } }] }, r('R1', { future: { u: 6, d: B, v: { x: 2 } } })],
  },
  {
    name: 'membership: add on one device, later remove on another',
    inputs: [{ membership: [{ id: 'tag:T1:R1', parts: { state: { u: 100, d: A, v: { removed: false } } } }] }, { membership: [{ id: 'tag:T1:R1', parts: { state: { u: 150, d: B, v: { removed: true } } } }] }],
  },
  {
    name: 'unreadable part ignored',
    inputs: [r('R1', { star: { u: 'soon', d: A, v: true }, note: { u: 3, d: A, v: 'ok' } })],
  },
];
vectors.merge = mergeCases.map((c) => {
  const forward = toEntities(c.inputs.reduce((s, e) => apply(s, e), emptyState()));
  const backward = toEntities([...c.inputs].reverse().reduce((s, e) => apply(s, e), emptyState()));
  const twice = toEntities([...c.inputs, ...c.inputs].reduce((s, e) => apply(s, e), emptyState()));
  assert.deepEqual(forward, backward); assert.deepEqual(forward, twice);
  return { name: c.name, inputs: c.inputs, expected: forward };
});

// First-sync dedupe: hand-made destinations with different ids on the same bucket.
{
  const fpR2 = 's3|abc123.r2.cloudflarestorage.com|images';
  const file = (dest, key, extra = {}) => ({ localFilename: 'a.png', objectKey: key, publicURL: `https://img.example.com/${key}`, destinationID: dest, destinationName: 'R2', mimeType: 'image/png', byteSize: 10, createdAt: 50, ...extra });
  const input = {
    destination: [
      { id: 'D-LOCAL', parts: { info: { u: 10, d: A, v: { fp: fpR2, name: 'R2', kind: 's3' } } } },
      { id: 'D-REMOTE', parts: { info: { u: 11, d: B, v: { fp: fpR2, name: 'Images', kind: 's3' } } } },
    ],
    record: [
      { id: 'E2', parts: { file: { u: 60, d: A, v: file('D-LOCAL', '2026/12/a.png') }, star: { u: 70, d: A, v: true } } },
      { id: 'E1', parts: { file: { u: 61, d: B, v: file('D-REMOTE', '2026/12/a.png') }, note: { u: 80, d: B, v: 'theirs' } } },
      { id: 'E3', parts: { file: { u: 62, d: B, v: file('D-REMOTE', '2026/12/b.png', { remoteDeletedAt: 55 }) } } },
      { id: 'E4', parts: { file: { u: 63, d: A, v: file('D-LOCAL', '2026/12/b.png') } } },
    ],
  };
  const out = toEntities(dedupe(apply(emptyState(), input), { u: 1000, d: A }));
  const byId = Object.fromEntries(out.record.map((e) => [e.id, e]));
  assert.equal(byId.E2.parts.deleted.v.mergedInto, 'E1');
  assert.equal(byId.E1.parts.star.v, true);
  assert.ok(!byId.E3.parts.deleted && !byId.E4.parts.deleted);
  vectors.dedupe = { by: { u: 1000, d: A }, input, expected: out };
}

writeFileSync(join(here, 'vectors.json'), JSON.stringify(vectors, null, 2) + '\n');
console.log('ok: sync reference checks passed; vectors.json written');
