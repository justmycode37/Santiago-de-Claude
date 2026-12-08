// What our own places (map-places/) cost a first visit, and how fast the first search finds them:
//   node tools/perf/places-bench.mjs <url> [runs] [--throttle] [--wait ms] [--type ms]
// Per run: the place tiles downloaded in the first 10 s without touching the page, then a search typed into the
// destination field after `--wait` ms (default 0: as soon as the map has drawn) — "Apotheke" (the nearest of a kind)
// in one run, a place 8.9 km from the middle of the map by its name ("Sternen Taufeld") in the next — and the time
// from the tap on the field until the place is in the list. The query is pasted at once, or typed a key every
// `--type` ms (a person types ~150). Online search (swisstopo, Photon, Google, the Kante engine) is cut
// off, so only our own places answer. Needs what tools/perf/platforms-bench.mjs needs (PLAYWRIGHT_CORE, CHROME,
// REPLAY_DIR; the defaults are one machine's).
import fs from 'node:fs';
import os from 'node:os';
import crypto from 'node:crypto';

const { chromium } = await import(process.env.PLAYWRIGHT_CORE || `${os.homedir()}/perf-bench/node_modules/playwright-core/index.mjs`);
const EXE = process.env.CHROME || `${os.homedir()}/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing`;
const args = process.argv.slice(2);
const url = args[0] || 'http://127.0.0.1:8130/';
const runs = Number(args[1]) || 2;
const throttle = args.includes('--throttle');
const wait = args.includes('--wait') ? Number(args[args.indexOf('--wait') + 1]) : 0;
const typeMs = args.includes('--type') ? Number(args[args.indexOf('--type') + 1]) : 0;
const QUERIES = [['Apotheke', 'Pharmacy'], ['Sternen Taufeld', 'Sternen Taufeld']];

const CACHE = process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay/`;
fs.mkdirSync(CACHE, { recursive: true });
async function replay(route) {
  const req = route.request();
  if (req.method() !== 'GET' || /photon|kante|googleapis|api3\.geo\.admin|SearchServer/.test(req.url())) return route.abort();
  const k = CACHE + crypto.createHash('sha1').update(req.url()).digest('hex');
  if (fs.existsSync(k + '.json')) {
    const m = JSON.parse(fs.readFileSync(k + '.json'));
    return route.fulfill({ status: m.status, headers: m.headers, body: fs.readFileSync(k + '.bin') });
  }
  try {
    const r = await route.fetch();
    const h = { ...r.headers() };
    delete h['content-encoding']; delete h['content-length']; delete h['transfer-encoding'];
    fs.writeFileSync(k + '.bin', await r.body());
    fs.writeFileSync(k + '.json', JSON.stringify({ url: req.url(), status: r.status(), headers: h }));
    return route.fulfill({ status: r.status(), headers: h, body: fs.readFileSync(k + '.bin') });
  } catch { return route.abort(); }
}

const browser = await chromium.launch({ executablePath: fs.existsSync(EXE) ? EXE : undefined, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] });
const results = [];
for (let i = 0; i < runs * QUERIES.length; i++) {
  const [query, expect] = QUERIES[i % QUERIES.length];
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.route((u) => !u.href.startsWith(new URL(url).origin), replay);
  await ctx.addInitScript(() => { try { localStorage.setItem('onboarding', 'done'); } catch {} });
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  if (throttle) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  const urls = new Map(), tiles = [];
  let t0 = 0;
  cdp.on('Network.requestWillBeSent', (e) => urls.set(e.requestId, e.request.url));
  cdp.on('Network.loadingFinished', (e) => { const u = urls.get(e.requestId); if (u && u.includes('/map-places/')) tiles.push([Date.now() - t0, e.encodedDataLength]); });
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  t0 = Date.now();
  await page.goto(url, { waitUntil: 'load', timeout: 120000 });
  await page.waitForFunction(() => window.map && window.map.loaded() && window.map.areTilesLoaded(), null, { timeout: 120000, polling: 50 });
  const tIdle = Date.now() - t0;
  await page.waitForTimeout(wait);
  // the search: focus the field, type the query at once, wait for the place in the list
  const tSearch = Date.now();
  await page.click('#q');
  if (typeMs) await page.type('#q', query, { delay: typeMs });
  else await page.fill('#q', query);
  let searchMs = -1;
  try {
    await page.waitForFunction((x) => [...document.querySelectorAll('#results li, .results li, [role="option"]')].some((li) => li.textContent.includes(x))
      || document.body.innerText.split('\n').some((l) => l.includes(x) && l.includes('·')), expect, { timeout: 30000, polling: 20 });
    searchMs = Date.now() - tSearch;
  } catch { errors.push('not found: ' + query); }
  const kB = (until) => Math.round(tiles.filter(([t]) => t <= until).reduce((s, [, b]) => s + b, 0) / 1024);
  const res = { query, tIdle, searchMs, placesKbAtIdle: kB(tIdle), placesKbBeforeSearch: kB(tSearch - t0), placesKbTotal: kB(Infinity), errors };
  results.push(res);
  console.log(JSON.stringify(res));
  await ctx.close();
}
for (const [q] of QUERIES) {
  const v = results.filter((r) => r.query === q);
  const med = (k) => { const s = v.map((r) => r[k]).sort((a, b) => a - b); return s[Math.floor(s.length / 2)]; };
  console.log('MEDIAN', q, Object.fromEntries(['searchMs', 'placesKbBeforeSearch', 'placesKbTotal'].map((k) => [k, med(k)])));
}
await browser.close();
