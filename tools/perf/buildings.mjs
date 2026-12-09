// The buildings in 3D (src/app/buildings.ts) at a few places: bytes fetched for a tilted view, how long until every
// cell of it stands, frame times while the map turns, triangles drawn, and a screenshot of each.
//
//   node tools/perf/buildings.mjs <url> [--out <folder>] [--fast] [--save-data] [--off] [--again] [--theme light|dark|both] [--zoom 16.5] [--place <name>]
//                                       [--journey "Zürich HB|Lausanne"]
//   node tools/perf/buildings.mjs <url> --ride [--fast] [--save-data] [--kmh 100]
//
// A phone's screen (390 × 844 CSS px at 2×), the CPU 4× slower and 9 Mbit/s with 60 ms (--fast: neither), the
// service worker on, as on a phone. For each place: the map is put there flat and left to load, then tilted to 60°
// at the zoom (a double tap's tilt is 45°: 60° sees further, the most a view loads); bytes counted are those from
// 3d.geo.admin.ch and Draco's decoder, over the network. Then the map turns 40° over 3 s while each frame's time is
// taken (requestAnimationFrame), with the triangles drawn in each (turnTriangles: the fewest and the median, against
// those at rest: a gesture should not take the outer buildings away); the bytes fetched meanwhile are counted apart,
// and the longest call of the layer's prerender (the cells of the frame, the route's mask) and render, the frames
// that drew the mask and the cells drawn see-through (the median of the turn's frames). Then, once every cell stands,
// the map at rest: it must say `idle` within 2 s of a repaint and draw no frame in the 3 s after (idleOk; a layer
// that asks for frames for ever keeps a phone's GPU awake). The longest call working out the buildings' feet, and the
// route's segments, during the turn (worstCallMs.feet, .route) and during the tilt before it (.feetTilting,
// .routeTilting: the code still cold). Lausanne's Cité is in sb2_0 (cells of 685 × 290 m).
// --place: that place only. --journey: a journey planned first in the app (from|to, Zürich HB to Lausanne by
// default), opened, so its route is drawn through the buildings (Zürich HB is on its way, Stadelhofen is not).
// --off: the same with the buildings switched off in Settings (what the tilted map costs without them). --again: then
// the page is loaded a second time and tilted there again: the bytes the buildings then fetch over the network (none,
// the service worker keeping them).
// --ride: the follow camera on a ride instead (follow-cam.ts: zoom 15.6, tilt 45, your dot low on the screen, a look
// every 250 ms and a glide of 900 ms when the dot is 4 px off or the way turns 5°), at --kmh along RIDE through
// central Zürich (5.4 km): the bytes the buildings fetch over the network a km, from where the ride starts (the
// view at its start loaded first, not counted). The page is told it follows a ride (buildings3d.ride), as the follow
// camera would; a build from before that knew no rides loads as the camera moves.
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
// (--journey may go without its from|to)
const JOURNEY = (/^[^-]/.test(opt('--journey', '') ?? '') ? opt('--journey') : 'Zürich HB|Lausanne').split('|');
const PLACES = [
  { name: 'zurich-hb', at: [8.5403, 47.3779], bearing: 20 },
  { name: 'stadelhofen', at: [8.5486, 47.3664], bearing: -30 },
  { name: 'oerlikon', at: [8.5446, 47.4115], bearing: 60 },
  { name: 'bellevue', at: [8.5452, 47.3672], bearing: 180 },
  { name: 'lausanne-cite', at: [6.6355, 46.5235], bearing: 20 },
];
/** The ride: Hardbrücke, Zürich HB, Stadelhofen, Tiefenbrunnen (straight between them, over the city). */
const RIDE = [[8.5170, 47.3851], [8.5403, 47.3779], [8.5486, 47.3664], [8.5614, 47.3505]];
fs.mkdirSync(out, { recursive: true });
const browser = await chromium.launch({ executablePath: EXE, args: ['--enable-gpu', '--ignore-gpu-blocklist', '--enable-unsafe-swiftshader'] });

/** A phone's page at `at`, the bytes from 3d.geo.admin.ch and Draco's decoder counted while `counting` is set (true:
 *  into bytes, cells, empty, draco and tilesets; a name: into got[name]). */
async function open(at, theme) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'allow', colorScheme: theme });
  await ctx.addInitScript(({ at, saveData }) => {
    try { localStorage.setItem('onboarding', 'done'); localStorage.setItem('lastLocation', JSON.stringify(at)); } catch {}
    Object.defineProperty(navigator, 'connection', { configurable: true, value: { effectiveType: '4g', saveData, addEventListener() {} } });
  }, { at, saveData: has('--save-data') });
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  const s = { ctx, page, cdp, errors, counting: false, seen: new Set(), got: { bytes: 0, cells: 0, empty: 0, draco: 0, tilesets: 0, turn: 0, again: 0 } };
  ctx.on('requestfinished', async (r) => {
    if (!s.counting || s.seen.has(r.url())) return;
    const u = r.url();
    const ours = /3d\.geo\.admin\.ch/.test(u), draco = /draco-decoder/.test(u);
    if (!ours && !draco) return;
    const res = await r.response().catch(() => null), sz = await r.sizes().catch(() => null);
    if (!res || !sz || res.fromServiceWorker()) return;
    s.seen.add(u);
    const b = sz.responseBodySize + sz.responseHeadersSize;
    if (s.counting !== true) { s.got[s.counting] += b; return; }
    s.got.bytes += b;
    if (draco) s.got.draco += b;
    else if (/tileset\.json$/.test(u)) s.got.tilesets += b;
    else if (res.status() === 200) s.got.cells++;
    else s.got.empty++;
  });
  await page.goto(url, { waitUntil: 'commit' });
  await page.waitForFunction(() => window.map && typeof map.isStyleLoaded === 'function' && map.isStyleLoaded() && map.loaded() && map.areTilesLoaded(), null, { timeout: 90000, polling: 100 });
  return s;
}
/** A journey planned and opened as you would (--journey "from|to"): its route is drawn through the buildings. */
async function journey(page, [from, to]) {
  const pick = async (sel, text) => {
    await page.click(sel);
    await page.fill(sel, '');
    await page.keyboard.type(text, { delay: 60 });
    await page.waitForTimeout(2500);
    await page.locator('#results li[role=option]:not(.on-map)').first().tap();
  };
  await page.evaluate(() => { if (!document.body.classList.contains('plan-open')) document.getElementById('tripBtn').click(); });
  await pick('#qFrom', from);
  await page.waitForTimeout(800);
  await pick('#q', to);
  await page.waitForFunction(() => /\d/.test(document.getElementById('jDep')?.textContent || ''), null, { polling: 100, timeout: 45000 });
  await page.waitForTimeout(1500);
  await page.locator('ol.journeys li').first().tap();
  await page.waitForTimeout(2500);
}
/** The phone's CPU and network (unless --fast). */
async function throttle(cdp) {
  if (has('--fast')) return;
  await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
}

async function run(place, theme) {
  const s = await open(place.at, theme), { ctx, page, cdp, got, errors } = s;
  if (has('--journey')) await journey(page, JOURNEY);
  // (until the map is idle: every tile there; at most 30 s, a tile that does not come is not waited for)
  await page.evaluate(({ at, zoom, bearing }) => new Promise((done) => {
    map.once('idle', done);
    setTimeout(done, 30000);
    map.jumpTo({ center: at, zoom, bearing, pitch: 0 });
  }), { ...place, zoom });
  await page.waitForTimeout(2500); // (the tilted map's code warms up 1.5 s after the map settles: terrain.ts)
  if (has('--off')) await page.evaluate(() => { const box = document.querySelector('[data-setting="buildings3d"]'); if (box.checked) box.click(); });
  await throttle(cdp);
  s.counting = true;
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
  // frame times while the map turns, and the buildings' own time on the page's thread meanwhile (the layer's calls
  // timed from outside: a build from before has the same)
  s.counting = 'turn';
  const own0 = await page.evaluate(() => ({ render: buildings3d.renderMs, mask: buildings3d.maskMs, pick: buildings3d.pickMs, frames: buildings3d.frames, maskFrames: buildings3d.maskFrames ?? 0 }));
  const tilted = await page.evaluate(() => {
    const was = { feet: buildings3d.basesMs, route: buildings3d.routeMs };
    buildings3d.basesMs = buildings3d.routeMs = 0;
    return was;
  });
  await page.evaluate(() => {
    const impl = map.getLayer('buildings')?.implementation;
    window.worstCall = { prerender: 0, render: 0 };
    if (!impl || impl.timed) return;
    for (const k of ['prerender', 'render']) {
      const f = impl[k];
      impl[k] = function (...a) { const t = performance.now(); try { return f.apply(this, a); } finally { worstCall[k] = Math.max(worstCall[k], performance.now() - t); } };
    }
    impl.timed = true;
  });
  const { frames, tris, crossed } = await page.evaluate(() => new Promise((done) => {
    const times = [], tris = [], crossed = [];
    let last = performance.now();
    const step = (t) => {
      times.push(t - last); tris.push(buildings3d.triangles); crossed.push(buildings3d.crossed ?? 0); last = t;
      if (map.isMoving()) requestAnimationFrame(step); else done({ frames: times.slice(1), tris: tris.slice(1), crossed: crossed.slice(1) });
    };
    map.easeTo({ bearing: map.getBearing() + 40, duration: 3000, easing: (x) => x });
    requestAnimationFrame((t) => { last = t; requestAnimationFrame(step); });
  }));
  tris.sort((a, b) => a - b);
  const turnTriangles = { atRest: drawn.triangles, min: tris[0] ?? 0, median: tris[Math.floor(tris.length / 2)] ?? 0 };
  const own1 = await page.evaluate(() => ({ render: buildings3d.renderMs, mask: buildings3d.maskMs, pick: buildings3d.pickMs, frames: buildings3d.frames, maskFrames: buildings3d.maskFrames ?? 0 }));
  const per = (k) => Math.round((own1[k] - own0[k]) / Math.max(1, frames.length) * 100) / 100;
  const ownMs = { render: per('render'), mask: per('mask'), pick: per('pick') };
  const ms = (x) => Math.round(x * 10) / 10;
  const worstCall = await page.evaluate(() => ({ ...window.worstCall, feet: buildings3d.basesMs, route: buildings3d.routeMs }));
  crossed.sort((a, b) => a - b);
  const mask = { frames: `${own1.maskFrames - own0.maskFrames} of ${own1.frames - own0.frames}`, crossedMedian: crossed[Math.floor(crossed.length / 2)] ?? 0 };
  frames.sort((a, b) => a - b);
  const q = (p) => Math.round(frames[Math.min(frames.length - 1, Math.floor(frames.length * p))]);
  await cdp.send('Emulation.setCPUThrottlingRate', { rate: 1 });
  await page.waitForFunction(() => !map.isMoving() && buildings3d.settled() && map.areTilesLoaded(), null, { timeout: 60000, polling: 100 }).catch(() => {});
  await page.waitForTimeout(1000);
  const shot = path.join(out, `${place.name}-${theme}.png`);
  await page.screenshot({ path: shot });
  // at rest: idle soon after a frame, and no frames after it
  const idle = await page.evaluate(() => new Promise((done) => {
    const t0 = performance.now();
    map.once('idle', () => {
      const ms = Math.round(performance.now() - t0);
      let renders = 0;
      const count = () => renders++;
      map.on('render', count);
      setTimeout(() => { map.off('render', count); done({ ms, rendersAfter: renders }); }, 3000);
    });
    setTimeout(() => done({ ms: -1, rendersAfter: -1 }), 5000);
    map.triggerRepaint();
  }));
  const idleOk = idle.ms >= 0 && idle.ms <= 2000 && idle.rendersAfter === 0;
  const datasets = await page.evaluate(() => buildings3d.datasets?.());
  // a second visit: what comes over the network for the same tilt
  let againKB;
  if (has('--again')) {
    s.counting = 'again';
    s.seen.clear();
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
    cellsFetched: got.cells, emptyCells: got.empty, turnKB: Math.round(got.turn / 1024), turnTriangles, againKB, ...drawn, datasets, frames: frames.length,
    frameMs: { median: q(0.5), p90: q(0.9), max: Math.round(frames[frames.length - 1] ?? 0) }, ownMsPerFrame: ownMs,
    worstCallMs: { prerender: ms(worstCall.prerender), render: ms(worstCall.render), feet: ms(worstCall.feet ?? 0), route: ms(worstCall.route ?? 0), feetTilting: ms(tilted.feet ?? 0), routeTilting: ms(tilted.route ?? 0) },
    mask, idle, idleOk, shot, gpu, errors };
}

/** The follow camera on a ride (--ride): the bytes a km. */
async function ride(theme) {
  const kmh = Number(opt('--kmh', 100)), view = { zoom: 15.6, pitch: 45 };
  const s = await open(RIDE[0], theme), { ctx, page, cdp, got } = s;
  // the view at the ride's start, tilted as the follow camera has it, loaded before the ride (not counted)
  await page.evaluate(({ path, view }) => new Promise((done) => {
    const rad = Math.PI / 180, [a, b] = path;
    const bearing = Math.atan2((b[0] - a[0]) * Math.cos(a[1] * rad), b[1] - a[1]) / rad;
    map.once('idle', done);
    setTimeout(done, 30000);
    map.jumpTo({ center: a, zoom: view.zoom, bearing, pitch: 0 });
  }), { path: RIDE, view });
  await page.waitForTimeout(2500);
  await throttle(cdp);
  await page.evaluate(() => { window.buildings3d.ride = true; });
  await page.evaluate(({ path, view }) => new Promise((done) => {
    map.easeTo({ center: path[0], pitch: view.pitch, offset: [0, map.getContainer().clientHeight * 0.2], duration: 400 });
    const tick = () => (!map.isMoving() && buildings3d.cells() > 0 && buildings3d.settled() && map.areTilesLoaded() ? done() : setTimeout(tick, 50));
    setTimeout(tick, 450);
    setTimeout(done, 60000);
  }), { path: RIDE, view });
  s.counting = true;
  const t0 = Date.now();
  const r = await page.evaluate(({ path, kmh, view }) => new Promise((done) => {
    const R = 6371000, rad = Math.PI / 180;
    const dist = (a, b) => R * Math.hypot((b[0] - a[0]) * rad * Math.cos(a[1] * rad), (b[1] - a[1]) * rad);
    const legs = [];
    let total = 0;
    for (let i = 0; i < path.length - 1; i++) {
      const [a, b] = [path[i], path[i + 1]], d = dist(a, b);
      legs.push({ a, b, d, from: total, bearing: Math.atan2((b[0] - a[0]) * Math.cos(a[1] * rad), b[1] - a[1]) / rad });
      total += d;
    }
    const at = (s) => {
      const l = legs.find((x) => s <= x.from + x.d) ?? legs[legs.length - 1], f = Math.min(1, (s - l.from) / l.d);
      return { center: [l.a[0] + (l.b[0] - l.a[0]) * f, l.a[1] + (l.b[1] - l.a[1]) * f], bearing: l.bearing };
    };
    const el = map.getContainer(), oy = el.clientHeight * 0.2, t0 = performance.now();
    let aim = null, glides = 0, cells = 0, drawn = 0, looks = 0;
    const timer = setInterval(() => {
      const s = (performance.now() - t0) / 1000 * kmh / 3.6;
      if (s >= total) { clearInterval(timer); done({ km: total / 1000, glides, cells: Math.round(cells / looks), drawn: Math.round(drawn / looks) }); return; }
      looks++; cells += buildings3d.cells(); drawn += buildings3d.ready();
      const { center, bearing } = at(s);
      const gliding = map.isMoving() && aim;
      let off;
      if (gliding) { const p = map.project(aim.center), q = map.project(center); off = Math.hypot(p.x - q.x, p.y - q.y) > 4; }
      else { const p = map.project(center); off = Math.hypot(p.x - el.clientWidth / 2, p.y - (el.clientHeight / 2 + oy)) > 4; }
      const b0 = gliding ? aim.bearing : map.getBearing();
      if (!off && Math.abs(((bearing - b0 + 540) % 360) - 180) < 5) return;
      aim = { center, bearing };
      glides++;
      map.easeTo({ center, zoom: view.zoom, pitch: view.pitch, bearing, offset: [0, oy], padding: { top: 0, bottom: 0, left: 0, right: 0 }, duration: 900, easing: (t) => t * (2 - t) });
    }, 250);
  }), { path: RIDE, kmh, view });
  // (the cells still on their way when the ride ends)
  await page.waitForTimeout(4000);
  const shot = path.join(out, `ride-${theme}.png`);
  await page.screenshot({ path: shot });
  await ctx.close();
  const cellMB = (got.bytes - got.draco - got.tilesets) / 1e6;
  return { ride: `${r.km.toFixed(2)} km at ${kmh} km/h`, s: Math.round((Date.now() - t0) / 1000), MBperKm: Math.round(cellMB / r.km * 100) / 100, MBperHour: Math.round(cellMB / r.km * kmh),
    cellsFetched: got.cells, emptyCells: got.empty, glides: r.glides, cellsWanted: r.cells, cellsDrawn: r.drawn, shot, errors: s.errors };
}

if (has('--ride')) for (const theme of themes.slice(0, 1)) console.log(JSON.stringify(await ride(theme)));
else for (const theme of themes) for (const place of PLACES.filter((p) => !has('--place') || p.name === opt('--place'))) console.log(JSON.stringify(await run(place, theme)));
await browser.close();
