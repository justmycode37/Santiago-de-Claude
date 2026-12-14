// How long until the first map is fully drawn, on a throttled phone-like connection, cold and on a repeat visit.
//
//   node tools/perf/map-load.mjs <url> [runs] [--repeat] [--sw] [-t] [--fast] [--at <lng,lat>] [--gps <lng,lat>] [--regions <ids>] [--replay <port> <cert.pem>]
//
// Unlike ~/perf-bench/bench.mjs, every request goes through the browser's own network stack to its host through the throttled
// connection (9 Mbit/s, 60 ms, CPU 4x slower; --fast: none), so the CDN, swisstopo and the map's web-worker requests
// (vector tiles) all count, and the browser's cache works as on a phone. With --replay the other sites are answered
// by tools/perf/replay-server.mjs (recordings, without the real sites' own delays and variance). Per run:
//   style  the base map's style is in (map.isStyleLoaded() with the swisstopo style)
//   drawn  that style and all its tiles drawn (areTilesLoaded, the map's first 'idle' after the style)
//   kB     bytes over the network up to `drawn`, and requests (each address once)
// --repeat loads the page a second time in the same browser profile (HTTP cache, and with --sw the service worker).
// Needs playwright-core and Chromium: PLAYWRIGHT_DIR and CHROMIUM below say where they are.
// Run the site with a server like GitHub Pages: node ~/perf-bench/serve.mjs dist <port> (MAXAGE=0 there: a visit
// after the ten minutes the pages' files are cached for).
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
// --at <lng,lat>: the map opens there (a place remembered from the last visit, at zoom 15) instead of in Bern
const at = has('--at') ? args[args.indexOf('--at') + 1].split(',').map(Number) : null;
// --gps <lng,lat>: the phone's location is there (allowed), so the map goes there on the first fix
const gps = has('--gps') ? args[args.indexOf('--gps') + 1].split(',').map(Number) : null;
// --regions <ids>: the regions the app covers are these ("ch,de,at": src/map-regions.ts TRIAL_KEY) instead of the engine's
const regions = has('--regions') ? args[args.indexOf('--regions') + 1] : null;

// --replay <port> <cert.pem>: every other site from tools/perf/replay-server.mjs on that port, its certificate taken as
// valid (by its key, as WebPageReplay does: with --ignore-certificate-errors the browser would cache none of it)
const replay = has('--replay') ? args.slice(args.indexOf('--replay') + 1, args.indexOf('--replay') + 3) : null;
const spki = (pem) => crypto.createHash('sha256').update(new crypto.X509Certificate(fs.readFileSync(pem)).publicKey.export({ type: 'spki', format: 'der' })).digest('base64');
const browser = await chromium.launch({ executablePath: EXE, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist',
  ...(replay ? [`--host-resolver-rules=MAP *:443 127.0.0.1:${replay[0]}, EXCLUDE 127.0.0.1`, `--ignore-certificate-errors-spki-list=${spki(replay[1])}`] : [])] });

async function load(ctx, label) {
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  if (!has('--fast')) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  const reqs = [];
  const t0 = Date.now();
  const onReq = (r) => reqs.push({ r, t: Date.now() - t0 });
  ctx.on('request', onReq);
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  await page.goto(url, { waitUntil: 'commit', timeout: 120000 });
  const times = await page.evaluate(() => new Promise((done) => {
    const start = performance.timeOrigin;
    let style = 0;
    const tick = () => {
      const m = window.map;
      const styled = m && typeof m.isStyleLoaded === 'function' && m.isStyleLoaded() && m.getStyle().layers.length > 5;
      if (styled && !style) style = performance.now();
      if (styled && m.areTilesLoaded() && m.loaded()) return done({ style: Math.round(style), drawn: Math.round(performance.now()) });
      setTimeout(tick, 10);
    };
    tick();
    setTimeout(() => done({ style: -1, drawn: -1 }), 60000);
  }));
  ctx.off('request', onReq);
  // what came over the network until then (not from the browser's cache or the service worker)
  // (each address once: a request the browser joins to one already on its way reports the whole size again)
  const counted = new Set();
  let bytes = 0, n = 0;
  const lines = [];
  for (const { r, t } of reqs) {
    const res = await r.response().catch(() => null);
    const sz = await r.sizes().catch(() => null);
    const fromCache = res ? (res.fromServiceWorker() || (sz && sz.responseBodySize === 0 && res.status() === 200 && sz.responseHeadersSize === 0)) : false;
    const b = sz ? sz.responseBodySize + sz.responseHeadersSize : 0;
    if (!fromCache && res && !counted.has(r.url())) { counted.add(r.url()); bytes += b; n++; }
    const tm = r.timing();
    lines.push([t, Math.round(t + (tm.responseEnd > 0 ? tm.responseEnd : 0)), Math.round(b / 1024), (res?.fromServiceWorker() ? 'SW ' : '') + (res ? res.status() : 'ERR'), r.url().replace(/^https?:\/\/(127\.0\.0\.1:\d+)?/, '').slice(0, 100)]);
  }
  if (has('-t')) for (const l of lines.sort((a, b) => a[0] - b[0])) console.log(String(l[0]).padStart(6), String(l[1]).padStart(6), String(l[2]).padStart(5) + 'k', String(l[3]).padEnd(7), l[4]);
  await page.close();
  return { label, ...times, kB: Math.round(bytes / 1024), reqs: n, errors };
}

const all = [];
for (let i = 0; i < runs; i++) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: has('--sw') ? 'allow' : 'block',
    ...(gps ? { geolocation: { longitude: gps[0], latitude: gps[1], accuracy: 20 }, permissions: ['geolocation'] } : {}) });
  await ctx.addInitScript(([at, regions]) => {
    try {
      localStorage.setItem('onboarding', 'done');
      if (at) localStorage.setItem('lastLocation', JSON.stringify(at));
      if (regions) localStorage.setItem('mapRegionsTrial', regions);
    } catch {}
  }, [at, regions]);
  const cold = await load(ctx, 'cold');
  all.push(cold); console.log(JSON.stringify(cold));
  if (has('--repeat')) {
    // the service worker (if any) installed and in control, and the map's own writes to the cache done
    await new Promise((r) => setTimeout(r, 4000));
    const again = await load(ctx, 'repeat');
    all.push(again); console.log(JSON.stringify(again));
  }
  await ctx.close();
}
for (const lab of ['cold', 'repeat']) {
  const rows = all.filter((r) => r.label === lab);
  if (!rows.length) continue;
  const med = (k) => rows.map((r) => r[k]).sort((a, b) => a - b)[Math.floor(rows.length / 2)];
  console.log('MEDIAN', lab, JSON.stringify({ style: med('style'), drawn: med('drawn'), kB: med('kB'), reqs: med('reqs') }));
}
await browser.close();
