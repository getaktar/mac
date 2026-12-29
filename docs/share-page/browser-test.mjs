// Checks the page's views in a real browser (docs/share-pages.md, "Page
// features"): sample pages from reference.mjs served by a local server that
// also answers DELETE, driven with puppeteer.
//
//   node docs/share-page/browser-test.mjs   (from a folder where `puppeteer`
//   resolves, or with NODE_PATH set to one; needs ffmpeg for the test video)
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { createServer } from 'node:http';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import assert from 'node:assert/strict';
import { buildPage, encrypt, base64url } from './reference.mjs';

const puppeteer = createRequire(join(process.cwd(), 'package.json'))('puppeteer');
const dir = mkdtempSync(join(tmpdir(), 'aktar-share-page-'));
execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc=duration=1:size=160x120:rate=10', '-pix_fmt', 'yuv420p', join(dir, 'clip.mp4')]);
const files = new Map(); // path -> [type, bytes]
const deleted = [];
const asked = []; // every path that was requested
const slow = { now: 0, most: 0 }; // downloads of /slow/ files at the same time
const put = (path, type, body) => files.set(path, [type, Buffer.from(body)]);
const server = createServer((req, res) => {
  const path = req.url.split('?')[0];
  if (req.method === 'DELETE') { deleted.push(path); files.delete(path); res.writeHead(204); res.end(); return; }
  asked.push(path);
  const f = files.get(path);
  if (!f) { res.writeHead(404); res.end(); return; }
  if (path.startsWith('/slow/')) {
    slow.most = Math.max(slow.most, ++slow.now);
    // The first files take the longest, so they arrive in another order.
    setTimeout(() => { slow.now--; res.writeHead(200, { 'Content-Type': f[0] }); res.end(f[1]); }, 200 - 15 * parseInt(path.slice(6), 10));
    return;
  }
  res.writeHead(200, { 'Content-Type': f[0] }); res.end(f[1]);
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${server.address().port}`;

// A WAV: a 440 Hz tone, 1 s unless told otherwise.
function wav(seconds = 1) {
  const rate = 8000, n = rate * seconds, b = Buffer.alloc(44 + n * 2);
  b.write('RIFF', 0); b.writeUInt32LE(36 + n * 2, 4); b.write('WAVEfmt ', 8); b.writeUInt32LE(16, 16); b.writeUInt16LE(1, 20); b.writeUInt16LE(1, 22);
  b.writeUInt32LE(rate, 24); b.writeUInt32LE(rate * 2, 28); b.writeUInt16LE(2, 32); b.writeUInt16LE(16, 34); b.write('data', 36); b.writeUInt32LE(n * 2, 40);
  for (let i = 0; i < n; i++) b.writeInt16LE(Math.round(Math.sin(i * 2 * Math.PI * 440 / rate) * 12000 * (i / n)), 44 + i * 2);
  return b;
}
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAEAAAAAwCAIAAAAuKetIAAAAQklEQVR42u3PMQ0AAAgDoL9/aSFGXAvIgEIyj5SlpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKSkpKTk4QLdAQAB/9S9BAAAAABJRU5ErkJggg==', 'base64');
put('/shot.png', 'image/png', png);
put('/shot2.png', 'image/png', png);
put('/tone.wav', 'audio/wav', wav());
put('/long.wav', 'audio/wav', wav(301));
for (let i = 0; i < 12; i++) put(`/slow/${i}.txt`, 'text/plain', `file ${i}\n`.repeat(i * 100));
put('/chapters.vtt', 'text/vtt', 'WEBVTT\n\n00:00.000 --> 00:00.500\nIntro\n\n00:00.500 --> 00:01.000\nMain part\n');
put('/subs.vtt', 'text/vtt', 'WEBVTT\n\n00:00.000 --> 00:01.000\nHello\n');
put('/data.csv', 'text/csv', 'name,size\n"a, b.png",12\nc.txt,3\n');
put('/clip.mp4', 'video/mp4', readFileSync(join(dir, 'clip.mp4')));
const created = new Date().toISOString();
const md = '# Title\n\nSome **bold** and `code` and [a link](https://example.com) and [bad](javascript:alert(1)).\n\n| a | b |\n|---|---|\n| 1 | x\\|y |\n\n- one\n- [x] two\n\n```js\nlet x = 1;\n```\n\n<script>alert(1)</script>\n';
// A report as an AI agent writes one: inline style and script, a link to its own heading, a link elsewhere,
// and what must not work: reaching the page around it, its storage, a script from another address, a form.
const reportHTML = (extra = '') => `<!doctype html><html><head><title>Report</title><style>h1{color:rgb(1,2,3)}</style></head><body>
<h1>Q4 report</h1><p><a id="toc" href="#end">End</a> <a id="out" href="https://example.com/">Site</a></p><canvas id="c"></canvas><div style="height:3000px"></div><h2 id="end">End</h2>
<script>
var r = { ran: true, origin: self.origin, referrer: document.referrer };
try { r.parent = parent.document.title; } catch (e) { r.parent = 'blocked'; }
try { r.hash = parent.location.hash; } catch (e) { r.hash = 'blocked'; }
try { localStorage.setItem('a', '1'); r.storage = 'open'; } catch (e) { r.storage = 'blocked'; }
try { r.cookie = document.cookie; } catch (e) { r.cookie = 'blocked'; }
try { top.location = 'about:blank'; r.top = 'open'; } catch (e) { r.top = 'blocked'; }
window.result = r;
</script><script src="${base}/evil.js"></script>${extra}</body></html>`;
put('/evil.js', 'text/javascript', 'window.evil = true;');
put('/big.html', 'text/html', reportHTML('<!--' + 'x'.repeat(3e6) + '-->'));
const pages = {
  'report.html': buildPage({ kind: 'text', lang: 'en', created, files: [{ name: 'q4.html', url: `${base}/q4.html`, size: 900, type: 'text/html' }], text: reportHTML(), syntax: 'html' }),
  'report-big.html': buildPage({ kind: 'file', lang: 'en', created, files: [{ name: 'big.html', url: `${base}/big.html`, size: 3000900, type: 'text/html' }] }),
  'file-audio.html': buildPage({ kind: 'file', lang: 'en', created, files: [{ name: 'tone.wav', url: `${base}/tone.wav`, size: 16044, type: 'audio/wav' }] }),
  'file-audio-long.html': buildPage({ kind: 'file', lang: 'en', created, files: [{ name: 'long.wav', url: `${base}/long.wav`, size: 4816044, type: 'audio/wav' }] }),
  'zip.html': buildPage({ kind: 'gallery', lang: 'en', created, files: Array.from({ length: 12 }, (_, i) => ({ name: `n${11 - i}.txt`, url: `${base}/slow/${i}.txt`, size: 900, type: 'text/plain' })) }),
  'file-video.html': buildPage({ kind: 'file', lang: 'en', created, files: [{ name: 'clip.mp4', url: `${base}/clip.mp4`, size: 9000, type: 'video/mp4', thumb: `${base}/shot.png`, captions: [{ url: `${base}/subs.vtt`, lang: 'en', label: 'English' }], chapters: `${base}/chapters.vtt` }] }),
  'file-csv.html': buildPage({ kind: 'file', lang: 'en', created, files: [{ name: 'data.csv', url: `${base}/data.csv`, size: 40, type: 'text/csv' }] }),
  'text-md.html': buildPage({ kind: 'text', lang: 'en', created, files: [{ name: 'notes.md', url: `${base}/notes.md`, size: md.length, type: 'text/markdown' }], text: md, syntax: 'markdown' }),
  'gallery.html': buildPage({ kind: 'gallery', lang: 'en', created, files: [
    { name: 'shot.png', url: `${base}/shot.png`, size: png.length, type: 'image/png' },
    { name: 'shot2.png', url: `${base}/shot2.png`, size: png.length, type: 'image/png' },
    { name: 'data.csv', url: `${base}/data.csv`, size: 40, type: 'text/csv' }] }),
  'steps.html': buildPage({ kind: 'gallery', lang: 'en', created, title: 'Steps <b>8 Dec</b>', steps: true, files: [
    { name: 'shot.png', url: `${base}/shot.png`, size: png.length, type: 'image/png', note: 'Open <i>Settings</i>\nthen Capture' },
    { name: 'shot2.png', url: `${base}/shot2.png`, size: png.length, type: 'image/png', note: 'y'.repeat(600) },
    { name: 'data.csv', url: `${base}/data.csv`, size: 40, type: 'text/csv' }] }),
  'gallery-one.html': buildPage({ kind: 'gallery', lang: 'en', created, files: [{ name: 'shot.png', url: `${base}/shot.png`, size: png.length, type: 'image/png' }] }),
  'themed.html': buildPage({ kind: 'file', lang: 'en', created, files: [{ name: 'shot.png', url: `${base}/shot.png`, size: png.length, type: 'image/png' }], theme: { preset: 'paper', accent: '#123456', name: 'ACME', logo: `${base}/shot.png`, footer: 'ACME Inc.', favicon: `${base}/shot.png` } }),
  'burn.html': buildPage({ kind: 'text', lang: 'en', created, files: [{ name: 'secret.txt', url: `${base}/secret.txt`, size: 6, type: 'text/plain' }], text: 'secret', syntax: null, burn: { delete: [`${base}/secret.txt`, `${base}/burn.html`] } }),
};
put('/secret.txt', 'text/plain', 'secret');
// Encrypted burn page: text in an AKE1 file, key in the fragment.
const rawKey = new Uint8Array(32).fill(7);
const sealed = await encrypt(new TextEncoder().encode('top secret'), { name: 'note.txt', type: 'text/plain; charset=utf-8', size: 10 }, { rawKey, noncePrefix: new Uint8Array(8) });
put('/note.aktar', 'application/octet-stream', sealed);
pages['burn-enc.html'] = buildPage({ kind: 'encrypted', lang: 'en', created, encrypted: { url: `${base}/note.aktar`, size: sealed.length, password: false }, burn: { delete: [`${base}/note.aktar`, `${base}/burn-enc.html`] } });
for (const [name, html] of Object.entries(pages)) put('/' + name, 'text/html; charset=utf-8', html);

const browser = await puppeteer.launch({ headless: true, args: ['--no-first-run', '--lang=en-US', '-AppleLanguages', '(en-US)', '--autoplay-policy=no-user-gesture-required'] });
const errors = [];
const page = await browser.newPage();
page.on('pageerror', (e) => errors.push(e.message));
page.on('console', (m) => { if (m.type() === 'error' && !/404|Failed to load resource|MEDIA_ERR|NotSupported/.test(m.text())) errors.push(m.text()); });
const ok = (name) => console.log('ok - ' + name);
const go = async (p) => { await page.goto(`${base}/${p}`, { waitUntil: 'networkidle0' }); };

await go('file-audio.html');
await page.waitForSelector('canvas.wave', { timeout: 5000 });
ok('audio shows a waveform');

// Decoding a long file would take hundreds of megabytes, so it isn't even fetched for a waveform.
const played = () => page.waitForFunction(() => document.querySelector('audio').readyState >= 1, { timeout: 5000 });
const fetches = [];
page.on('request', (q) => { if (q.resourceType() === 'fetch') fetches.push(new URL(q.url()).pathname); });
await go('file-audio.html');
await played();
assert.deepEqual(fetches, ['/tone.wav']);
await page.goto(`${base}/file-audio-long.html`, { waitUntil: 'domcontentloaded' }); // the player keeps its download open
await played();
await new Promise((r) => setTimeout(r, 300));
assert.deepEqual(fetches, ['/tone.wav']);
assert.equal(await page.$('canvas.wave'), null);
ok('long audio plays without a waveform');

await go('file-video.html');
assert.equal(await page.$eval('video', (v) => v.getAttribute('poster')), `${base}/shot.png`);
assert.equal(await page.$eval('video track', (t) => t.getAttribute('label')), 'English');
await page.waitForFunction(() => document.querySelectorAll('.chapters li').length === 2, { timeout: 5000 });
assert.deepEqual(await page.$$eval('.chapters li', (l) => l.map((x) => x.textContent)), ['0:00Intro', '0:00Main part']);
assert.ok(await page.$('select[aria-label="Speed"]'));
ok('video: poster, captions track, chapters, speed');

await go('file-csv.html');
await page.waitForSelector('table.data');
assert.deepEqual(await page.$$eval('table.data td', (l) => l.map((x) => x.textContent)), ['a, b.png', '12', 'c.txt', '3']);
ok('CSV file renders as a table');

await go('text-md.html');
assert.equal(await page.$eval('.md h1', (h) => h.textContent), 'Title');
assert.equal(await page.$eval('.md strong', (h) => h.textContent), 'bold');
assert.deepEqual(await page.$$eval('.md a', (l) => l.map((a) => a.getAttribute('href'))), ['https://example.com/']);
assert.equal(await page.$eval('.md td:last-child', (h) => h.textContent), 'x|y');
assert.equal(await page.$('.md script'), null);
assert.ok(await page.$eval('.md', (m) => m.textContent.includes('<script>alert(1)</script>')));
assert.equal(await page.$eval('.md input[type=checkbox]', (c) => c.checked), true);
await page.click('xpath/.//button[text()="Source"]');
assert.ok(await page.$('pre'));
ok('Markdown renders safely and toggles to source');

// An HTML file is shown as a page, cut off from the page around it.
const errorsBefore = errors.length;
for (const name of ['report.html#k=secret', 'report-big.html#k=secret']) {
  await go(name);
  const handle = await page.waitForSelector('iframe.report');
  assert.equal(await handle.evaluate((f) => f.getAttribute('sandbox')), 'allow-scripts allow-popups allow-popups-to-escape-sandbox');
  const frame = await handle.contentFrame();
  await frame.waitForFunction(() => window.result);
  assert.deepEqual(await frame.evaluate(() => window.result), { ran: true, origin: 'null', referrer: '', parent: 'blocked', hash: 'blocked', storage: 'blocked', cookie: 'blocked', top: 'blocked' });
  assert.equal(await frame.evaluate(() => window.evil), undefined, 'no script from another address');
  assert.equal(await frame.$eval('h1', (h) => getComputedStyle(h).color), 'rgb(1, 2, 3)');
  assert.equal(await frame.evaluate(() => document.compatMode), 'CSS1Compat');
  await frame.$eval('#toc', (a) => a.click());
  await frame.waitForFunction(() => scrollY > 1000);
  assert.ok((await handle.boundingBox()).width > 700, 'as wide as the window');
  const opened = new Promise((r) => browser.once('targetcreated', r));
  await frame.evaluate(() => scrollTo(0, 0));
  await (await frame.$('#out')).click();
  assert.equal((await opened).url(), 'https://example.com/');
  await (await (await opened).page())?.close();
  assert.equal(new URL(page.url()).pathname, '/' + name.split('#')[0], 'the page itself stays');
}
errors.length = errorsBefore; // the refusals above are logged as errors
await go('report.html');
assert.equal(await page.$eval('meta[name=description]', (m) => m.content), '900 B \u00b7 HTML');
await page.click('xpath/.//button[text()="Source"]');
assert.equal(await page.$('iframe'), null);
assert.match(await page.$eval('pre', (p) => p.textContent), /^<!doctype html>/);
await page.click('xpath/.//button[text()="Formatted"]');
await page.waitForSelector('iframe.report');
await go('report.html?embed=1');
assert.equal(await page.$eval('iframe.report', (f) => Math.round(f.getBoundingClientRect().height)), await page.evaluate(() => innerHeight));
errors.length = errorsBefore;
ok('HTML report: shown as a page, sandboxed, its own links work, Source');

await go('gallery.html');
await page.click('a.tile');
await page.waitForSelector('.lb img');
assert.match(await page.$eval('.lbbar span', (s) => s.textContent), /shot\.png\s+1 \/ 2/);
await page.keyboard.press('ArrowRight');
assert.match(await page.$eval('.lbbar span', (s) => s.textContent), /shot2\.png\s+2 \/ 2/);
await page.keyboard.press('Escape');
assert.equal(await page.$('.lb'), null);
ok('gallery lightbox: open, next, Esc');

// WebKit only waits with a lazy picture when it knows about `loading` before `src`.
await go('gallery.html');
for (const names of await page.$$eval('.thumb img', (l) => l.map((i) => i.getAttributeNames()))) assert.ok(names.indexOf('loading') < names.indexOf('src'));
ok('gallery pictures are lazy before they have an address');

// Download all: several files at once, in the gallery's order inside the ZIP.
await go('zip.html');
await page.evaluate(() => { const make = URL.createObjectURL; URL.createObjectURL = (blob) => { window.zip = blob; return make(blob); }; });
await page.click('.btn.primary');
await page.waitForFunction(() => window.zip, { timeout: 10000 });
const zipped = join(dir, 'files.zip');
writeFileSync(zipped, Buffer.from(await page.evaluate(async () => { const b = new Uint8Array(await window.zip.arrayBuffer()); let s = ''; for (const c of b) s += String.fromCharCode(c); return btoa(s); }), 'base64'));
execFileSync('unzip', ['-tq', zipped]); // checks every CRC
assert.deepEqual(execFileSync('unzip', ['-Z1', zipped], { encoding: 'utf8' }).trim().split('\n'), Array.from({ length: 12 }, (_, i) => `n${11 - i}.txt`));
assert.equal(execFileSync('unzip', ['-p', zipped, 'n9.txt'], { encoding: 'utf8' }), 'file 2\n'.repeat(200));
assert.equal(slow.most, 5);
ok('Download all: five at a time, order and checksums right');

// One file is gone: no ZIP, the button says so and works again, and no further file is started.
const kept = files.get('/slow/1.txt');
files.delete('/slow/1.txt');
await go('zip.html');
asked.length = 0;
await page.click('.btn.primary');
await page.waitForFunction(() => !document.querySelector('.btn.primary').disabled, { timeout: 10000 });
await new Promise((r) => setTimeout(r, 400));
assert.equal(asked.filter((p) => p.startsWith('/slow/')).length, 5);
assert.match(await page.$eval('.btn.primary', (b) => b.textContent), /failed/i);
files.set('/slow/1.txt', kept);
ok('Download all stops when a file is missing');

// Older galleries: no numbers, no notes, the file count as the heading.
await go('gallery.html');
assert.equal(await page.$('.tile .num'), null);
assert.equal(await page.$('.tile .note'), null);
assert.equal(await page.$eval('h1', (h) => h.textContent), '3 files');
ok('gallery without notes or steps is unchanged');

// The others were deleted: the last file's name instead of a count.
await go('gallery-one.html');
assert.equal(await page.$eval('h1', (h) => h.textContent), 'shot.png');
assert.equal(await page.$eval('p.meta', (p) => p.textContent), '127 B');
assert.equal((await page.$$('.tile')).length, 1);
ok('gallery with one file left shows its name');

await go('steps.html');
assert.equal(await page.$eval('h1', (h) => h.textContent), 'Steps <b>8 Dec</b>');
assert.equal(await page.title(), 'Steps <b>8 Dec</b>');
assert.deepEqual(await page.$$eval('.tile .num', (l) => l.map((x) => x.textContent)), ['1', '2', '3']);
assert.equal(await page.$('.tile .note i'), null, 'notes are text, not HTML');
assert.equal(await page.$eval('.tile .note', (n) => n.textContent), 'Open <i>Settings</i>\nthen Capture');
assert.equal(await page.$eval('.tile .note', (n) => getComputedStyle(n).whiteSpace), 'pre-line');
assert.ok((await page.$eval('.tile .note', (n) => n.getBoundingClientRect().height)) > 20, 'the line break is kept');
assert.equal(await page.$$eval('.tile .note', (l) => l[1].textContent.length), 500);
assert.equal(await page.$$eval('.tile .note', (l) => l.length), 2);
const accent = await page.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--acc').trim());
assert.equal(await page.$eval('.tile .num', (n) => getComputedStyle(n).backgroundColor), await page.evaluate((c) => { const d = document.createElement('div'); d.style.color = c; document.body.appendChild(d); const v = getComputedStyle(d).color; d.remove(); return v; }, accent));
await page.click('a.tile');
await page.waitForSelector('.lb img');
assert.equal(await page.$eval('.lbbar .num', (n) => n.textContent), '1');
assert.equal(await page.$eval('.lbnote', (n) => n.textContent), 'Open <i>Settings</i>\nthen Capture');
await page.keyboard.press('ArrowRight');
assert.equal(await page.$eval('.lbbar .num', (n) => n.textContent), '2');
assert.equal(await page.$eval('.lbnote', (n) => n.textContent.length), 500);
await page.keyboard.press('Escape');
ok('steps: title, numbers in the accent colour, notes under the image and in the lightbox');

await go('gallery.html?embed=1');
assert.ok(await page.$eval('html', (h) => h.classList.contains('embed')));
assert.equal(await page.$eval('.top', (r) => getComputedStyle(r).display), 'none');
assert.equal(await page.$eval('footer a', (a) => a.href), `${base}/gallery.html`);
ok('embed view hides chrome and links to the page');

await go('file-csv.html');
const context = browser.defaultBrowserContext();
await context.overridePermissions(base, ['clipboard-read', 'clipboard-write', 'clipboard-sanitized-write']);
await page.click('xpath/.//button[text()="Copy embed code"]');
const code = await page.evaluate(() => navigator.clipboard.readText());
assert.equal(code, `<iframe src="${base}/file-csv.html?embed=1" title="data.csv" width="640" height="600" style="border:0;max-width:100%" loading="lazy" allowfullscreen></iframe>`);
ok('embed code');

await go('themed.html');
assert.equal(await page.$eval('.host span', (s) => s.textContent), 'ACME');
assert.equal(await page.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue('--acc').trim()), '#123456');
assert.equal(await page.$eval('link[rel=icon]', (l) => l.href), `${base}/shot.png`);
assert.match(await page.$eval('footer', (f) => f.textContent), /ACME Inc\.Shared with Aktar/);
ok('theme: preset, accent, logo, footer, favicon');

await go('burn.html');
assert.equal(await page.$('pre'), null);
await page.click('xpath/.//button[text()="Read the message"]');
await page.waitForSelector('pre');
await page.waitForFunction(() => document.body.innerText.includes('read and deleted'));
assert.deepEqual(deleted.sort(), ['/burn.html', '/secret.txt']);
ok('burn after reading: shown once, then deleted');

deleted.length = 0;
await page.goto(`${base}/burn-enc.html#k=${base64url(rawKey)}`, { waitUntil: 'networkidle0' });
await page.click('xpath/.//button[text()="Read the message"]');
await page.waitForFunction(() => document.body.innerText.includes('top secret'));
assert.ok(await page.$('pre'), 'the message is shown as text');
await page.waitForFunction(() => document.body.innerText.includes('read and deleted'));
assert.deepEqual(deleted.sort(), ['/burn-enc.html', '/note.aktar']);
ok('encrypted burn page decrypts, then deletes');

// A key that doesn't open it: the error is shown and nothing is deleted.
deleted.length = 0;
put('/note.aktar', 'application/octet-stream', sealed);
put('/burn-enc.html', 'text/html; charset=utf-8', pages['burn-enc.html']);
await page.goto('about:blank');
await page.goto(`${base}/burn-enc.html#k=${base64url(new Uint8Array(32).fill(9))}`, { waitUntil: 'networkidle0' });
await page.click('xpath/.//button[text()="Read the message"]');
await page.waitForSelector('.card .error');
assert.ok(!(await page.evaluate(() => document.body.innerText.includes('couldn’t be deleted'))));
assert.deepEqual(deleted, []);
// No key at all: the message isn't offered.
await page.goto(`${base}/burn-enc.html`, { waitUntil: 'networkidle0' });
assert.equal(await page.$('xpath/.//button[text()="Read the message"]'), null);
assert.match(await page.evaluate(() => document.body.innerText), /missing its key/);
assert.deepEqual(deleted, []);
ok('encrypted burn page keeps the message when it can\'t be opened');

assert.deepEqual(errors.filter((e) => !/OperationError|damaged/.test(e)), []);
await browser.close();
server.close();
rmSync(dir, { recursive: true, force: true });
