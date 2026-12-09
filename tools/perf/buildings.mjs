// The buildings in 3D (src/app/buildings.ts) at a few places: bytes fetched for a tilted view, how long until every
// cell of it stands, frame times while the map turns, triangles drawn, and a screenshot of each.
//
//   node tools/perf/buildings.mjs <url> [--out <folder>] [--fast] [--save-data] [--off] [--again] [--theme light|dark|both] [--zoom 16.5]
//
// A phone's screen (390 × 844 CSS px at 2×), the CPU 4× slower and 9 Mbit/s with 60 ms (--fast: neither), the
// service worker on, as on a phone. For each place: the map is put there flat and left to load, then tilted to 60°
// at the zoom (a double tap's tilt is 45°: 60° sees further, the most a view loads); bytes counted are those from
// 3d.geo.admin.ch and Draco's decoder, over the network. Then the map turns 40° over 3 s while each frame's time is
// taken (requestAnimationFrame); the bytes fetched meanwhile are counted apart. --off: the same with the buildings
// switched off in Settings (what the tilted map costs without them). --again: then the page is loaded a second time
// and tilted there again: the bytes the buildings then fetch over the network (none, the service worker keeping them).
// Needs a local build (`npm run dev`), whose buildings layer tells what it drew
// (window.buildings3d).
// playwright-core from PLAYWRIGHT_DIR (a folder with it in its node_modules; default ~/perf-bench), the browser from
// CHROMIUM (default: Playwright's Chromium 1255 on a Mac with Apple silicon), as tools/perf/tilt-load.mjs.
import { createRequire } from 'node:module';
import fs from 'node:fs';
import path from 'node:path';
const require = createRequire((process.env.PLAYWRIGHT_DIR || process.env.HOME + '/perf-bench') + '/');
const { chromium } = require('playwright-core');
const EXE = process.env.CHROMIUM || process.env.HOME + '/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing';

const args = process.argv.slice(2);
const url = args[0];
const has = (f) => args.includes(f);
const opt = (f, d) => (has(f) ? args[args.indexOf(f) + 1] : d);
const out = opt('--out', 'buildings-shots');
const zoom = Number(opt('--zoom', 16.5));
const themes = opt('--theme', 'both') === 'both' ? ['light', 'dark'] : [opt('--theme')];
const PLACES = [
  { name: 'zurich-hb', at: [8.5403, 47.3779], bearing: 20 },
  { name: 'stadelhofen', at: [8.5486, 47.3664], bearing: -30 },
  { name: 'oerlikon', at: [8.5446, 47.4115], bearing: 60 },
  { name: 'bellevue', at: [8.5452, 47.3672], bearing: 180 },
];
fs.mkdirSync(out, { recursive: true });
const browser = await chromium.launch({ executablePath: EXE, args: ['--enable-gpu', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'] });

async function run(place, theme) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'allow', colorScheme: theme });
  await ctx.addInitScript(({ at, saveData }) => {
    try { localStorage.setItem('onboarding', 'done'); localStorage.setItem('lastLocation', JSON.stringify(at)); } catch {}
    Object.defineProperty(navigator, 'connection', { configurable: true, value: { effectiveType: '4g', saveData, addEventListener() {} } });
  }, { at: place.at, saveData: has('--save-data') });
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  let counting = false;
  const seen = new Set(), got = { bytes: 0, cells: 0, empty: 0, draco: 0, tilesets: 0, turn: 0, again: 0 };
  ctx.on('requestfinished', async (r) => {
    if (!counting || seen.has(r.url())) return;
    const u = r.url();
    const ours = /3d\.geo\.admin\.ch/.test(u), draco = /draco-decoder/.test(u);
    if (!ours && !draco) return;
    const res = await r.response().catch(() => null), sz = await r.sizes().catch(() => null);
    if (!res || !sz || res.fromServiceWorker()) return;
    seen.add(u);
    const b = sz.responseBodySize + sz.responseHeadersSize;
    if (counting !== true) { got[counting] += b; return; }
    got.bytes += b;
    if (draco) got.draco += b;
    else if (/tileset\.json$/.test(u)) got.tilesets += b;
    else if (res.status() === 200) got.cells++;
    else got.empty++;
  });
  await page.goto(url, { waitUntil: 'commit' });
  await page.waitForFunction(() => window.map && typeof map.isStyleLoaded === 'function' && map.isStyleLoaded() && map.loaded() && map.areTilesLoaded(), null, { timeout: 90000, polling: 100 });
  // (until the map is idle: every tile there; at most 30 s, a tile that does not come is not waited for)
  await page.evaluate(({ at, zoom, bearing }) => new Promise((done) => {
    map.once('idle', done);
    setTimeout(done, 30000);
    map.jumpTo({ center: at, zoom, bearing, pitch: 0 });
  }), { ...place, zoom });
  await page.waitForTimeout(2500); // (the tilted map's code warms up 1.5 s after the map settles: terrain.ts)
  if (has('--off')) await page.evaluate(() => { const box = document.querySelector('[data-setting="buildings3d"]'); if (box.checked) box.click(); });
  if (!has('--fast')) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  counting = true;
  const tilt = await page.evaluate(() => new Promise((done) => {
    const t0 = performance.now();
    map.easeTo({ pitch: 60, duration: 400 });
    const tick = () => {
      const b = window.buildings3d, off = document.querySelector('[data-setting="buildings3d"]')?.checked === false;
      if (!map.isMoving() && b && (off || b.cells() > 0) && b.settled() && map.areTilesLoaded()) return done({ ms: Math.round(performance.now() - t0) });
      setTimeout(tick, 25);
    };
    setTimeout(tick, 450);
    setTimeout(() => done({ ms: -1 }), 90000);
  }));
  await page.waitForTimeout(800);
  const gpu = await page.evaluate(() => { const g = map.getCanvas().getContext('webgl2'), x = g.getExtension('WEBGL_debug_renderer_info'); return x ? g.getParameter(x.UNMASKED_RENDERER_WEBGL) : '?'; });
  const drawn = await page.evaluate(() => ({ cells: buildings3d.cells(), ready: buildings3d.ready(), empty: buildings3d.empty(), triangles: buildings3d.triangles, gpuKB: Math.round(buildings3d.gpuBytes() / 1024) }));
  // frame times while the map turns, and the buildings' own time on the page's thread meanwhile
  counting = 'turn';
  const own0 = await page.evaluate(() => ({ render: buildings3d.renderMs, mask: buildings3d.maskMs, pick: buildings3d.pickMs, frames: buildings3d.frames }));
  const frames = await page.evaluate(() => new Promise((done) => {
    const times = [];
    let last = performance.now();
    const step = (t) => { times.push(t - last); last = t; if (map.isMoving()) requestAnimationFrame(step); else done(times.slice(1)); };
    map.easeTo({ bearing: map.getBearing() + 40, duration: 3000, easing: (x) => x });
    requestAnimationFrame((t) => { last = t; requestAnimationFrame(step); });
  }));
  const own1 = await page.evaluate(() => ({ render: buildings3d.renderMs, mask: buildings3d.maskMs, pick: buildings3d.pickMs, frames: buildings3d.frames }));
  const per = (k) => Math.round((own1[k] - own0[k]) / Math.max(1, frames.length) * 100) / 100;
  const ownMs = { render: per('render'), mask: per('mask'), pick: per('pick') };
  frames.sort((a, b) => a - b);
  const q = (p) => Math.round(frames[Math.min(frames.length - 1, Math.floor(frames.length * p))]);
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: 1 });
  await page.waitForFunction(() => !map.isMoving() && buildings3d.settled() && map.areTilesLoaded(), null, { timeout: 60000, polling: 100 }).catch(() => {});
  await page.waitForTimeout(1000);
  const shot = path.join(out, `${place.name}-${theme}.png`);
  await page.screenshot({ path: shot });
  // a second visit: what comes over the network for the same tilt
  let againKB;
  if (has('--again')) {
    counting = 'again';
    seen.clear();
    await page.reload({ waitUntil: 'commit' });
    await page.waitForFunction(() => window.map && typeof map.isStyleLoaded === 'function' && map.isStyleLoaded() && map.loaded(), null, { timeout: 90000, polling: 100 });
    await page.evaluate(({ at, zoom, bearing }) => new Promise((done) => { map.once('idle', done); setTimeout(done, 30000); map.jumpTo({ center: at, zoom, bearing, pitch: 0 }); }), { ...place, zoom });
    await page.waitForTimeout(2500);
    await page.evaluate(() => new Promise((done) => {
      map.easeTo({ pitch: 60, duration: 400 });
      const tick = () => (!map.isMoving() && window.buildings3d?.cells() > 0 && buildings3d.settled() ? done() : setTimeout(tick, 50));
      setTimeout(tick, 450);
      setTimeout(done, 60000);
    }));
    againKB = Math.round(got.again / 1024);
  }
  await ctx.close();
  return { place: place.name, theme, tiltMs: tilt.ms, KB: Math.round(got.bytes / 1024), cellKB: Math.round((got.bytes - got.draco - got.tilesets) / 1024), dracoKB: Math.round(got.draco / 1024),
    cellsFetched: got.cells, emptyCells: got.empty, turnKB: Math.round(got.turn / 1024), againKB, ...drawn, frames: frames.length, frameMs: { median: q(0.5), p90: q(0.9), max: Math.round(frames[frames.length - 1] ?? 0) }, ownMsPerFrame: ownMs, shot, gpu, errors };
}

for (const theme of themes) for (const place of PLACES) console.log(JSON.stringify(await run(place, theme)));
await browser.close();
