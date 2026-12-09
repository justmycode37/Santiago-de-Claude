// What the tilted map's warm-up costs and what it saves: bytes fetched while the map stands flat after it is first
// drawn, and how long a tilt (a double tap: 45°, src/app/follow-cam.ts) then takes until the land and every tile
// of the tilted view are drawn, with the bytes that took.
//
//   node tools/perf/tilt-load.mjs <url> [runs] [--at <lng,lat>] [--wait <ms>] [--fast] [--slow] [--save-data] [-t] [--replay <port> <cert.pem>]
// -t lists the tiles fetched while flat and for the tilt.
//
// --wait: how long the map stands flat before the tilt (default 10000). Throttled like a phone on a good connection
// (9 Mbit/s, 60 ms, CPU 4× slower); --slow: 1.6 Mbit/s, 150 ms, reported as 3g (navigator.connection.effectiveType);
// --fast: not throttled. --save-data reports the data saver on (navigator.connection.saveData). The service worker
// runs, as on a phone. --replay <port> <cert.pem>: the other sites from tools/perf/replay-server.mjs, as in
// tools/perf/map-load.mjs (both with the first-map pull request).
import { createRequire } from 'node:module';
import crypto from 'node:crypto';
import fs from 'node:fs';
// playwright-core from PLAYWRIGHT_DIR (a folder with it in its node_modules; default ~/perf-bench), the browser from
// CHROMIUM (default: Playwright's Chromium 1255 on a Mac with Apple silicon)
const require = createRequire((process.env.PLAYWRIGHT_DIR || process.env.HOME + '/perf-bench') + '/');
const { chromium } = require('playwright-core');

const EXE = process.env.CHROMIUM || process.env.HOME + '/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';
const args = process.argv.slice(2);
const url = args[0];
const runs = Number(args[1]) || 3;
const has = (f) => args.includes(f);
const opt = (f, d) => (has(f) ? args[args.indexOf(f) + 1] : d);
const at = has('--at') ? opt('--at').split(',').map(Number) : null;
const wait = Number(opt('--wait', 10000));
const replay = has('--replay') ? args.slice(args.indexOf('--replay') + 1, args.indexOf('--replay') + 3) : null;
const spki = (pem) => crypto.createHash('sha256').update(new crypto.X509Certificate(fs.readFileSync(pem)).publicKey.export({ type: 'spki', format: 'der' })).digest('base64');
const browser = await chromium.launch({ executablePath: EXE, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist',
  ...(replay ? [`--host-resolver-rules=MAP *:443 127.0.0.1:${replay[0]}, EXCLUDE 127.0.0.1`, `--ignore-certificate-errors-spki-list=${spki(replay[1])}`] : [])] });

const net = has('--slow') ? { latency: 150, down: 1.6e6, type: '3g' } : { latency: 60, down: 9e6, type: '4g' };

async function run() {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'allow' });
  await ctx.addInitScript(({ at, type, saveData }) => {
    try { localStorage.setItem('onboarding', 'done'); if (at) localStorage.setItem('lastLocation', JSON.stringify(at)); } catch {}
    Object.defineProperty(navigator, 'connection', { configurable: true, value: { effectiveType: type, saveData, addEventListener() {} } });
  }, { at, type: net.type, saveData: has('--save-data') });
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  if (!has('--fast')) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: net.latency, downloadThroughput: net.down / 8, uploadThroughput: 1.5e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  // bytes over the network (not from a cache or the service worker's), by phase; each address once
  let phase = 'load';
  const seen = new Set(), bytes = { load: 0, flat: 0, tilt: 0 }, tiles = { flat: 0, tilt: 0 };
  ctx.on('requestfinished', async (r) => {
    const p = phase;
    const res = await r.response().catch(() => null), sz = await r.sizes().catch(() => null);
    if (!res || !sz || res.fromServiceWorker() || seen.has(r.url())) return;
    if (sz.responseBodySize === 0 && sz.responseHeadersSize === 0) return; // (the browser's cache)
    seen.add(r.url());
    bytes[p] += sz.responseBodySize + sz.responseHeadersSize;
    if (p !== 'load' && /\.(pbf|webp)$/.test(r.url())) { tiles[p]++; if (has('-t')) console.log(p, Math.round((sz.responseBodySize) / 1024) + 'k', r.url().replace(/^https:\/\//, '')); }
  });
  await page.goto(url, { waitUntil: 'commit' });
  await page.waitForFunction(() => window.map && typeof map.isStyleLoaded === 'function' && map.isStyleLoaded() && map.getStyle().layers.length > 5 && map.areTilesLoaded() && map.loaded(), null, { timeout: 60000, polling: 50 });
  phase = 'flat';
  await page.waitForTimeout(wait);
  phase = 'tilt';
  const ms = await page.evaluate(() => new Promise((done) => {
    const t0 = performance.now();
    map.easeTo({ pitch: 45, duration: 250 });
    const tick = () => {
      if (!map.isMoving() && map.getTerrain() && map.areTilesLoaded() && map.loaded()) return done(Math.round(performance.now() - t0));
      setTimeout(tick, 10);
    };
    setTimeout(tick, 260);
    setTimeout(() => done(-1), 60000);
  }));
  await page.waitForTimeout(300);
  await ctx.close();
  return { tiltMs: ms, flatKB: Math.round(bytes.flat / 1024), flatTiles: tiles.flat, tiltKB: Math.round(bytes.tilt / 1024), tiltTiles: tiles.tilt, errors };
}

const all = [];
for (let i = 0; i < runs; i++) { const r = await run(); all.push(r); console.log(JSON.stringify(r)); }
const med = (k) => all.map((r) => r[k]).sort((a, b) => a - b)[Math.floor(all.length / 2)];
console.log('MEDIAN', JSON.stringify({ tiltMs: med('tiltMs'), flatKB: med('flatKB'), flatTiles: med('flatTiles'), tiltKB: med('tiltKB'), tiltTiles: med('tiltTiles') }));
await browser.close();
