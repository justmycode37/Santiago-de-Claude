// What tilting the map at a big station downloads and costs the page's thread: node tools/perf/tilt-bench.mjs <url>
//   [runs] [--throttle] [--at bern|zurich|wankdorf] [--regions ch,de,at]
// Per run: a first visit (nothing kept on the device), the map left to settle and the platform data to come, then the
// map tilted over the station once the tilted map's code is there; until no station data (stations3d/,
// station-ghosts-*/) has come for 3 s. Reports the station files' bytes (as sent), the page thread's busy time (CDP
// TaskDuration) and long tasks in that time. Needs what tools/perf/platforms-bench.mjs needs (PLAYWRIGHT_CORE,
// CHROME, REPLAY_DIR; the defaults are one machine's).
import fs from 'node:fs';
import os from 'node:os';
import crypto from 'node:crypto';

const { chromium } = await import(process.env.PLAYWRIGHT_CORE || `${os.homedir()}/perf-bench/node_modules/playwright-core/index.mjs`);
const EXE = process.env.CHROME || `${os.homedir()}/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing`;
const args = process.argv.slice(2);
const url = args[0] || 'http://127.0.0.1:8130/';
const runs = Number(args[1]) || 3;
const throttle = args.includes('--throttle');
const AT = { bern: [7.4391, 46.9489], zurich: [8.5402, 47.3782], wankdorf: [7.4669, 46.9677] };
const at = args.includes('--at') ? args[args.indexOf('--at') + 1] : 'bern';
// --regions: the regions the app covers are these instead of the engine's (src/map-regions.ts TRIAL_KEY)
const regions = args.includes('--regions') ? args[args.indexOf('--regions') + 1] : null;

const CACHE = process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay/`;
fs.mkdirSync(CACHE, { recursive: true });
async function replay(route) {
  const req = route.request();
  const k = CACHE + crypto.createHash('sha1').update(req.url()).digest('hex');
  try {
    if (fs.existsSync(k + '.json')) {
      const m = JSON.parse(fs.readFileSync(k + '.json', 'utf8'));
      return route.fulfill({ status: m.status, headers: m.headers, body: fs.readFileSync(k + '.bin') });
    }
    const r = await route.fetch();
    const h = r.headers();
    delete h['content-encoding']; delete h['content-length'];
    fs.writeFileSync(k + '.bin', await r.body());
    fs.writeFileSync(k + '.json', JSON.stringify({ status: r.status(), headers: h }));
    return route.fulfill({ status: r.status(), headers: h, body: fs.readFileSync(k + '.bin') });
  } catch { return route.abort(); }
}

const browser = await chromium.launch({ executablePath: fs.existsSync(EXE) ? EXE : undefined, args: ['--use-angle=metal', '--enable-gpu', '--ignore-gpu-blocklist'] });
const results = [];
for (let i = 0; i < runs; i++) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  await ctx.route((u) => !u.href.startsWith(new URL(url).origin), replay);
  await ctx.addInitScript((regions) => {
    try { localStorage.setItem('onboarding', 'done'); if (regions) localStorage.setItem('mapRegionsTrial', regions); } catch {}
    window.__long = [];
    new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__long.push([e.startTime, e.duration]); }).observe({ type: 'longtask', buffered: true });
  }, regions);
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  await cdp.send('Performance.enable');
  if (throttle) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  const urls = new Map(), files = new Map();
  let lastStation = 0, counting = false;
  const station = (u) => /\/(stations3d|station-ghosts[^/]*)\//.test(u);
  cdp.on('Network.requestWillBeSent', (e) => { urls.set(e.requestId, e.request.url); if (counting && station(e.request.url)) lastStation = Date.now(); });
  cdp.on('Network.loadingFinished', (e) => {
    const u = urls.get(e.requestId);
    if (!counting || !u || !station(u)) return;
    lastStation = Date.now();
    const name = u.replace(/^.*\/(stations3d\/|(?=station-ghosts))/, '');
    files.set(name, (files.get(name) || 0) + e.encodedDataLength);
  });
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  await page.goto(url, { waitUntil: 'load', timeout: 120000 });
  await page.waitForFunction(() => performance.getEntriesByName('platforms-ready').length && window.map.loaded(), null, { timeout: 120000, polling: 50 });
  // the tilted map's code (xray: the glass stations) is loaded shortly after the map first settles
  await page.waitForFunction(() => performance.getEntriesByType('resource').some((e) => /\/xray-[^/]*\.js$/.test(e.name)), null, { timeout: 60000, polling: 100 });
  await page.waitForTimeout(2000);
  const busy = async () => (await cdp.send('Performance.getMetrics')).metrics.find((m) => m.name === 'TaskDuration').value * 1000;
  const busy0 = await busy();
  const t0 = await page.evaluate(() => performance.now());
  counting = true; lastStation = Date.now();
  const tStart = Date.now();
  await page.evaluate((c) => window.map.jumpTo({ center: c, zoom: 16.3, pitch: 60, bearing: 20 }), AT[at]);
  while (Date.now() - lastStation < 3000 || (!files.size && Date.now() - tStart < 30000)) await new Promise((r) => setTimeout(r, 200));
  const doneMs = lastStation - tStart;
  const busyMs = await busy() - busy0;
  const long = await page.evaluate((t0) => window.__long.filter(([s]) => s >= t0).map(([, d]) => Math.round(d)), t0);
  const res = { at, doneMs, busyMs: Math.round(busyMs), longMs: long.reduce((a, b) => a + b, 0), longest: Math.max(0, ...long),
    kB: Math.round([...files.values()].reduce((a, b) => a + b, 0) / 1024),
    files: Object.fromEntries([...files].sort((a, b) => b[1] - a[1]).map(([k, v]) => [k, Math.round(v / 1024)])), errors };
  results.push(res);
  console.log(JSON.stringify(res));
  await ctx.close();
}
const med = (k) => { const v = results.map((r) => r[k]).sort((a, b) => a - b); return v[Math.floor(v.length / 2)]; };
console.log('MEDIAN', at, Object.fromEntries(['kB', 'doneMs', 'busyMs', 'longMs', 'longest'].map((k) => [k, med(k)])));
await browser.close();
