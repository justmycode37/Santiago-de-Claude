// The two sources of platforms compared (src/platform-source.ts): the Swiss file (platforms.bin, the whole country)
// and the engine's tiles (a few around the view), on a first visit that opens at Zürich HB.
//
//   node tools/perf/platform-sources.mjs <dist> --engine http://127.0.0.1:8111 [--runs 3] [--modes file,tiles,both]
//                                        [--at 8.5403,47.3782] [--clock 2026-12-10T10:00] [--throttle]
//
// The engine must list a set of platform tiles in its meta: tools/dach/mock-engine.mjs --tiles <dir> before the
// reference engine, with tiles made by tools/dach/platform-tiles.mts, until the engine writes its own. The modes are
// the app's ?platforms=: file (the tiles left alone: what an engine without tiles gives), tiles (the file not
// loaded), both (neither said, as the app runs: the file draws the Swiss stops it has, the tiles every other station).
// Per run, with an empty cache and no service worker: the page opens where it was last (Zürich HB, set as the last
// location) and is zoomed in on the station as soon as the map is there; measured are
//   firstDotMs   from the navigation's start to the first platform drawn (a dot of the map's layer on the screen)
//   bytes        what was fetched for the platforms, as it came over the wire: the file and its worker, the tiles
//   before       what had come by the first dot: of the platforms (the file, its worker, tiles) and of everything the
//                page fetched; tileAfterDotMs: when the first tile was asked for, from the first dot (negative: before)
//   busy         how busy this machine's processors were during the run (all cores, %), and its free memory
//   heapMB       the page's JavaScript heap and its buffers after a garbage collection, 4 s after the dots showed
//   held         what the source holds: the file's columns, or the tiles kept (their bytes, stations and edges)
// Needs playwright-core and a Chromium: PLAYWRIGHT_DIR (default ~/dach-h/pw), CHROMIUM (default Playwright's own).
// Never Microsoft Edge.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import zlib from 'node:zlib';

const args = process.argv.slice(2);
const opt = (name, dflt = null) => { const i = args.indexOf('--' + name); return i < 0 ? dflt : args[i + 1]; };
const root = path.resolve(args[0] || 'dist');
const ENGINE = (opt('engine', 'http://127.0.0.1:8111')).replace(/\/$/, '');
const RUNS = Number(opt('runs', 3));
const MODES = opt('modes', 'file,tiles,both').split(',');
const AT = opt('at', '8.5403,47.3782').split(',').map(Number);
const CLOCK = opt('clock', '2026-12-10T10:00');

/** The processors' times so far, all cores: [busy, all]. */
function cpuTimes() { let busy = 0, all = 0; for (const c of os.cpus()) { const t = c.times; busy += t.user + t.sys + t.nice + t.irq; all += t.user + t.sys + t.nice + t.irq + t.idle; } return [busy, all]; }
const busyOf = (a, b) => Math.round(((b[0] - a[0]) / Math.max(1, b[1] - a[1])) * 100);

const pwDir = process.env.PLAYWRIGHT_DIR || path.join(os.homedir(), 'dach-h', 'pw');
const { chromium } = createRequire(path.join(pwDir, 'x.js'))('playwright-core');
function chromiumPath() {
  if (process.env.CHROMIUM) return process.env.CHROMIUM;
  const base = path.join(process.env.LOCALAPPDATA || path.join(os.homedir(), '.cache'), 'ms-playwright');
  const dirs = fs.existsSync(base) ? fs.readdirSync(base).filter((d) => /^chromium-\d+$/.test(d)).sort((a, b) => Number(b.split('-')[1]) - Number(a.split('-')[1])) : [];
  for (const d of dirs) for (const rel of ['chrome-win64/chrome.exe', 'chrome-win/chrome.exe', 'chrome-linux/chrome', 'chrome-mac/Chromium.app/Contents/MacOS/Chromium']) {
    const p = path.join(base, d, rel);
    if (fs.existsSync(p)) return p;
  }
  return undefined;
}

// dist/ as a static host sends it: text zipped, the rest as it is
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.webp': 'image/webp', '.woff2': 'font/woff2', '.bin': 'application/octet-stream', '.pbf': 'application/x-protobuf', '.wasm': 'application/wasm' };
const server = http.createServer((req, res) => {
  const rel = decodeURIComponent(new URL(req.url, 'http://x').pathname).replace(/\/$/, '/index.html');
  const file = path.join(root, rel);
  if (!file.startsWith(root) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) { res.writeHead(404).end(); return; }
  const type = TYPES[path.extname(file)] || 'application/octet-stream';
  const body = fs.readFileSync(file), zip = /^(text|application\/json|image\/svg)/.test(type) && /\bgzip\b/.test(String(req.headers['accept-encoding'] || ''));
  res.writeHead(200, { 'Content-Type': type, 'Cache-Control': 'no-cache', ...(zip ? { 'Content-Encoding': 'gzip' } : {}) });
  res.end(zip ? zlib.gzipSync(body) : body);
});
await new Promise((ok) => server.listen(0, '127.0.0.1', ok));
const SITE = 'http://127.0.0.1:' + server.address().port;

const browser = await chromium.launch({ executablePath: chromiumPath(), args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--enable-webgl'] });
const results = {};
for (let run = 0; run < RUNS; run++) {
  for (const mode of MODES) {
    const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true, deviceScaleFactor: 2, locale: 'en-GB', serviceWorkers: 'block' });
    await ctx.addInitScript(([at]) => {
      try { localStorage.setItem('onboarding', 'done'); localStorage.setItem('lastLocation', JSON.stringify(at)); } catch { /* (a page without storage) */ }
      // zoomed in on the station as soon as the map is there; then the first dot drawn
      const tick = () => {
        // (before the app has made its map, the page's `map` is the element of that id)
        const m = window.map && typeof window.map.jumpTo === 'function' ? window.map : null;
        if (m && !window.__zoomed) { window.__zoomed = true; m.jumpTo({ center: at, zoom: 17.5, pitch: 0, bearing: 0 }); }
        if (m && m.getLayer && m.getLayer('platform-dot')) {
          const n = m.queryRenderedFeatures({ layers: ['platform-dot'] }).length;
          if (n) { window.__firstDot = { ms: Math.round(performance.now()), dots: n, wall: performance.timeOrigin + performance.now() }; return; }
        }
        requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    }, [AT]);
    const page = await ctx.newPage();
    const cdp = await ctx.newCDPSession(page);
    await cdp.send('Network.enable');
    if (args.includes('--throttle')) {
      await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
      await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
    }
    const urls = new Map(), bytes = { file: 0, worker: 0, tiles: 0, tileRequests: 0, tilesEmpty: 0 };
    // every request with when it was sent and when it had come (the browser's clock, ms), to say what came before the first dot
    const sent = new Map(), came = [];
    let workerAt = 0;
    const cpu0 = cpuTimes();
    cdp.on('Network.requestWillBeSent', (e) => { urls.set(e.requestId, e.request.url); sent.set(e.requestId, { wall: e.wallTime * 1000, ts: e.timestamp }); });
    // (the worker's script is fetched by the worker's own target, which this session does not see: its size as sent)
    page.on('worker', (w) => { const f = path.join(root, new URL(w.url()).pathname); if (/platforms-worker/.test(w.url()) && fs.existsSync(f)) { bytes.worker += zlib.gzipSync(fs.readFileSync(f)).length; workerAt = Date.now(); } });
    cdp.on('Network.loadingFinished', (e) => {
      const u = urls.get(e.requestId) || '', s = sent.get(e.requestId);
      const kind = /\/platforms(-[\w-]+)?\.bin$/.test(u) ? 'file' : /platforms-worker/.test(u) ? 'worker' : /\.pf1$/.test(u) ? 'tile' : '';
      if (s) came.push({ kind, start: s.wall, end: s.wall + (e.timestamp - s.ts) * 1000, bytes: e.encodedDataLength });
      if (/\/platforms(-[\w-]+)?\.bin$/.test(u)) bytes.file += e.encodedDataLength;
      else if (/platforms-worker/.test(u)) bytes.worker += e.encodedDataLength;
      else if (/\.pf1$/.test(u)) { bytes.tiles += e.encodedDataLength; bytes.tileRequests++; }
    });
    const errors = [];
    page.on('pageerror', (e) => errors.push(String(e).slice(0, 200)));
    const query = `kante=${encodeURIComponent(ENGINE)}&clock=${encodeURIComponent(CLOCK)}&intro=0` + (mode === 'both' ? '' : `&platforms=${mode}`);
    await page.goto(`${SITE}/?${query}`, { waitUntil: 'commit', timeout: 120000 });
    let first = null;
    try { first = await (await page.waitForFunction(() => window.__firstDot, null, { timeout: 90000, polling: 50 })).jsonValue(); } catch { /* (no dot: said below) */ }
    await page.waitForTimeout(4000);
    await cdp.send('HeapProfiler.enable');
    await cdp.send('HeapProfiler.collectGarbage');
    await cdp.send('HeapProfiler.collectGarbage');
    const heap = await cdp.send('Runtime.getHeapUsage');
    const stats = await page.evaluate(() => (window.PLATFORM_STATS ? window.PLATFORM_STATS() : null));
    const dotAt = first?.wall ?? Infinity, tileStarts = [...sent].filter(([id]) => /\.pf1$/.test(urls.get(id) || '')).map(([, s]) => s.wall);
    const before = {
      platforms: came.filter((r) => r.kind && r.end <= dotAt).reduce((n, r) => n + r.bytes, 0) + (workerAt && workerAt <= dotAt + 50 ? bytes.worker : 0),
      all: came.filter((r) => r.end <= dotAt).reduce((n, r) => n + r.bytes, 0),
      tilesAsked: tileStarts.filter((t) => t <= dotAt).length,
      tileAfterDotMs: tileStarts.length && first ? Math.round(Math.min(...tileStarts) - dotAt) : null,
    };
    const res = { mode, firstDotMs: first?.ms ?? null, dotsOnScreen: first?.dots ?? 0, bytes, before, busy: busyOf(cpu0, cpuTimes()), freeGB: Math.round(os.freemem() / 1e8) / 10,
      heapMB: Math.round(((heap.usedSize || 0) + (heap.backingStorageSize || 0)) / 1e4) / 100, heapUsedMB: Math.round((heap.usedSize || 0) / 1e4) / 100,
      held: stats && { dots: stats.dots, file: stats.file, tiles: { tiles: stats.tiles.tiles, stations: stats.tiles.stations, edges: stats.tiles.edges, keptBytes: stats.tiles.keptBytes, requests: stats.tiles.requests, cancelled: stats.tiles.cancelled, failed: stats.tiles.failed } },
      errors };
    (results[mode] ||= []).push(res);
    console.log(JSON.stringify(res));
    await ctx.close();
  }
}
const med = (list) => { const v = list.filter((x) => x != null).sort((a, b) => a - b); return v.length ? v[Math.floor(v.length / 2)] : null; };
// median and spread (lowest – highest) of each measure, per mode: the modes are run in turn, so they share the machine's moments
const spread = (list) => { const v = list.filter((x) => x != null).sort((a, b) => a - b); return v.length ? `${v[Math.floor(v.length / 2)]} (${v[0]} – ${v[v.length - 1]})` : '-'; };
console.log('SPREAD: median (lowest – highest), ' + RUNS + ' runs each, in turn' + (args.includes('--throttle') ? ', 9 Mbit/s, 60 ms, CPU ÷ 4' : ''));
for (const [mode, list] of Object.entries(results)) {
  console.log(JSON.stringify({ mode, firstDotMs: spread(list.map((r) => r.firstDotMs)), platformBytesBeforeDot: spread(list.map((r) => r.before.platforms)), allBytesBeforeDot: spread(list.map((r) => r.before.all)),
    tilesAskedBeforeDot: spread(list.map((r) => r.before.tilesAsked)), tileAfterDotMs: spread(list.map((r) => r.before.tileAfterDotMs)), fetchedBytes: spread(list.map((r) => r.bytes.file + r.bytes.worker + r.bytes.tiles)),
    heapMB: spread(list.map((r) => r.heapMB)), keptTileStations: spread(list.map((r) => r.held?.tiles.stations ?? 0)), busyPct: spread(list.map((r) => r.busy)), freeGB: spread(list.map((r) => r.freeGB)) }));
}
console.log('MEDIAN');
for (const [mode, list] of Object.entries(results)) {
  console.log(JSON.stringify({ mode, firstDotMs: med(list.map((r) => r.firstDotMs)), fetchedBytes: med(list.map((r) => r.bytes.file + r.bytes.worker + r.bytes.tiles)),
    file: med(list.map((r) => r.bytes.file)), worker: med(list.map((r) => r.bytes.worker)), tiles: med(list.map((r) => r.bytes.tiles)), tileRequests: med(list.map((r) => r.bytes.tileRequests)),
    heapMB: med(list.map((r) => r.heapMB)), heldFileBytes: med(list.map((r) => r.held?.file?.bytes ?? 0)), heldTileBytes: med(list.map((r) => r.held?.tiles.keptBytes ?? 0)),
    heldStations: med(list.map((r) => (r.held?.file?.stops ?? 0) + (r.held?.tiles.stations ?? 0))) }));
}
await browser.close();
server.close();
