// Time from a tap on AR (a planned trip's footer) to the first picture each of its readers has processed: the sign
// reader (Tesseract, Scan's 'scan:words' event), the vehicle detector (YOLOX) and the display reader (PP-OCR) in
// onnxruntime-web. The camera is Chromium's fake one, fed with a vehicle display (tools/fixtures/ppocr-display-near.png
// on a grey frame, made with ffmpeg). Needs the live Kante engine (the trip) and the CDNs (tesseract.js, onnxruntime,
// Hugging Face). The CDNs' files are recorded on first use and replayed from then on (REPLAY_DIR, default
// ~/perf-bench/replay/, shared with the other benches) from a local server, so a slow CDN does not decide the result;
// Tesseract's worker still fetches its own files live.
//   node ~/perf-bench/serve.mjs dist 8150 &
//   node tools/perf/ar-bench.mjs http://127.0.0.1:8150/ [runs] [--throttle] [--camera-ms 600]
// --camera-ms: the camera answers that much later (a phone's camera takes a moment to start; the fake one does not).
// Each run is a fresh browser (nothing cached). Also timed: Scan's screen up (`screen`), the camera playing (`video`),
// AR's layer and its first line of guidance (`layer`, `info`), the first vehicle box (`box`; the fixture has none).
// -v: the sessions made, the console's AR messages and what was downloaded after the tap.
import { createRequire } from 'node:module';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import http from 'node:http';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
const require = createRequire((process.env.PW || process.env.HOME + '/perf-bench/node_modules') + '/');
const { chromium } = require('playwright-core');

const EXE = process.env.CHROME || process.env.HOME + '/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';
const args = process.argv.slice(2);
const url = args[0] || 'http://127.0.0.1:8150/';
const runs = Number(args[1]) || 3;
const throttle = args.includes('--throttle');
const cameraMs = args.includes('--camera-ms') ? Number(args[args.indexOf('--camera-ms') + 1]) : 0;
const noop = () => {};
const log = args.includes('-v') ? (...a) => console.error(new Date().toISOString().slice(14, 23), ...a) : noop;
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const cam = path.join(os.tmpdir(), 'ar-bench-cam.mjpeg');
if (!fs.existsSync(cam)) execFileSync('ffmpeg', ['-loglevel', 'error', '-y', '-loop', '1', '-i', path.join(ROOT, 'tools/fixtures/ppocr-display-near.png'),
  '-vf', 'pad=1280:720:100:225:0x303030,format=yuv420p', '-t', '4', '-r', '15', cam]);

const CACHE = process.env.REPLAY_DIR || process.env.HOME + '/perf-bench/replay/';
fs.mkdirSync(CACHE, { recursive: true });
const REPLAYED = /^https:\/\/(cdn\.jsdelivr\.net|unpkg\.com|huggingface\.co)\//;
const hashOf = (u) => crypto.createHash('sha1').update(u).digest('hex');
async function record(u) {
  const k = CACHE + hashOf(u);
  if (fs.existsSync(k + '.json')) return true;
  const r = await fetch(u);   // (Hugging Face: through its redirect)
  if (!r.ok) return false;
  fs.writeFileSync(k + '.bin', Buffer.from(await r.arrayBuffer()));
  fs.writeFileSync(k + '.json', JSON.stringify({ url: u, status: 200, headers: { 'content-type': r.headers.get('content-type') || 'application/octet-stream' } }));
  return true;
}
// served as the CDNs do: cross-origin, cached for good, text and wasm compressed (once, off the server's thread)
const gzipped = new Map();
const squeeze = (k) => {
  if (!gzipped.has(k)) gzipped.set(k, new Promise((ok, fail) => zlib.gzip(fs.readFileSync(k + '.bin'), { level: 6 }, (e, b) => (e ? fail(e) : ok(b)))));
  return gzipped.get(k);
};
const isText = (type) => /text|javascript|json|css|wasm/.test(type);
// (compressed before the browser starts, not while a run waits for them)
await Promise.all(fs.readdirSync(CACHE).filter((f) => f.endsWith('.json')).map((f) => [CACHE + f.slice(0, -5), JSON.parse(fs.readFileSync(CACHE + f))])
  .filter(([, m]) => REPLAYED.test(m.url || '') && isText(m.headers['content-type'] || '')).map(([k]) => squeeze(k)));
const replay = http.createServer(async (req, res) => {
  const k = CACHE + req.url.slice(1).replace(/[^0-9a-f]/g, '');
  if (!fs.existsSync(k + '.json')) { res.writeHead(404); return res.end(); }
  const type = JSON.parse(fs.readFileSync(k + '.json')).headers['content-type'];
  let body = fs.readFileSync(k + '.bin');
  const text = isText(type);
  if (text) body = await squeeze(k);
  res.writeHead(200, { 'Content-Type': type, ...(text ? { 'Content-Encoding': 'gzip' } : {}), 'Content-Length': body.length,
    'Cache-Control': 'public, max-age=31536000, immutable', 'Access-Control-Allow-Origin': '*' });
  res.end(body);
}).listen(0, '127.0.0.1');
await new Promise((r) => replay.once('listening', r));
const LOCAL = 'http://127.0.0.1:' + replay.address().port + '/';

async function once() {
  const browser = await chromium.launch({ executablePath: EXE, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist',
    '--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream', '--use-file-for-fake-video-capture=' + cam] });
  const killer = setTimeout(() => browser.close(), 240000);   // a run that hangs (the live engine, a CDN) fails
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block',
    permissions: ['camera'] });
  await ctx.addInitScript(([cameraMs]) => {
    try {
      localStorage.setItem('onboarding', 'done');
      localStorage.setItem('app-extensions', JSON.stringify({ v: 1, on: { ar: true } }));
    } catch {}
    // the first time each reader has processed a picture (performance.now())
    const t = window.__ar = { tap: 0, words: 0, runs: {} };
    addEventListener('scan:words', () => { if (!t.words) t.words = performance.now(); });
    const wrap = () => {
      const S = window.ort && window.ort.InferenceSession;
      if (!S || S.__wrapped) return;
      S.__wrapped = true;
      const create = S.create;
      S.create = async function (...a) {
        const c0 = performance.now();
        const s = await create.apply(this, a);
        const run = s.run.bind(s), name = s.inputNames.join(',');
        (t.made = t.made || []).push([name, Math.round(c0 - t.tap), Math.round(performance.now() - t.tap)]);
        s.run = async (...b) => { const r = await run(...b); if (!t.runs[name]) t.runs[name] = performance.now(); return r; };
        return s;
      };
    };
    // as soon as onnxruntime's script defines it (a session can be made in the same task)
    let ortV;
    Object.defineProperty(window, 'ort', { configurable: true, get: () => ortV, set: (v) => { ortV = v; wrap(); } });
    // the screen: Scan's (.sv) up, its camera playing, AR's layer on it and its first line of guidance, the first box
    const mark = (k, ok) => { if (t.tap && !t[k] && ok()) t[k] = performance.now(); };
    const look = () => {
      const v = document.querySelector('.sv video');
      mark('screen', () => document.querySelector('.sv'));
      mark('video', () => v && v.readyState >= 2 && v.currentTime > 0);
      mark('layer', () => document.querySelector('.ar-layer'));
      mark('info', () => { const i = document.querySelector('.ar-info'); return i && i.textContent.trim() && i.offsetParent; });
      mark('box', () => document.querySelector('.ar-boxes > *'));
      requestAnimationFrame(look);
    };
    requestAnimationFrame(look);
    if (cameraMs && navigator.mediaDevices) {
      const gum = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
      navigator.mediaDevices.getUserMedia = (c) => new Promise((r) => setTimeout(r, cameraMs)).then(() => gum(c));
    }
  }, [cameraMs]);
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Fetch.enable', { patterns: [{ urlPattern: 'https://*' }] });
  cdp.on('Fetch.requestPaused', async (e) => {
    try {
      if (e.request.method === 'GET' && REPLAYED.test(e.request.url) && await record(e.request.url)) {
        await cdp.send('Fetch.continueRequest', { requestId: e.requestId, url: LOCAL + hashOf(e.request.url) });
      } else await cdp.send('Fetch.continueRequest', { requestId: e.requestId });
    } catch (err) {
      // (a request left paused would never end: failed, and said)
      console.error('replay:', e.request.url.slice(0, 100), String(err).slice(0, 120));
      cdp.send('Fetch.failRequest', { requestId: e.requestId, errorReason: 'Failed' }).catch(() => {});
    }
  });
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
  page.on('console', (m) => { if (/^AR|ort\.|wasm/.test(m.text()) && !/CleanUnused/.test(m.text()) && m.type() !== 'log') log('console', m.type(), m.text().slice(0, 300)); });
  log('page');
  await page.goto(url, { waitUntil: 'load', timeout: 120000 });
  await page.waitForFunction(() => window.map && window.map.loaded && window.map.loaded(), null, { timeout: 120000 });
  // a trip from beside Bern station to Thun, its first journey shown
  await page.evaluate(() => { window.map.jumpTo({ center: [7.4372, 46.9483], zoom: 16 }); window.showDestinationJourney({ title: 'Thun', lngLat: [7.6297, 46.7548] }); });
  for (let i = 0; i < 120 && !(await page.$('.ar-trip')); i++) {
    const row = await page.$('.jrow');
    if (row && i % 10 === 5) await row.click().catch(() => {});
    await page.waitForTimeout(500);
  }
  log('trip');
  await page.waitForSelector('.ar-trip', { timeout: 5000 });
  log('AR button');
  if (throttle) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  await page.evaluate(() => { window.__ar.tap = performance.now(); document.querySelector('.ar-trip').click(); });
  log('tapped');
  await page.waitForFunction(() => window.__ar.words && Object.keys(window.__ar.runs).length >= 2, null, { timeout: 120000, polling: 50 }).catch(() => log('not all readers within 2 min'));
  const r = await page.evaluate(() => {
    const t = window.__ar, ms = (x) => (x ? Math.round(x - t.tap) : null);
    return { screen: ms(t.screen), video: ms(t.video), layer: ms(t.layer), info: ms(t.info), box: ms(t.box), words: ms(t.words),
      ...Object.fromEntries(Object.entries(t.runs).map(([k, v]) => [k, ms(v)])) };
  });
  log('sessions made (input, from, to):', JSON.stringify(await page.evaluate(() => window.__ar.made)));
  // -v: what was downloaded after the tap, from when to when
  if (log !== noop) for (const [n, a, b] of await page.evaluate(() => performance.getEntriesByType('resource').filter((e) => e.startTime >= window.__ar.tap)
    .map((e) => [e.name.replace(/^https?:\/\/[^/]+\//, '').slice(0, 80), Math.round(e.startTime - window.__ar.tap), Math.round(e.responseEnd - window.__ar.tap)]))) log('  ', a, '→', b, n);
  clearTimeout(killer);
  await browser.close();
  return { ...r, errors };
}

const all = [];
for (let i = 0; i < runs; i++) {
  try { const r = await once(); all.push(r); console.log(JSON.stringify(r)); } catch (e) { console.log('FAILED', e.message.split('\n')[0]); }
}
replay.close();
const med = (v) => { v = v.filter((x) => x != null).sort((a, b) => a - b); return v[Math.floor(v.length / 2)]; };
const keys = [...new Set(all.flatMap((r) => Object.keys(r)))].filter((k) => k !== 'errors');
console.log('MEDIAN', Object.fromEntries(keys.map((k) => [k, med(all.map((r) => r[k]))])));
