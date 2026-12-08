// How long the platform data takes on a first visit: node tools/perf/platforms-bench.mjs <url> [runs] [--throttle]
// Needs playwright-core and a Chromium. The defaults are one machine's (the shared ~/perf-bench of the performance
// work, and Playwright's Chromium for Testing on an ARM Mac); elsewhere set
//   PLAYWRIGHT_CORE  the path of playwright-core's index.mjs (default ~/perf-bench/node_modules/playwright-core/index.mjs)
//   CHROME           the browser to run (default Playwright's Chromium 1255 for macOS arm64; when it is not there,
//                    Playwright's own default)
//   REPLAY_DIR       where other servers' files are recorded and replayed from (default ~/perf-bench/replay/)
// Serve dist/ gzipped like GitHub Pages first (tools/serve.py, or any static server that gzips text).
// Per run: the bytes of the platform files, when the page asked for them and when PLATFORMS was ready (the marks
// 'platforms-start' and 'platforms-ready' of src/app/platforms.ts), the page's thread's work on the data once unzipped
// ('platforms-data' to 'platforms-ready'), the long tasks of the main thread in between,
// and how long the dots take to show at Bern station once the map is zoomed in there.
import fs from 'node:fs';
import os from 'node:os';
import crypto from 'node:crypto';

const { chromium } = await import(process.env.PLAYWRIGHT_CORE || `${os.homedir()}/perf-bench/node_modules/playwright-core/index.mjs`);
const EXE = process.env.CHROME || `${os.homedir()}/Library/Caches/ms-playwright/chromium-1255/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing`;
const args = process.argv.slice(2);
const url = args[0] || 'http://127.0.0.1:8130/';
const runs = Number(args[1]) || 3;
const throttle = args.includes('--throttle');

const CACHE = process.env.REPLAY_DIR || `${os.homedir()}/perf-bench/replay/`;
fs.mkdirSync(CACHE, { recursive: true });
async function replay(route) {
  const req = route.request();
  if (req.method() !== 'GET') return route.continue();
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
for (let i = 0; i < runs; i++) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, deviceScaleFactor: 2, isMobile: true, hasTouch: true, serviceWorkers: 'block' });
  // other servers' files (maplibre, the base map's style, the engine) from a recording, so runs compare (REPLAY_DIR)
  await ctx.route((u) => !u.href.startsWith(new URL(url).origin), replay);
  await ctx.addInitScript(() => {
    try { localStorage.setItem('onboarding', 'done'); } catch {}
    window.__long = [];
    new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__long.push([e.startTime, e.duration]); }).observe({ type: 'longtask', buffered: true });
  });
  const page = await ctx.newPage();
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('Network.enable');
  if (throttle) {
    await cdp.send('Network.emulateNetworkConditions', { offline: false, latency: 60, downloadThroughput: 9e6 / 8, uploadThroughput: 1.5e6 / 8 });
    await cdp.send('Emulation.setCPUThrottlingRate', { rate: 4 });
  }
  const bytes = new Map();
  const urls = new Map();
  cdp.on('Network.requestWillBeSent', (e) => urls.set(e.requestId, e.request.url));
  cdp.on('Network.loadingFinished', (e) => { const u = urls.get(e.requestId); if (u && /platforms/.test(u)) bytes.set(u.replace(/^.*\//, ''), e.encodedDataLength); });
  const errors = [];
  page.on('pageerror', (e) => errors.push(String(e)));
  await page.goto(url, { waitUntil: 'load', timeout: 120000 });
  await page.waitForFunction(() => performance.getEntriesByName('platforms-ready').length, null, { timeout: 120000, polling: 20 });
  const r = await page.evaluate(() => {
    const t = (n) => performance.getEntriesByName(n)[0]?.startTime;
    const start = t('platforms-start'), ready = t('platforms-ready'), data = t('platforms-data');
    const long = window.__long.filter(([s, d]) => s + d > start && s < ready).reduce((a, [s, d]) => a + Math.min(d, ready - s) - Math.max(0, start - s), 0);
    // indexMs: reading and indexing the unzipped data, one task of the page's thread
    return { start: Math.round(start), ready: Math.round(ready), loadMs: Math.round(ready - start), indexMs: data == null ? null : Math.round(ready - data), longMs: Math.round(long) };
  });
  // the dots: zoom in on Bern station and wait for the first one to be drawn
  await page.waitForTimeout(500);
  const dots = await page.evaluate(() => new Promise((resolve) => {
    const t0 = performance.now();
    window.__long.length = 0;
    window.map.jumpTo({ center: [7.4391, 46.9489], zoom: 17.5 });
    const check = () => {
      const n = window.map.getLayer('platform-dot') ? window.map.queryRenderedFeatures({ layers: ['platform-dot'] }).length : 0;
      if (n) {
        const long = window.__long.filter(([s]) => s >= t0).reduce((a, [, d]) => a + d, 0);
        resolve({ dotsMs: Math.round(performance.now() - t0), dotsLongMs: Math.round(long), dots: n });
      } else requestAnimationFrame(check);
    };
    check();
  }));
  // a stop's departures can be asked for: the stop and its edges are known
  const res = { ...r, ...dots, kB: Object.fromEntries([...bytes].map(([k, v]) => [k, Math.round(v / 1024)])), errors };
  results.push(res);
  console.log(JSON.stringify(res));
  await ctx.close();
}
const med = (k) => { const v = results.map((r) => r[k]).sort((a, b) => a - b); return v[Math.floor(v.length / 2)]; };
console.log('MEDIAN', Object.fromEntries(['loadMs', 'indexMs', 'longMs', 'dotsMs', 'dotsLongMs'].map((k) => [k, med(k)])));
await browser.close();
